// ============================================================================
//  hb_stage — halfband x2 stage, 26-bit samples (Q1.25), stereo (2 history banks)
//
//  One shared MAC for all stages/channels: this stage drives caddr/x1/x2 while
//  mac_req is high, advances only when mac_gnt is high, and accumulates `prod`.
//  The channel of the sample in flight (ch_r) selects the history bank, so the
//  same hardware serves both L and R with no extra multipliers.
// ============================================================================
`default_nettype none

module hb_stage #(
    parameter integer L  = 100,
    parameter integer AW = 6
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    input  wire               in_ch,
    input  wire signed [25:0] in_data,
    output wire               in_ready,
    output wire               out_valid,
    output wire               out_ch,
    output wire signed [25:0] out_data,
    input  wire               out_ready,
    output wire [AW-1:0]      caddr,
    output wire               mac_req,
    input  wire               mac_gnt,
    output wire signed [25:0] x1,
    output wire signed [25:0] x2,
    input  wire signed [44:0] prod
);
    localparam integer HALF = L / 2;
    localparam signed [25:0] SMAX = 26'sd33554431;
    localparam signed [25:0] SMIN = -26'sd33554432;

    reg signed [25:0] hist0 [0:L-1];
    reg signed [25:0] hist1 [0:L-1];
    reg [AW-1:0]      j;
    reg signed [54:0] acc;
    reg [1:0]         st;
    reg signed [25:0] ev_sat;
    reg               ch_r;
    integer k;

    assign in_ready  = (st == 2'd0);
    assign caddr     = j;
    assign mac_req   = (st == 2'd1);
    assign x1        = ch_r ? hist1[j] : hist0[j];
    assign x2        = ch_r ? hist1[L-1-j] : hist0[L-1-j];
    assign out_valid = (st == 2'd2) || (st == 2'd3);
    assign out_ch    = ch_r;
    assign out_data  = (st == 2'd2) ? ev_sat :
                       (ch_r ? hist1[HALF-1] : hist0[HALF-1]);

    wire signed [54:0] acc_n = acc + prod;
    wire signed [54:0] shr   = (acc_n + 55'sd65536) >>> 17;


    always @(posedge clk) begin
        if (rst) begin
            st <= 2'd0; j <= {AW{1'b0}}; acc <= 55'sd0; ev_sat <= 26'sd0; ch_r <= 1'b0;
            for (k = 0; k < L; k = k + 1) begin hist0[k] <= 26'sd0; hist1[k] <= 26'sd0; end
        end else begin
            case (st)
            2'd0: begin
                if (in_valid) begin
                    if (in_ch) begin
                        for (k = L-1; k > 0; k = k - 1) hist1[k] <= hist1[k-1];
                        hist1[0] <= in_data;
                    end else begin
                        for (k = L-1; k > 0; k = k - 1) hist0[k] <= hist0[k-1];
                        hist0[0] <= in_data;
                    end
                    ch_r <= in_ch;
                    acc  <= 55'sd0;
                    j    <= {AW{1'b0}};
                    st   <= 2'd1;
                end
            end
            2'd1: begin
                if (mac_gnt) begin
                    acc <= acc_n;
                    if (j == HALF - 1) begin
                        if (shr > 55'sd33554431)       ev_sat <= SMAX;
                        else if (shr < -55'sd33554432) ev_sat <= SMIN;
                        else                           ev_sat <= shr[25:0];
                        st <= 2'd2;
                    end else begin
                        j <= j + {{(AW-1){1'b0}}, 1'b1};
                    end
                end
            end
            2'd2: if (out_ready) st <= 2'd3;
            2'd3: if (out_ready) st <= 2'd0;
            endcase
        end
    end

endmodule

`default_nettype wire
