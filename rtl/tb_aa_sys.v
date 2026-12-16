// ============================================================================
//  T32 вЂ” system test of the AA path (P4 integration), one tick at a time.
//
//  I2S (Philips, 32-bit slots, BCK = clk/40) -> asrc_feeder #(AA=1)
//  (rx -> dec2 -> servo two windows -> core TWO_WIN -> 4-cycle feed -> HB255)
//  -> the exact dac_top pair latch (stream_ok gated) -> [FULL: dt_chain -> k].
//
//  The bench writes everything the reference model needs, so the model does not
//  have to guess any timing: per input frame it logs the cycle the SERVO sees
//  (asrc_servo.tcnt at that edge) and the pair actually transmitted; per fs tick
//  it logs the servo cycle and the latched pair. aa_sys_model.py rebuilds the
//  stream from those frames and compares bit-exactly.
//
//  Build (fast, AA seam only):   iverilog -g2005 -o t_aa.vvp tb_aa_sys.v ...
//  Build (full, incl. k codes):  ... -DFULL ...
// ============================================================================
`timescale 1ns/1ps
`default_nettype none

module tb_aa_sys #(
    parameter integer NT     = 1400,   // fs ticks to simulate
    parameter integer ACQ    = 6,      // servo acquisition log2
    parameter integer LOCK_N = 400,
    parameter integer GEAR_N = 1500,
    parameter integer UP     = 64      // UP_TICKS of the stream_ok hysteresis
);
    reg clk = 1'b0;
    always #4.429 clk = ~clk;

    reg rst = 1'b1;

    // ---- fs tick, byte-for-byte as dac_top generates it ----
    reg [11:0] tick    = 12'd0;
    reg        fs_tick = 1'b0;
    always @(posedge clk) begin
        if (rst) begin tick <= 12'd0; fs_tick <= 1'b0; end
        else begin
            tick    <= (tick == 12'd2559) ? 12'd0 : tick + 12'd1;
            fs_tick <= (tick == 12'd0);
        end
    end

    // ---- I2S transmitter: 64 BCK/frame, BCK = clk/40, Philips 1-bit delay ----
    reg [5:0]  ph   = 6'd0;
    reg [5:0]  bitc = 6'd0;
    reg        bck  = 1'b0;
    reg [63:0] sr   = 64'd0;
    reg signed [23:0] cur_l = 24'sd0, cur_r = 24'sd0;   // next pair (file)
    reg signed [23:0] tx_l  = 24'sd0, tx_r  = 24'sd0;   // pair in the shift register
    integer fin, rr, vl, vr;
    wire lrck  = (bitc >= 6'd32);           // 0 = L slot (Philips: LRCK low = left)
    wire sdout = sr[63];

    always @(posedge clk) begin
        if (rst) begin
            ph <= 6'd0; bitc <= 6'd0; bck <= 1'b0; sr <= 64'd0;
            cur_l <= 24'sd0; cur_r <= 24'sd0; tx_l <= 24'sd0; tx_r <= 24'sd0;
        end else if (ph == 6'd39) begin
            ph  <= 6'd0;
            bck <= 1'b0;                     // falling edge: shift/load, data stable for the rise
            if (bitc == 6'd63) begin
                bitc <= 6'd0;
                tx_l <= cur_l; tx_r <= cur_r;
                sr   <= {1'b0, cur_l, 7'd0, 1'b0, cur_r, 7'd0};
                rr = $fscanf(fin, "%d %d\n", vl, vr);
                if (rr == 2) begin cur_l <= vl[23:0]; cur_r <= vr[23:0]; end
            end else begin
                bitc <= bitc + 6'd1;
                sr   <= {sr[62:0], 1'b0};
            end
        end else begin
            ph <= ph + 6'd1;
            if (ph == 6'd19) bck <= 1'b1;    // rising edge (receiver latches here)
        end
    end

    // ---- DUT: the production feeder, AA enabled, short servo params ----
    wire signed [25:0] ol, orr;
    wire               ov, sok;
    wire               dbg_locked, dbg_timeout, dbg_frame, dbg_slow;
    wire [15:0]        dbg_status;

    asrc_feeder #(.AA(1), .ACQ_LOG2(ACQ), .LOCK_N(LOCK_N), .GEAR_N(GEAR_N), .UP_TICKS(UP))
    af (.clk(clk), .rst(rst), .tick(fs_tick),
        .bck_i(bck), .lrck_i(lrck), .din_i(sdout),
        .out_l(ol), .out_r(orr), .out_valid(ov), .stream_ok(sok),
        .dbg_locked(dbg_locked), .dbg_timeout(dbg_timeout), .dbg_frame(dbg_frame),
        .dbg_slow(dbg_slow), .dbg_status(dbg_status));

    // ---- dac_top feed glue, copied verbatim (pend_l/pend_r, L first) ----
    reg  signed [23:0] al = 24'sd0, ar = 24'sd0;      // asrc_l_r / asrc_r_r
    wire pcm_ready;
    reg pend_l = 1'b0, pend_r = 1'b0;
    wire feed_ch    = ~pend_l;
    wire feed_valid = (pend_l | pend_r) & pcm_ready;
    wire signed [23:0] feed_pcm = feed_ch ? ar : al;

    wire signed [7:0] k_out;
    wire              k_valid, k_ch;

`ifdef FULL
    wire dt_ovf, sdm_sat;
    dt_chain #(.MS_DIV(10)) chain (
        .clk(clk), .rst(rst), .pcm_valid(feed_valid), .pcm_ch(feed_ch), .pcm(feed_pcm),
        .gain(18'd105513),                       // fade_muten GAIN_NOM (0.805)
        .pcm_ready(pcm_ready), .k_out(k_out), .k_valid(k_valid), .k_ch(k_ch),
        .dbg_iv(), .dbg_ich(), .dbg_xint(), .dbg_v0(), .dbg_v1(),
        .ovf(dt_ovf), .sdm_sat(sdm_sat));
`else
    assign pcm_ready = 1'b1;
    assign k_out     = 8'sd0;
    assign k_valid   = 1'b0;
    assign k_ch      = 1'b0;
`endif

    always @(posedge clk) begin
        if (rst) begin
            pend_l <= 1'b0; pend_r <= 1'b0; al <= 24'sd0; ar <= 24'sd0;
        end else begin
            pend_l <= fs_tick | (pend_l & ~(feed_valid & ~feed_ch));
            pend_r <= fs_tick | (pend_r & ~(feed_valid &  feed_ch));
            if (fs_tick && sok) begin
                al <= ol[25:2];                  // Q1.25 -> Q1.23, exactly as dac_top
                ar <= orr[25:2];
            end
        end
    end

    // ---- logging ----------------------------------------------------------
    integer ff, ft, fl, fkl, fkr, fq, fhi, fho, fco, frx, frl, fwin, ffd;
    // the pair actually handed to dt_chain at each tick: the latch as it stands in the
    // cycle AFTER the tick edge (al/ar are updated by the tick edge itself)
    reg tick_d = 1'b0;
    always @(posedge clk) if (!rst) begin
        tick_d <= fs_tick;
        if (tick_d) $fdisplay(ffd, "%0d %0d", al, ar);
    end
    always @(posedge clk) if (!rst) begin
        if (af.core.st == 4'd6)
            $fdisplay(fwin, "1 %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d",
                af.core.n_r, af.core.mu_r,
                af.core.wl[0], af.core.wl[1], af.core.wl[2], af.core.wl[3], af.core.wl[4], af.core.wl[5],
                af.core.wr[0], af.core.wr[1], af.core.wr[2], af.core.wr[3], af.core.wr[4], af.core.wr[5],
                af.core.tick);
        if (af.core.st == 4'd12)
            $fdisplay(fwin, "2 %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d",
                af.core.n2_r, af.core.mu2_r,
                af.core.wl[0], af.core.wl[1], af.core.wl[2], af.core.wl[3], af.core.wl[4], af.core.wl[5],
                af.core.wr[0], af.core.wr[1], af.core.wr[2], af.core.wr[3], af.core.wr[4], af.core.wr[5],
                af.core.tick);
    end
    integer nrise = 0;
    always @(posedge clk) if (!rst && af.rx.rise && nrise < 200) begin
        nrise = nrise + 1;
        $fdisplay(frl, "%0d %0d %0d %0d %0d %0d", nrise, bitc, lrck, sdout, af.rx.lr, af.rx.bitc[5:0]);
    end
    reg [11:0] tkidx = 12'd0;
    reg yvd = 1'b0;
    always @(posedge clk) yvd <= (rst ? 1'b0 : af.yv_c);
    always @(posedge clk) if (!rst) begin
        if (yvd)             $fdisplay(fq,  "%0d %0d %0d %0d %0d", tkidx, af.q0, af.q1, af.q2, af.q3);
        if (af.yv_c)         $fdisplay(fco, "%0d %0d %0d %0d %0d", tkidx, af.yl_c, af.yl2_c, af.yr_c, af.yr2_c);
        if (af.hb_in_valid)  $fdisplay(fhi, "%0d %0d", af.hb_in_ch, af.hb_in_data);
        if (af.hb_out_valid) $fdisplay(fho, "%0d %0d", af.hb_out_ch, af.hb_out_data);
        if (af.rx.sample_valid) $fdisplay(frx, "%0d %0d", af.rx.sample_ch, af.rx.sample);
    end
    integer nfr = 0, ntk = 0, nkk = 0, nfeed = 0, nhbin = 0, nhbout = 0, nq = 0, nqv = 0;
`ifdef FULL
    integer ni_l = 0, ni_r = 0, nv0 = 0, nv1 = 0, novf = 0, nfi_l = 0, nfi_r = 0, nrdy0 = 0;
    always @(posedge clk) if (!rst) begin
        if (feed_valid) begin if (feed_ch) nfi_r = nfi_r + 1; else nfi_l = nfi_l + 1; end
        if (!pcm_ready) nrdy0 = nrdy0 + 1;
        if (chain.i_valid) begin if (chain.i_ch) ni_r = ni_r + 1; else ni_l = ni_l + 1; end
        if (chain.v0) nv0 = nv0 + 1;
        if (chain.v1) nv1 = nv1 + 1;
        if (chain.ovf) novf = novf + 1;
    end
`endif

    always @(posedge clk) if (!rst) begin
        // the frame pulse the SERVO sees, with the counter value it will latch
        if (af.mx_frame_s) begin
            $fdisplay(ft, "%0d %0d %0d", af.servo.tcnt, tx_l, tx_r);
            nfr = nfr + 1;
        end
        // one line per fs tick (the latch written at this edge is used by the feed
        // during this tick; al/ar below are the pre-edge values, a constant shift)
        if (fs_tick) begin
            $fdisplay(ff, "%0d %0d %0d %0d %0d", af.servo.tcnt, tkidx, sok, al, ar);
            $fdisplay(fl, "%0d %0d %0d %0d", tkidx, af.servo.tcnt, al, ar);
            ntk  = ntk + 1;
            tkidx = tkidx + 12'd1;
        end
`ifdef FULL
        if (k_valid) begin
            if (k_ch) $fdisplay(fkr, "%0d", k_out); else $fdisplay(fkl, "%0d", k_out);
            nkk = nkk + 1;
        end
`endif
        // plumbing counters: feed clocks, HB inputs/outputs, queued q captures
        if (af.feed)         nfeed = nfeed + 1;
        if (af.hb_in_valid)  nhbin = nhbin + 1;
        if (af.hb_out_valid) nhbout = nhbout + 1;
        if (af.yv_c) nqv = nqv + 1;
        if (af.tick && af.yv_c) nq = nq + 1;
    end

    initial begin
        fin = $fopen("aa_sys_in.txt", "r");
        ff  = $fopen("aa_sys_ticks.txt", "w");
        ft  = $fopen("aa_sys_frames.txt", "w");
        fl  = $fopen("aa_sys_latch.txt", "w");
        fkl = $fopen("aa_sys_kl.txt", "w");
        fkr = $fopen("aa_sys_kr.txt", "w");
        fq  = $fopen("aa_sys_q.txt", "w");
        fco = $fopen("aa_sys_core.txt", "w");
        frx = $fopen("aa_sys_rx.txt", "w");
        frl = $fopen("aa_sys_rise.txt", "w");
        fwin = $fopen("aa_sys_win.txt", "w");
        ffd  = $fopen("aa_sys_fed.txt", "w");
        fhi = $fopen("aa_sys_hbin.txt", "w");
        fho = $fopen("aa_sys_hbout.txt", "w");
        if (fin == 0 || ff == 0 || ft == 0 || fl == 0) begin
            $display("RESULT: FAIL (cannot open files)");
            $finish;
        end
        repeat (5) @(posedge clk);
        rst <= 1'b0;
        repeat (NT * 2560) @(posedge clk);
        $fclose(ff); $fclose(ft); $fclose(fl); $fclose(fkl); $fclose(fkr);
        $fclose(fq); $fclose(fhi); $fclose(fho); $fclose(fco); $fclose(frx); $fclose(frl);
        $fclose(fwin); $fclose(ffd);
        $display("RESULT: ticks=%0d frames=%0d k=%0d | feed_clk=%0d hb_in=%0d hb_out=%0d q_cap=%0d yv_c=%0d | sok=%0d locked=%0d fs_ok=%0d timeout=%0d",
                 ntk, nfr, nkk, nfeed, nhbin, nhbout, nq, nqv,
                 sok, dbg_status[13], dbg_status[9], dbg_timeout);
`ifdef FULL
        $display("RESULT: feed L=%0d R=%0d rdy_low=%0d | interp out L=%0d R=%0d | v0=%0d v1=%0d ovf=%0d",
                 nfi_l, nfi_r, nrdy0, ni_l, ni_r, nv0, nv1, novf);
`endif
        $display("RESULT: DONE");
        $finish;
    end
endmodule

`default_nettype wire

