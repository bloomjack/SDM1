// synthesis-only wrapper: brings asrc_top to a few pins so PnR can run on GW5A-25B
// (asrc_top alone has 104 I/O: wide in_data/out_data/R buses; in the real design they
// are internal). Resource report from this build is representative of the ASRC core.
`default_nettype none
module asrc_syn_top (
    input  wire       clk,
    input  wire       rst,
    output wire [7:0] o,
    output reg        ov
);
    reg  [15:0] lfsr;
    reg  [11:0] tick;
    reg         in_valid;
    reg  signed [25:0] in_data;
    wire        in_ready;
    wire signed [25:0] out_data;
    wire        out_valid, dbg_dense;

    always @(posedge clk) begin
        if (rst) begin
            lfsr <= 16'hACE1; tick <= 12'd0; in_valid <= 1'b0; in_data <= 26'sd0; ov <= 1'b0;
        end else begin
            lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
            tick <= (tick == 12'd2351) ? 12'd0 : tick + 12'd1;
            in_valid <= (tick == 12'd0);
            in_data  <= {{10{lfsr[15]}}, lfsr};
            ov       <= out_valid;
        end
    end

    asrc_top u(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data), .in_ready(in_ready),
        .R(46'd19147957599364), .out_data(out_data), .out_valid(out_valid), .dbg_dense(dbg_dense));

    assign o = out_data[25:18] ^ {7'd0, dbg_dense};
endmodule
`default_nettype wire
