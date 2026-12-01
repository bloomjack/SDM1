// ============================================================================
//  asrc_servo — ASRC phase servo + output phase (verifier, 2026-11-19)
//  Bit-exact with asrc_tick_model.Servo (see the docstring there for the spec).
//
//  frame : 1-clk pulse per input frame (stereo pair pushed into the cascade)
//  tick  : 1-clk pulse per output sample (fs_out, 2560 clk)
//  win_go: 1-clk pulse ~20 clk after a tick in PRESET/RUN, with n_o/mu_o = window of
//          this tick (phi before the update). The core presents the result at the next tick.
//
//  rev B (verifier, 2026-11-19) — timing at 112.9 MHz, bit-exact with rev A / the model:
//   * every compute step has ONE wide adder per clock: C_W (west), C_K (west - (4+S_T)<<40),
//     C_E (e = that - phi), C_I (I += e), C_R1 (R0 + e>>>kp), C_R2 (+ I>>>ki), C_UPD (phi += R);
//   * R0 is computed one clock AFTER DPC (separate register, so synthesis cannot fold
//     R0 = DPC*2560 into a combinational adder behind DPC);
//   * rate_ok is registered in two steps (dR = R - R0, then |dR| < R0>>10);
//   * gear test uses nrun >= GEAR_N-1 (no adder); DPC exported for an fs range check;
//   * the PI shifts are constant shifts selected by 'geared' (rev A: barrel shifter by the
//     kp/ki registers in the same clock as the adder).
//   rev A at 112.9 MHz: DPC -> (folded R0 adder) -> R-R0 -> compare -> rate_ok -> stream_ok
//   -> feeder mux -> dt_chain DSP = 13 levels, ~10 ns (Fmax 75.9 MHz).
//  Arithmetic: phi, W_est, e mod 2^56 (16 int + 40 frac). No DSP:
//    dt*DPC = 16-step shift-add, 2^(44+ACQ_LOG2)/PN = restoring divider (once per
//    acquisition), R0 = DPC*2560 = (DPC<<11) + (DPC<<9).
// ============================================================================
`default_nettype none

module asrc_servo #(
    parameter integer KP1 = 12, parameter integer KI1 = 26,      // acquisition (0.86 Hz, zeta 1)
    parameter integer KP2 = 15, parameter integer KI2 = 32,      // run (0.11 Hz, zeta 1)
    parameter integer LOCK_N   = 4410,                           // |e| < 1/4 dense for 100 ms
    parameter integer GEAR_N   = 88200,                          // 2 s after preset
    parameter integer ACQ_LOG2 = 10,                             // 1024 periods
    parameter integer S_T      = 48,
    parameter integer TMAX     = 20000                           // clk without frame -> timeout
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               frame,
    input  wire               tick,
    output reg                win_go,
    output reg         [15:0] n_o,
    output reg         [23:0] mu_o,
    // second window (AA path): phase phi + R/2, same encoding as n_o/mu_o
    output reg         [15:0] n2_o,
    output reg         [23:0] mu2_o,
    output wire               run,          // PRESET done, windows are being produced
    output reg                locked,
    output reg                geared,
    output wire               rate_ok,
    output reg                timeout,
    output reg  signed [55:0] e_o,          // telemetry
    output reg  signed [55:0] R_o,
    output wire        [35:0] dpc_o         // dense/clk (Q40) = 16/P: fs range check outside
);
    localparam integer ACQ_N = 1 << ACQ_LOG2;
    localparam [1:0] P_ACQ = 2'd0, P_PRESET = 2'd1, P_RUN = 2'd2;
    localparam [3:0] C_IDLE = 4'd0, C_MUL = 4'd1, C_W = 4'd2, C_K = 4'd3, C_E = 4'd4,
                     C_I = 4'd5, C_R1 = 4'd6, C_R2 = 4'd7, C_UPD = 4'd8;

    reg  [39:0] tcnt;
    reg  [31:0] k;                 // frame index (first frame -> 0)
    reg  [39:0] ts_last, ts_first;
    reg  [15:0] acq;
    reg  [1:0]  ph;
    reg  [23:0] since;

    // ---------------- divider: DPC = (2^(44+ACQ_LOG2) + PN/2) / PN ----------------
    localparam integer DW = 46 + ACQ_LOG2;                      // dividend width
    reg  [DW-1:0] dvd;
    reg  [39:0]   dvs;
    reg  [40:0]   rem;
    reg  [35:0]   q;
    reg  [6:0]    dcnt;
    reg           dbusy;
    reg  [35:0]   DPC;
    reg  [55:0]   R0;
    // rev H7c: one iteration per bit used to do a 41-bit compare AND a 41-bit subtract in
    // the same clock (servo/dcnt -> servo/rem = 8.64 ns, the worst path of the build).
    // Split it: cycle 1 computes a[41:0]-b[41:0] (borrow = bit 41), cycle 2 applies it.
    // The restored quotient is bit-identical (same restoring division, same operands);
    // only the divider latency doubles (2*56 = 112 clk, started once per acquisition,
    // vs 2560 clk to the next tick).
    reg           dsub;
    reg  [41:0]   sub;
    reg           ge;
    // rev H7f: the dividend is a shift register, so the 36:1 bit select (dvd[dib])
    // and the dcnt-1 subtract leave the path. The loop is the same restoring
    // division, MSB first; only the way the next bit is presented changes.
    wire          bit   = dvd[DW-1];
    wire [41:0]   sub_w = {1'b0, rem[39:0], bit} - {2'b00, dvs};

    // ---------------- per-tick compute ----------------
    reg  [3:0]  cs;
    reg  [15:0] dt_s;
    reg  [11:0] k_s;
    reg  [4:0]  mcnt;
    reg  [55:0] macc, mpp;
    reg  [55:0] phi;
    reg  signed [55:0] e_r;
    reg  signed [79:0] I;
    reg  signed [55:0] R;
    reg  [31:0] nrun;
    reg  [15:0] lockcnt;
    reg         preset_tick;

    localparam [55:0] K52 = (4 + S_T) * (56'd1 << 40);
    reg  [55:0] west_r, wk_r;                 // W_est, W_est - (4+S_T)<<40
    reg  signed [55:0] rp_r;                  // R0 + e>>>kp
    reg  signed [55:0] dR_r;                  // R - R0 (rate check)
    reg         r0_pend, rate_ok_r, rchk;
    wire signed [79:0] e_x  = {{24{e_r[55]}}, e_r};    wire signed [55:0] rlim = $signed({10'd0, R0[55:10]});            // R0 >> 10 = 977 ppm
    // AA: second window at phi + R/2 (the step that advances phi this tick)
    wire signed [55:0] w2 = (preset_tick ? $signed(wk_r) : $signed(phi))
                            + ((preset_tick ? $signed(R0) : R) >>> 1);
    assign rate_ok = rate_ok_r;
    assign dpc_o   = DPC;
    assign run = (ph == P_RUN);

    always @(posedge clk) begin
        if (rst) begin
            tcnt <= 40'd0; k <= 32'hFFFF_FFFF; ts_last <= 40'd0; ts_first <= 40'd0;
            acq <= 16'd0; ph <= P_ACQ; since <= 24'd0; timeout <= 1'b1;
            dvd <= {DW{1'b0}}; dvs <= 40'd0; rem <= 41'd0; q <= 36'd0; dcnt <= 7'd0; dbusy <= 1'b0;
            DPC <= 36'd0; R0 <= 56'd0;
            dsub <= 1'b0; sub <= 42'd0; ge <= 1'b0;
            cs <= C_IDLE; dt_s <= 16'd0; k_s <= 12'd0; mcnt <= 5'd0; macc <= 56'd0; mpp <= 56'd0;
            phi <= 56'd0; e_r <= 56'sd0; I <= 80'sd0; R <= 56'sd0; nrun <= 32'd0; lockcnt <= 16'd0;
            preset_tick <= 1'b0;
            west_r <= 56'd0; wk_r <= 56'd0; rp_r <= 56'sd0; dR_r <= 56'sd0;
            r0_pend <= 1'b0; rate_ok_r <= 1'b0; rchk <= 1'b0;
            win_go <= 1'b0; n_o <= 16'd0; mu_o <= 24'd0; locked <= 1'b0; geared <= 1'b0;
            e_o <= 56'sd0; R_o <= 56'sd0;
        end else begin
            tcnt   <= tcnt + 40'd1;
            win_go <= 1'b0;

            // ---------- frames ----------
            if (frame) begin
                k <= k + 32'd1; ts_last <= tcnt; since <= 24'd0; timeout <= 1'b0;
                if (ph == P_ACQ) begin
                    if (acq == 16'd0) ts_first <= tcnt;
                    else if (acq == ACQ_N[15:0]) begin
                        dvd   <= ({{(DW-1){1'b0}}, 1'b1} << (44 + ACQ_LOG2)) + ((tcnt - ts_first) >> 1);
                        dvs   <= tcnt - ts_first;
                        rem   <= 41'd0; q <= 36'd0; dcnt <= DW[6:0]; dbusy <= 1'b1;
                    end else if (acq == ACQ_N[15:0] + 16'd1)
                        ph <= P_PRESET;
                    acq <= acq + 16'd1;
                end
            end else begin
                if (since != 24'hFFFFFF) since <= since + 24'd1;
                if (since >= TMAX[23:0] && !timeout) begin           // stream lost -> reacquire
                    timeout <= 1'b1; ph <= P_ACQ; acq <= 16'd0; locked <= 1'b0; geared <= 1'b0;
                    lockcnt <= 16'd0; nrun <= 32'd0;
                end
            end

            // ---------- divider (restoring, MSB first), two clocks per bit ----------
            if (dbusy) begin
                if (!dsub) begin
                    if (dcnt == 7'd0) begin
                        dbusy   <= 1'b0;
                        DPC     <= q;
                        r0_pend <= 1'b1;
                    end else begin
                        // one 42-bit subtract only: borrow = bit 41, ge = no borrow
                        sub  <= sub_w;
                        ge   <= ~sub_w[41];
                        dsub <= 1'b1;
                    end
                end else begin
                    rem  <= ge ? sub[40:0] : {rem[39:0], bit};
                    dvd  <= {dvd[DW-2:0], 1'b0};       // next bit for the next iteration
                    q    <= {q[34:0], ge};
                    dcnt <= dcnt - 7'd1;
                    dsub <= 1'b0;
                end
            end

            if (r0_pend) begin                                        // R0 = DPC * 2560, own clock
                R0 <= ({20'd0, DPC} << 11) + ({20'd0, DPC} << 9);
                r0_pend <= 1'b0;
            end
            // rate check, two registered steps (once per tick, after C_UPD)
            if (rchk) begin
                rate_ok_r <= (ph == P_RUN) && (dR_r < rlim) && (dR_r > -rlim);
                rchk <= 1'b0;
            end
            if (ph != P_RUN) rate_ok_r <= 1'b0;

            // ---------- per-tick compute ----------
            case (cs)
            C_IDLE: if (tick && (ph == P_PRESET || ph == P_RUN)) begin
                dt_s <= ((tcnt - ts_last) > 40'd65535) ? 16'hFFFF : (tcnt[15:0] - ts_last[15:0]);
                k_s  <= k[11:0];
                preset_tick <= (ph == P_PRESET);
                macc <= 56'd0; mpp <= {20'd0, DPC}; mcnt <= 5'd0;
                cs   <= C_MUL;
            end
            C_MUL: begin                                              // macc = dt * DPC
                if (dt_s[mcnt[3:0]]) macc <= macc + mpp;
                mpp  <= mpp << 1;
                if (mcnt == 5'd15) cs <= C_W;
                mcnt <= mcnt + 5'd1;
            end
            C_W: begin west_r <= {k_s, 4'b0, 40'd0} + macc; cs <= C_K; end      // W_est
            C_K: begin wk_r   <= west_r - K52;              cs <= C_E; end      // W_est - 52<<40
            C_E: begin
                if (preset_tick) begin
                    phi <= wk_r; e_r <= 56'sd0; I <= 80'sd0;
                    n_o <= wk_r[55:40]; mu_o <= wk_r[39:16];
                    ph  <= P_RUN;                            // run rises together with win_go
                end else begin
                    e_r <= wk_r - phi;
                    n_o <= phi[55:40]; mu_o <= phi[39:16];
                end
                win_go <= 1'b1;
                n2_o  <= w2[55:40];
                mu2_o <= w2[39:16];
                cs <= C_I;
            end
            C_I: begin
                if (!preset_tick) I <= I + e_x;
                lockcnt <= (e_r < $signed(56'd1 << 38) && e_r > -$signed(56'd1 << 38))
                           ? ((lockcnt == 16'hFFFF) ? lockcnt : lockcnt + 16'd1) : 16'd0;
                cs <= C_R1;
            end
            C_R1: begin rp_r <= $signed(R0) + (geared ? (e_r >>> KP2) : (e_r >>> KP1)); cs <= C_R2; end
            C_R2: begin
                R  <= preset_tick ? $signed(R0)
                                  : rp_r + $signed(geared ? (I >>> KI2) : (I >>> KI1));
                cs <= C_UPD;
            end
            C_UPD: begin
                phi  <= phi + R;
                e_o  <= e_r; R_o <= R;
                dR_r <= R - $signed(R0); rchk <= 1'b1;
                if (lockcnt >= LOCK_N[15:0]) locked <= 1'b1;
                nrun <= nrun + 32'd1;
                if (!geared && nrun >= GEAR_N[31:0] - 32'd1) begin
                    I  <= (I >>> KI1) <<< KI2;

                    geared <= 1'b1;
                end
                cs <= C_IDLE;
            end
            default: cs <= C_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire
