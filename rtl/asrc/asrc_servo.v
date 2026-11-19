// ============================================================================
//  asrc_servo — ASRC phase servo + output phase (verifier, 2026-11-19)
//  Bit-exact with asrc_tick_model.Servo (see the docstring there for the spec).
//
//  frame : 1-clk pulse per input frame (stereo pair pushed into the cascade)
//  tick  : 1-clk pulse per output sample (fs_out, 2560 clk)
//  win_go: 1-clk pulse ~20 clk after a tick in PRESET/RUN, with n_o/mu_o = window of
//          this tick (phi before the update). The core presents the result at the next tick.
//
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
    output wire               run,          // PRESET done, windows are being produced
    output reg                locked,
    output reg                geared,
    output wire               rate_ok,
    output reg                timeout,
    output reg  signed [55:0] e_o,          // telemetry
    output reg  signed [55:0] R_o
);
    localparam integer ACQ_N = 1 << ACQ_LOG2;
    localparam [1:0] P_ACQ = 2'd0, P_PRESET = 2'd1, P_RUN = 2'd2;
    localparam [3:0] C_IDLE = 4'd0, C_MUL = 4'd1, C_E = 4'd2, C_PI = 4'd3, C_UPD = 4'd4;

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
    reg  [5:0]  kp, ki;

    wire [55:0] west    = {k_s, 4'b0, 40'd0} + macc;                       // mod 2^56
    wire [55:0] pre_phi = west - ((4 + S_T) * (56'd1 << 40));
    wire signed [55:0] e_n = west - ((4 + S_T) * (56'd1 << 40)) - phi;
    wire signed [79:0] e_x = {{24{e_r[55]}}, e_r};
    wire signed [79:0] I_n = I + e_x;
    wire signed [55:0] R_n = $signed(R0) + (e_r >>> kp) + $signed(I_n >>> ki);
    wire signed [55:0] dR  = R - $signed(R0);
    wire signed [55:0] rlim = $signed({10'd0, R0[55:10]});            // R0 >> 10 = 977 ppm
    assign rate_ok = run && (dR < rlim) && (dR > -rlim);
    assign run = (ph == P_RUN);

    always @(posedge clk) begin
        if (rst) begin
            tcnt <= 40'd0; k <= 32'hFFFF_FFFF; ts_last <= 40'd0; ts_first <= 40'd0;
            acq <= 16'd0; ph <= P_ACQ; since <= 24'd0; timeout <= 1'b1;
            dvd <= {DW{1'b0}}; dvs <= 40'd0; rem <= 41'd0; q <= 36'd0; dcnt <= 7'd0; dbusy <= 1'b0;
            DPC <= 36'd0; R0 <= 56'd0;
            cs <= C_IDLE; dt_s <= 16'd0; k_s <= 12'd0; mcnt <= 5'd0; macc <= 56'd0; mpp <= 56'd0;
            phi <= 56'd0; e_r <= 56'sd0; I <= 80'sd0; R <= 56'sd0; nrun <= 32'd0; lockcnt <= 16'd0;
            preset_tick <= 1'b0; kp <= KP1[5:0]; ki <= KI1[5:0];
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
                    lockcnt <= 16'd0; nrun <= 32'd0; kp <= KP1[5:0]; ki <= KI1[5:0];
                end
            end

            // ---------- divider (restoring, MSB first) ----------
            if (dbusy) begin
                if (dcnt == 7'd0) begin
                    dbusy <= 1'b0;
                    DPC   <= q;
                    R0    <= ({20'd0, q} << 11) + ({20'd0, q} << 9);   // * 2560
                end else begin
                    if ({rem[39:0], dvd[dcnt-1]} >= {1'b0, dvs}) begin
                        rem <= {rem[39:0], dvd[dcnt-1]} - {1'b0, dvs};
                        q   <= {q[34:0], 1'b1};
                    end else begin
                        rem <= {rem[39:0], dvd[dcnt-1]};
                        q   <= {q[34:0], 1'b0};
                    end
                    dcnt <= dcnt - 7'd1;
                end
            end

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
                if (mcnt == 5'd15) cs <= C_E;
                mcnt <= mcnt + 5'd1;
            end
            C_E: begin
                if (preset_tick) begin
                    phi <= pre_phi; e_r <= 56'sd0; I <= 80'sd0;
                    n_o <= pre_phi[55:40]; mu_o <= pre_phi[39:16];
                    ph  <= P_RUN;                            // run rises together with win_go
                end else begin
                    e_r <= e_n;
                    n_o <= phi[55:40]; mu_o <= phi[39:16];
                end
                win_go <= 1'b1;
                cs <= C_PI;
            end
            C_PI: begin
                if (preset_tick) begin
                    R <= $signed(R0);
                end else begin
                    I <= I_n;
                    R <= R_n;
                end
                lockcnt <= (e_r < $signed(56'd1 << 38) && e_r > -$signed(56'd1 << 38))
                           ? ((lockcnt == 16'hFFFF) ? lockcnt : lockcnt + 16'd1) : 16'd0;
                cs <= C_UPD;
            end
            C_UPD: begin
                phi  <= phi + R;
                e_o  <= e_r; R_o <= R;
                if (lockcnt >= LOCK_N[15:0]) locked <= 1'b1;
                nrun <= nrun + 32'd1;
                if (!geared && nrun + 32'd1 >= GEAR_N[31:0]) begin
                    I  <= (I >>> KI1) <<< KI2;
                    kp <= KP2[5:0]; ki <= KI2[5:0];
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
