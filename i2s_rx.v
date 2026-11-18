// ============================================================================
// i2s_rx — приёмник I2S (ПЛИС = ведомый, источник = ведущий)
//
// Принцип: BCLK, LRCK и SD НЕ используются как тактовые сигналы. Все три линии
// читаются как обычные данные тактом clk (fabric_clk) через синхронизаторы;
// фронт BCLK выделяется детектором фронта. Поэтому нет второго тактового домена
// и не нужны ограничения на BCLK в проекте.
//
// Условие по частоте: в симуляции с идеальными фронтами приёмник работает уже при
//          clk/BCLK = 2 (проверено развёрткой 2…8). В железе закладывайте >= 8x:
//          нужен запас на перекос линий BCLK/SD и джиттер. 22.5792 МГц при BCLK
//          2.8224 МГц (44.1 кГц x 64) даёт 8x; для 192 кГц x 64 = 12.288 МГц
//          потребуется clk >= ~100 МГц.
//
// Формат: 2 канала, MSB first, слот SLOT_W бит, берутся старшие DATA_W бит слота
//         (без округления). Выход — знаковое число DATA_W бит = Q1.(DATA_W-1).
// ============================================================================
module i2s_rx #(
    parameter DATA_W   = 24,    // ширина выходного слова
    parameter SLOT_W   = 32,    // тактов BCLK на один канал (слот)
    parameter I2S_FMT  = 1,     // 1 = Philips I2S (MSB через 1 BCLK после смены LRCK)
                                // 0 = left-justified (MSB сразу при смене LRCK)
    parameter CHAN     = 0,     // 0 = левый (LRCK=0), 1 = правый, 2 = оба
    parameter TMO_CLKS = 512    // тактов clk без фронта BCLK -> потеря захвата
)(
    input  wire                     clk,        // fabric_clk
    input  wire                     rst_n,      // синхронный сброс, активный 0
    input  wire                     bclk,
    input  wire                     lrck,
    input  wire                     sd,
    output reg  signed [DATA_W-1:0] pcm,        // выход, знаковый
    output reg                      pcm_valid,  // импульс 1 такт clk
    output reg                      pcm_right,  // канал слова: 1 = правый
    output wire                     locked      // 3 подряд корректных слота и BCLK есть
);

    // ---- 1. синхронизаторы (2 триггера) + 1 ступень для детектора фронта ----
    reg [2:0] bclk_sr, lrck_sr, sd_sr;
    always @(posedge clk) begin
        bclk_sr <= {bclk_sr[1:0], bclk};
        lrck_sr <= {lrck_sr[1:0], lrck};
        sd_sr   <= {sd_sr[1:0],   sd};
    end
    wire bclk_rise = bclk_sr[1] & ~bclk_sr[2];   // восходящий фронт BCLK
    wire lrck_s    = lrck_sr[1];                 // LRCK и SD идут через такую же
    wire sd_s      = sd_sr[1];                   // задержку, что и BCLK

    // ---- 2. состояние приёмника ----
    reg                 lrck_q;      // LRCK на предыдущем фронте BCLK
    reg                 active;      // идёт захват слова
    reg [7:0]           cnt;         // принято бит текущего слова
    reg [7:0]           slot_cnt;    // фронтов BCLK с последней смены LRCK
    reg [DATA_W-1:0]    shreg;
    reg                 ch;          // канал слова в работе (уровень LRCK)
    reg [1:0]           good;        // подряд корректных слотов (насыщение на 3)
    reg [15:0]          tmo;         // сторожевой счётчик отсутствия BCLK

    wire boundary     = (lrck_s != lrck_q);                  // начало нового слота
    // Принятый на этом фронте бит относится к слову «в работе», если:
    //   I2S : всегда (на фронте смены LRCK ещё идёт хвост предыдущего слота)
    //   LJ  : только если это не граница (на границе приходит MSB нового слова)
    wire belongs_old  = active && (I2S_FMT != 0 || !boundary);

    always @(posedge clk) begin
        pcm_valid <= 1'b0;

        if (!rst_n) begin
            lrck_q   <= 1'b0;
            active   <= 1'b0;
            cnt      <= 8'd0;
            slot_cnt <= 8'd0;
            shreg    <= {DATA_W{1'b0}};
            ch       <= 1'b0;
            good     <= 2'd0;
            tmo      <= 16'd0;
            pcm      <= {DATA_W{1'b0}};
            pcm_right<= 1'b0;
        end else begin
            // ---- сторож: нет фронтов BCLK ----
            if (bclk_rise)               tmo <= 16'd0;
            else if (tmo != TMO_CLKS)    tmo <= tmo + 16'd1;
            if (tmo == TMO_CLKS)         good <= 2'd0;

            if (bclk_rise) begin
                lrck_q <= lrck_s;

                // (a) бит принадлежит слову в работе
                if (belongs_old) begin
                    shreg <= {shreg[DATA_W-2:0], sd_s};
                    cnt   <= cnt + 8'd1;
                    if (cnt == DATA_W-1) begin           // принят последний бит слова
                        active <= 1'b0;
                        if (CHAN == 2 || ch == CHAN[0]) begin
                            pcm       <= {shreg[DATA_W-2:0], sd_s};
                            pcm_right <= ch;
                            pcm_valid <= 1'b1;
                        end
                    end
                end

                // (b) граница слота: новый канал, новое слово
                if (boundary) begin
                    slot_cnt <= 8'd1;
                    if (slot_cnt == SLOT_W) begin
                        if (good != 2'd3) good <= good + 2'd1;
                    end else begin
                        good <= 2'd0;                    // длина слота не совпала
                    end
                    ch     <= lrck_s;
                    active <= 1'b1;                      // перекрывает active<=0 из (a)
                    if (I2S_FMT != 0) begin
                        cnt <= 8'd0;                     // MSB придёт на следующем BCLK
                    end else begin
                        shreg <= {{(DATA_W-1){1'b0}}, sd_s};
                        cnt   <= 8'd1;                   // MSB уже на этом фронте
                    end
                end else if (slot_cnt != 8'hFF) begin
                    slot_cnt <= slot_cnt + 8'd1;
                end
            end
        end
    end

    assign locked = (good == 2'd3) && (tmo != TMO_CLKS);

endmodule
