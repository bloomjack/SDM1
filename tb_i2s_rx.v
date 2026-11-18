`timescale 1ns/1ps
// Запуск (пример):
//   iverilog -g2012 -P tb_i2s_rx.I2S_FMT=1 -P tb_i2s_rx.CHAN=2 -o sim i2s_rx.v tb_i2s_rx.v && vvp sim
module tb_i2s_rx;
    parameter I2S_FMT = 1;
    parameter SLOT_W  = 32;
    parameter CHAN    = 2;       // 0 = левый, 1 = правый, 2 = оба
    localparam NSLOT  = 48;
    localparam NBITS  = NSLOT*SLOT_W;
    localparam STEP   = (CHAN == 2) ? 1 : 2;

    // fabric_clk ~22.58 МГц, BCLK ~2.82 МГц: отношение 8.01 — не кратное, фазы «плывут»
    parameter CLK_HALF = 22.14;  // полупериод clk, нс (BCLK ~2.82 МГц: период 354.8 нс)
    reg clk = 1'b0, rst_n = 1'b0;
    always #(CLK_HALF) clk = ~clk;

    reg bclk = 1'b1, lrck = 1'b0, sd = 1'b0;

    wire signed [23:0] pcm;
    wire pcm_valid, pcm_right, locked;

    i2s_rx #(.DATA_W(24), .SLOT_W(SLOT_W), .I2S_FMT(I2S_FMT),
             .CHAN(CHAN), .TMO_CLKS(512)) dut (
        .clk(clk), .rst_n(rst_n), .bclk(bclk), .lrck(lrck), .sd(sd),
        .pcm(pcm), .pcm_valid(pcm_valid), .pcm_right(pcm_right), .locked(locked));

    // ---- тестовые данные: слот s несёт слово d24[s]; хвост слота — «мусор» ----
    reg [23:0]        d24      [0:NSLOT+8];
    reg [SLOT_W-1:0]  slotbits [0:NSLOT-1];
    integer s;
    initial begin
        for (s = 0; s < NSLOT+9; s = s + 1)
            d24[s] = (s * 32'h9E3779B1) >> 8;           // разнообразные знаковые значения
        for (s = 0; s < NSLOT; s = s + 1)
            slotbits[s] = (SLOT_W == 32) ? {d24[s], (8'hA5 ^ s[7:0])} : d24[s];
    end

    // ---- захват выхода ----
    reg [23:0] cap  [0:NSLOT];
    reg        capr [0:NSLOT];
    integer    ncap = 0;
    always @(posedge clk) if (pcm_valid) begin
        cap[ncap]  <= pcm;
        capr[ncap] <= pcm_right;
        ncap       <= ncap + 1;
    end

    // ---- функции формата ----
    function lrck_of(input integer t);                   // LJ: LRCK меняется вместе с MSB
        lrck_of = ((t / SLOT_W) & 1);
    endfunction
    function sd_of(input integer t);
        sd_of = slotbits[t / SLOT_W][SLOT_W-1 - (t % SLOT_W)];
    endfunction

    // ---- источник I2S: данные меняются по спаду BCLK ----
    integer t;
    reg locked_end, locked_after;
    initial begin
        repeat (20) @(posedge clk);
        rst_n = 1'b1;
        repeat (20) @(posedge clk);
        for (t = 0; t < NBITS; t = t + 1) begin
            #177.4 bclk = 1'b0;                          // спад
            #7     sd   = sd_of(t);
                   lrck = (I2S_FMT != 0) ? lrck_of(t + 1)   // I2S: LRCK на 1 BCLK раньше MSB
                                         : lrck_of(t);
            #170.4 bclk = 1'b1;                          // подъём — по нему читает приёмник
        end
        repeat (4) @(posedge clk);
        locked_end = locked;
        repeat (1500) @(posedge clk);                    // BCLK остановлен > TMO_CLKS
        locked_after = locked;
        check;
        $finish;
    end

    // ---- проверка ----
    task check;
        integer i, s0, mism, found, idx;
        begin
            s0 = -1; found = 0; mism = 0;
            for (i = 0; i < NSLOT; i = i + 1)
                if (!found && ncap > 0 && cap[0] === d24[i]) begin s0 = i; found = 1; end
            if (!found) mism = mism + 1000;
            for (i = 0; i < ncap && found; i = i + 1) begin
                idx = s0 + i*STEP;
                if (cap[i]  !== d24[idx])      mism = mism + 1;
                if (capr[i] !== (idx & 1))     mism = mism + 1;
            end
            $display("---- I2S_FMT=%0d SLOT_W=%0d CHAN=%0d ----", I2S_FMT, SLOT_W, CHAN);
            $display("принято слов: %0d, первое слово = слот %0d, расхождений: %0d", ncap, s0, mism);
            $display("locked в конце потока: %0b (ждём 1), после остановки BCLK: %0b (ждём 0)",
                     locked_end, locked_after);
            if (mism == 0 && ncap >= (NSLOT-4)/STEP && locked_end === 1'b1 && locked_after === 1'b0)
                $display("РЕЗУЛЬТАТ: PASS");
            else
                $display("РЕЗУЛЬТАТ: FAIL");
        end
    endtask
endmodule
