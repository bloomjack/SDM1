# HANDOFF: стерео-тракт на железе не запускается (GW5A-25B, Tang Primer 25K)

**Дата:** 16.11.2026  
**Кому:** агенту-верификатору  
**Задача:** найти причину, почему стерео-сборка (`dt_dbg`, `rtl/dt.gprj`) конфигурируется на плате, но
цифровой домен `clk25` не работает: выходы «заморожены», FSM стоит, heartbeat не переключается,
при этом пин `LOCK` = 1. Моно- и блочная сборки на той же плате работают.

---

## 1. Коротко о системе

- Плата: Tang Primer 25K (GW5A-25B, `GW5A-LV25MG121NC1/I0`), Dock с кварцем 50 МГц на E2.
- Внешний ЛА: Sipeed SLogic16U3, sigrok-cli, 25 MSps.
- Кабель: `USB Debugger A`, location **753** (`programmer_cli --device GW5A-25B --run 2`), кабель 754 — фантомный, вешает CLI.
- Проект: Gowin V1.9.12.04, `gw_sh`, `open_project dt.gprj; run all`.
- PLLA: FCLKIN=50 МГц, IDIV=1, FBDIV=1, MDIV=20 (VCO 1000 МГц), ODIV0=40 → **clk25 = 25 МГц**.
- Цепочка: 24-бит PCM → усиление 0.668 → интерполятор ×128 (7 halfband, 26-битные отсчёты Q1.25,
  один общий MAC 18×27 на все ступени и оба канала) → два ΣΔ-модулятора (`sdm_core`, 7-бит) → UART-дамп.
- Тактирование: один домен `clk25`. `rst = ~lock_s[1]`, `lock_s` — 2-ФФ синхронизатор `pll_lock` по `clk25`.

---

## 2. Симптом (что видно на железе)

Стерео-сборка прошивается, устройство отвечает:

```
ID Code is: 0x0001281B
User Code is: 0x00006D94      (совпадает с прошитым .fs)
Status Code is: 0x70026020
```

Захват ЛА 100–200 мс @25 MSps (пины J3.1…J3.8) — **все каналы статические, ни одного фронта**:

| LA канал | Пин J3 | Сигнал в `dt_dbg` | Уровень |
|---|---|---|---|
| D0 | J3.6 | `j3_out[5]` = dumping (st==3) | 0 |
| D1 | J3.7 | `j3_out[6]` = k_out[7] | 0 |
| D2 | J3.8 | `j3_out[7]` = const 1 | 1 |
| D3 | J3.1 | `j3_out[0]` = pcm_valid | 0 |
| D4 | J3.4 | `j3_out[3]` = pch (в диагностике — `cool[19]`) | 0 |
| D5 | J3.5 | `j3_out[4]` = `pll_lock` | **1** |
| D6 | J3.2 | `j3_out[1]` = UART TX (idle=1) | 1 |
| D7 | J3.3 | `j3_out[2]` = feeding (st==2) | 0 |

(Маппинг каналов ЛА на пины именно такой: D0→J3.6, D1→J3.7, D2→J3.8, D3→J3.1, D4→J3.4, D5→J3.5, D6→J3.2, D7→J3.3.)

Ключевой диагностический факт: в сборке, где `j3_out[3] = cool[19]` (бит 24-битного счётчика паузы),
**heartbeat не переключается** за 200 мс. При 25 МГц `cool[19]` должен менять состояние каждые 2^20 тактов ≈ 42 мс.
То есть либо не тикает `clk25`, либо счётчик/регистры этого домена не обновляются.

При этом `LOCK` на пине = 1, т.е. PLL сообщает захват.

---

## 3. Что НЕ является причиной (проверено)

- **Плата и ЛА живы:** сразу после этого прошивается блочная сборка (`dbg.gprj`/`sdm_dbg.v`) и на тех же
  каналах видны BCK 3.125 МГц (187 497 фронтов/60 мс), LRCK 97.65 кГц, UART 1 Мбод (271 кадр), знак синуса
  190 Гц, LOCK=1, знак k. Т.е. пины, кабель, анализатор и PLL-конфигурация в целом рабочие.
- **Прошивка доходит:** User Code на устройстве совпадает с User Code прошитого `.fs` (проверено `--run 0`).
- **Не параметр COOL:** замена `COOL` (750000 → 250000 → литерал `24'd250000`) ничего не меняет.
- **Не initial-блоки:** удаление `initial` из `hb_stage` ничего не меняет.
- **Не маппинг пинов:** отчёт PnR подтверждает K2/K1/L1/L2/K4/J4/G1/G2 (см. `dbg.cst`).

---

## 4. Что работает и проверено (для контекста)

- **Моно-тракт (26 бит, общий MAC) на железе — bit-exact PASS:** дамп k[8192…8447] совпал с
  Python-моделью, 0 ошибок UART, 4 дампа × 256 кодов. Ресурсы: 11/28 DSP, FF 5515 (24 %), Fmax 27.375 МГц при 25.
- **Стерео в симуляции — bit-exact PASS:** `tb_dt_chain_st.v`, L=32768 и R=32768 кодов, 0 расхождений.
  Топ-уровень `dt_dbg` в симуляции выдал ожидаемую строку `2423232417161616` (L k[8192:8196], R k[8192:8196]).
- **Стерео синтез:** DSP 19/28 (68 %), FF 10367/23280 (45 %), Logic 13791/23040 (60 %),
  `clk25`: Fmax 25.397 МГц при ограничении 25, setup/hold нарушений 0, TNS 0.

Отчёты: `rtl/impl/pnr/sdm_dbg.rpt.txt`, `rtl/impl/pnr/sdm_dbg.tr`, `rtl/impl/gwsynthesis/sdm_dbg_syn_rsc.xml`,
логи сборки `rtl/build_st*.log`.

---

## 5. Гипотезы (ранжированы)

1. **`clk25` не доходит до логики в этой сборке.** PLL даёт LOCK, но CLKOUT0 не маршрутизируется/не
   включается, либо тактовый нет попадает на глобальный ресурс. Проверить раздел Clock Resource в `.tr`,
   имена тактовых нетов в `.vg`, и собрать минимальный тест: пин = `clk25` (через делитель), пин = `clk` (50 МГц).
2. **`rst` не снимается.** `rst = ~lock_s[1]`; если `lock_s` не тикает (см. п.1), `rst` держится 1, все регистры
   в сбросе — это ровно наблюдаемая картина (все выходы = значения сброса/константы).
3. **Синтез/фиттер «съел» часть схемы.** В логе есть `WARN (NL0002)` о sweep `coef_rom_2..6` и `pcm_rom_r`.
   Проверить, что после sweep ROM-ы заменены эквивалентом, а не удалены (посмотреть `.vg`: есть ли логика
   коэффициентов/правого ROM).
4. **Маргинальный тайминг 25.397 МГц** (запас 1.6 %). На кремнии возможен сбой, но он бы портил данные,
   а не «замораживал» домен; проверить, воспроизводится ли на пониженной тактовой (PLL 12.5 МГц).
5. **Проблема именно стерео-структуры:** два банка истории (`hist0/hist1`) + канальный тег. Бисекция:
   собрать `dt_dbg` с `dt_chain`, но `pch` жёстко 0 (моно-поток через стерео-хардвер); затем моно-`dt_chain`
   (один банк) со стерео-FSM; и т.д.

---

## 6. Как воспроизвести

```powershell
# сборка стерео
cd D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl
'open_project dt.gprj
run all
exit' | & 'D:\Gowin\Gowin_V1.9.12.04_x64\IDE\bin\gw_sh.exe' *> build.log
# прошивка (SRAM, run 4 на этой плате даёт ошибку read-back verify — использовать run 2)
& 'D:\Gowin\Gowin_V1.9.12.04_x64\Programmer\bin\programmer_cli.exe' `
  --device GW5A-25B --cable "USB Debugger A" --location 753 --run 2 `
  --fsFile impl\pnr\sdm_dbg.fs
# захват ЛА (UART на D6 = бит 6)
$s = "$env:TEMP\SLogic\sigrok-cli-73180c8c9d3dc907\bin\sigrok-cli.exe"
& $s -d sipeed-slogic-analyzer --config samplerate=25m `
   --channels D0,D1,D2,D3,D4,D5,D6,D7 --samples 5000000 -o cap.sr
# декод и сверка (ожидаемые окна) — скрипты в rtl: check_dt_st.py, check_dt_hw.py
python rtl\check_dt_st.py cap.sr
```

Симуляция стерео (Icarus 14):

```powershell
cd rtl
& 'C:\iverilog\bin\iverilog.exe' -g2005 -o tb_st.vvp hb_stage.v interp_cascade.v interp_coeffs.v `
   sdm_core.v dt_chain.v tb_dt_chain_st.v
& 'C:\iverilog\bin\vvp.exe' tb_st.vvp
# ожидается: L=32768 R=32768 errors=0, RESULT: PASS
```

Симуляция топ-уровня: `plla_stub25.v` (в `%TEMP%\kilo\p2sim\`, 25 МГц) + TB с `defparam ... N_CAP=4,
CAP_OFF=8192, COOL=200`; ожидаемая строка дампа `2423232417161616`.

---

## 7. Исходники (полные тексты)
### `dt_dbg.v` — топ стерео-отладки: PLLA, FSM подачи/захвата/дампа

```verilog
// ============================================================================
//  dt_dbg — stereo hardware bring-up of PCM -> gain -> interp x128 -> SDM
//
//  Each round: reset the chain, feed 256 stereo pairs (L then R) from the test
//  ROMs, capture 256 k-codes per channel starting at CAP_OFF, then dump
//  2*N_CAP hex chars of L followed by 2*N_CAP of R + LF at 1 Mbaud.
// ============================================================================
`default_nettype none

module dt_dbg #(
    parameter integer N_CAP  = 256,
    parameter [15:0]  CAP_OFF = 16'd8192,
    parameter [23:0]  COOL    = 24'd250000
) (
    input  wire       clk,
    output wire [7:0] j3_out
);
    wire gw_gnd = 1'b0;
    wire clk25, pll_lock;

    PLLA pll_i (
        .LOCK(pll_lock), .CLKOUT0(clk25),
        .CLKOUT1(), .CLKOUT2(), .CLKOUT3(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(), .CLKFBOUT(), .MDRDO(),
        .CLKIN(clk), .CLKFB(gw_gnd), .RESET(gw_gnd), .PLLPWD(gw_gnd), .RESET_I(gw_gnd), .RESET_O(gw_gnd),
        .PSSEL({3{gw_gnd}}), .PSDIR(gw_gnd), .PSPULSE(gw_gnd), .SSCPOL(gw_gnd), .SSCON(gw_gnd),
        .SSCMDSEL({6{gw_gnd}}), .SSCMDSEL_FRAC({3{gw_gnd}}),
        .MDCLK(gw_gnd), .MDOPC({2{gw_gnd}}), .MDAINC(gw_gnd), .MDWDI({8{gw_gnd}})
    );
    defparam pll_i.FCLKIN = "50";
    defparam pll_i.IDIV_SEL = 0;
    defparam pll_i.FBDIV_SEL = 0;
    defparam pll_i.CLKFB_SEL = "INTERNAL";
    defparam pll_i.ODIV0_SEL = 40;
    defparam pll_i.ODIV0_FRAC_SEL = 0;
    defparam pll_i.ODIV1_SEL = 8;
    defparam pll_i.ODIV2_SEL = 8;
    defparam pll_i.ODIV3_SEL = 8;
    defparam pll_i.ODIV4_SEL = 8;
    defparam pll_i.ODIV5_SEL = 8;
    defparam pll_i.ODIV6_SEL = 8;
    defparam pll_i.MDIV_SEL = 20;
    defparam pll_i.MDIV_FRAC_SEL = 0;
    defparam pll_i.CLKOUT0_EN = "TRUE";
    defparam pll_i.CLKOUT1_EN = "FALSE";
    defparam pll_i.CLKOUT2_EN = "FALSE";
    defparam pll_i.CLKOUT3_EN = "FALSE";
    defparam pll_i.CLKOUT4_EN = "FALSE";
    defparam pll_i.CLKOUT5_EN = "FALSE";
    defparam pll_i.CLKOUT6_EN = "FALSE";
    defparam pll_i.CLKOUT0_DT_DIR = 1'b1;
    defparam pll_i.CLKOUT1_DT_DIR = 1'b1;
    defparam pll_i.CLKOUT2_DT_DIR = 1'b1;
    defparam pll_i.CLKOUT3_DT_DIR = 1'b1;
    defparam pll_i.CLK0_IN_SEL = 1'b0;
    defparam pll_i.CLK0_OUT_SEL = 1'b0;
    defparam pll_i.CLK1_IN_SEL = 1'b0;
    defparam pll_i.CLK1_OUT_SEL = 1'b0;
    defparam pll_i.CLK2_IN_SEL = 1'b0;
    defparam pll_i.CLK2_OUT_SEL = 1'b0;
    defparam pll_i.CLK3_IN_SEL = 2'b00;
    defparam pll_i.CLK4_IN_SEL = 2'b00;
    defparam pll_i.CLK4_OUT_SEL = 1'b0;
    defparam pll_i.CLK5_IN_SEL = 1'b0;
    defparam pll_i.CLK5_OUT_SEL = 1'b0;
    defparam pll_i.CLK6_IN_SEL = 1'b0;
    defparam pll_i.CLK6_OUT_SEL = 1'b0;
    defparam pll_i.CLKOUT0_PE_COARSE = 0;
    defparam pll_i.CLKOUT0_PE_FINE = 0;
    defparam pll_i.CLKOUT1_PE_COARSE = 0;
    defparam pll_i.CLKOUT1_PE_FINE = 0;
    defparam pll_i.CLKOUT2_PE_COARSE = 0;
    defparam pll_i.CLKOUT2_PE_FINE = 0;
    defparam pll_i.CLKOUT3_PE_COARSE = 0;
    defparam pll_i.CLKOUT3_PE_FINE = 0;
    defparam pll_i.CLKOUT4_PE_COARSE = 0;
    defparam pll_i.CLKOUT4_PE_FINE = 0;
    defparam pll_i.CLKOUT5_PE_COARSE = 0;
    defparam pll_i.CLKOUT5_PE_FINE = 0;
    defparam pll_i.CLKOUT6_PE_COARSE = 0;
    defparam pll_i.CLKOUT6_PE_FINE = 0;
    defparam pll_i.DE0_EN = "FALSE";
    defparam pll_i.DE1_EN = "FALSE";
    defparam pll_i.DE2_EN = "FALSE";
    defparam pll_i.DE3_EN = "FALSE";
    defparam pll_i.DE4_EN = "FALSE";
    defparam pll_i.DE5_EN = "FALSE";
    defparam pll_i.DE6_EN = "FALSE";
    defparam pll_i.DYN_DPA_EN = "FALSE";
    defparam pll_i.DYN_PE0_SEL = "FALSE";
    defparam pll_i.DYN_PE1_SEL = "FALSE";
    defparam pll_i.DYN_PE2_SEL = "FALSE";
    defparam pll_i.DYN_PE3_SEL = "FALSE";
    defparam pll_i.DYN_PE4_SEL = "FALSE";
    defparam pll_i.DYN_PE5_SEL = "FALSE";
    defparam pll_i.DYN_PE6_SEL = "FALSE";
    defparam pll_i.RESET_I_EN = "FALSE";
    defparam pll_i.RESET_O_EN = "FALSE";
    defparam pll_i.SSC_EN = "FALSE";
    defparam pll_i.CLKOUT0_DT_STEP = 0;
    defparam pll_i.CLKOUT1_DT_STEP = 0;
    defparam pll_i.CLKOUT2_DT_STEP = 0;
    defparam pll_i.CLKOUT3_DT_STEP = 0;

    reg [1:0] lock_s;
    wire rst = ~lock_s[1];
    always @(posedge clk25) lock_s <= {lock_s[0], pll_lock};

    // ---- chain ----
    reg  [8:0]  paddr;
    reg         pch;
    reg         chain_rst;
    wire [23:0] pcm_rom_l, pcm_rom_r;
    wire        pcm_ready;
    wire signed [7:0]  k_out;
    wire        k_valid, k_ch;

    pcm_rom   rom_l (.addr(paddr[7:0]), .data(pcm_rom_l));
    pcm_rom_r rom_r (.addr(paddr[7:0]), .data(pcm_rom_r));

    reg [1:0] st;                       // 0 wait, 1 reset, 2 feed, 3 dump
    reg       fed;
    wire pcm_valid = (st == 2'd2) && !fed;

    dt_chain chain (
        .clk(clk25), .rst(rst | chain_rst),
        .pcm_valid(pcm_valid), .pcm_ch(pch),
        .pcm(pch ? pcm_rom_r : pcm_rom_l), .pcm_ready(pcm_ready),
        .k_out(k_out), .k_valid(k_valid), .k_ch(k_ch)
    );

    // ---- per-channel capture ----
    reg [15:0] kidx_l, kidx_r;
    reg [8:0]  wp_l, wp_r;
    reg [7:0]  kmem_l [0:255];
    reg [7:0]  kmem_r [0:255];

    wire cap_done = (kidx_l >= (CAP_OFF + N_CAP)) && (kidx_r >= (CAP_OFF + N_CAP));
    wire feed_done = fed;

    // ---- UART dump (1 Mbaud at 25 MHz) ----
    localparam [15:0] DBT  = 16'd24;
    localparam [10:0] CEND = 4 * N_CAP;          // L payload + R payload
    reg [10:0] cidx;
    reg        baud_busy;
    reg [9:0]  shreg_d;
    reg [3:0]  bitc_d;
    reg [15:0] baud_cnt_d;
    reg        tx_r;

    wire       second  = (cidx >= (2 * N_CAP));   // 1 = R half
    wire [10:0] cidx2  = second ? (cidx - (2 * N_CAP)) : cidx;
    wire [8:0] ridx    = (cidx2 >= (2 * N_CAP)) ? 9'd0 : cidx2[8:1];
    wire [7:0] membyte = second ? kmem_r[ridx] : kmem_l[ridx];
    wire [3:0] nib     = cidx2[0] ? membyte[3:0] : membyte[7:4];
    wire [7:0] ch_data = (cidx >= CEND) ? 8'h0A :
                         (nib < 4'd10 ? (8'h30 + {4'b0, nib}) : (8'h37 + {4'b0, nib}));

    reg [23:0] cool;

    always @(posedge clk25) begin
        if (rst) begin
            st <= 2'd0; paddr <= 9'd0; pch <= 1'b0; fed <= 1'b0; chain_rst <= 1'b0;
            kidx_l <= 16'd0; kidx_r <= 16'd0; wp_l <= 9'd0; wp_r <= 9'd0;
            cidx <= 11'd0; baud_busy <= 1'b0; shreg_d <= 10'h3FF; bitc_d <= 4'd0;
            baud_cnt_d <= 16'd0; tx_r <= 1'b1; cool <= 24'd0;
        end else begin
            chain_rst <= 1'b0;
            case (st)
            2'd0: begin
                if (cool == 24'd250000) begin         // 10 ms
                    st <= 2'd1; chain_rst <= 1'b1; cool <= 24'd0;
                    paddr <= 9'd0; pch <= 1'b0; kidx_l <= 16'd0; kidx_r <= 16'd0;
                    wp_l <= 9'd0; wp_r <= 9'd0; cidx <= 11'd0;
                end else cool <= cool + 24'd1;
            end
            2'd1: begin
                st <= 2'd2;
                paddr <= 9'd0; pch <= 1'b0; kidx_l <= 16'd0; kidx_r <= 16'd0;
                wp_l <= 9'd0; wp_r <= 9'd0;
            end
            2'd2: begin
                if (pcm_valid && pcm_ready) begin
                    if (pch) begin
                        pch <= 1'b0;
                        if (paddr == 9'd255) fed <= 1'b1;
                        else paddr <= paddr + 9'd1;
                    end else pch <= 1'b1;
                end
                if (k_valid) begin
                    if (k_ch) begin
                        if (kidx_r >= CAP_OFF && kidx_r < CAP_OFF + N_CAP) begin
                            kmem_r[wp_r[7:0]] <= k_out;
                            wp_r <= wp_r + 9'd1;
                        end
                        kidx_r <= kidx_r + 16'd1;
                    end else begin
                        if (kidx_l >= CAP_OFF && kidx_l < CAP_OFF + N_CAP) begin
                            kmem_l[wp_l[7:0]] <= k_out;
                            wp_l <= wp_l + 9'd1;
                        end
                        kidx_l <= kidx_l + 16'd1;
                    end
                end
                if (feed_done && cap_done) begin
                    st <= 2'd3; cidx <= 11'd0; baud_busy <= 1'b0;
                end
            end
            2'd3: begin
                if (!baud_busy) begin
                    shreg_d    <= {1'b1, ch_data, 1'b0};
                    baud_cnt_d <= 16'd0;
                    bitc_d     <= 4'd0;
                    baud_busy  <= 1'b1;
                    cidx       <= cidx + 11'd1;
                end else if (baud_cnt_d < DBT) begin
                    baud_cnt_d <= baud_cnt_d + 16'd1;
                end else begin
                    baud_cnt_d <= 16'd0;
                    shreg_d    <= {1'b1, shreg_d[9:1]};
                    if (bitc_d == 4'd9) begin
                        baud_busy <= 1'b0;
                        if (cidx == CEND + 11'd1) st <= 2'd0;
                    end else begin
                        bitc_d <= bitc_d + 4'd1;
                    end
                end
            end
            endcase
            tx_r <= (st == 2'd3 && baud_busy) ? shreg_d[0] : 1'b1;
        end
    end

    assign j3_out[0] = pcm_valid;
    assign j3_out[1] = tx_r;
    assign j3_out[2] = (st == 2'd2);
    assign j3_out[3] = cool[19];    // DIAG: heartbeat
    assign j3_out[4] = pll_lock;
    assign j3_out[5] = (st == 2'd3);
    assign j3_out[6] = k_out[7];
    assign j3_out[7] = 1'b1;

endmodule

`default_nettype wire
```

### `dt_chain.v` — стерео-тракт: gain → interp → 2×sdm

```verilog
// ============================================================================
//  dt_chain — stereo PCM -> gain 0.668 -> interp x128 (26-bit) -> 2x SDM
//
//  PCM input is channel-tagged (pcm_ch) and accepted one sample at a time with
//  pcm_ready. The gain, the interpolator (one shared MAC) and the output scaling
//  are shared between channels; only the SDM cores are per-channel.
//  Output is channel-tagged (k_ch) with k_valid pulses.
//
//  Bit-exact with dt_model_st.py (FSMP = 25).
// ============================================================================
`default_nettype none

module dt_chain (
    input  wire               clk,
    input  wire               rst,
    input  wire               pcm_valid,
    input  wire               pcm_ch,
    input  wire signed [23:0] pcm,
    output wire               pcm_ready,
    output wire signed [7:0]  k_out,
    output wire               k_valid,
    output wire               k_ch
);
    // ---- headroom gain 0.668 (Q1.17) ----
    wire signed [25:0] x26  = {pcm, 2'b00};                   // Q1.23 -> Q1.25
    wire signed [43:0] gpr  = x26 * 18'sd87556;
    wire signed [43:0] gsh  = (gpr + 44'sd65536) >>> 17;
    wire signed [25:0] gsat = (gsh > 44'sd33554431)  ? 26'sd33554431 :
                              (gsh < -44'sd33554432) ? -26'sd33554432 : gsh[25:0];

    // ---- interpolator (channel-tagged, shared) ----
    wire               i_ready, i_valid, i_ch;
    wire signed [25:0] i_data;
    interp_cascade interp (
        .clk(clk), .rst(rst),
        .in_valid(pcm_valid), .in_ch(pcm_ch), .in_data(gsat), .in_ready(i_ready),
        .out_valid(i_valid), .out_ch(i_ch), .out_data(i_data), .out_ready(1'b1)
    );
    assign pcm_ready = i_ready;

    // ---- Q1.25 -> modulator units ----
    wire signed [32:0] p63  = i_data * 8'sd63;
    wire signed [32:0] psh  = (p63 + 33'sd4) >>> 3;
    wire signed [28:0] xint = (psh > 33'sd268435455)  ? 29'sd268435455 :
                              (psh < -33'sd268435456) ? -29'sd268435456 : psh[28:0];

    // ---- two modulators ----
    wire signed [7:0] k0, k1;
    wire              v0, v1;

    sdm_core core0 (.clk(clk), .rst(rst), .in_valid(i_valid & ~i_ch), .x_in(xint),
                    .k_out(k0), .out_valid(v0));
    sdm_core core1 (.clk(clk), .rst(rst), .in_valid(i_valid &  i_ch), .x_in(xint),
                    .k_out(k1), .out_valid(v1));

    // channel tag delayed exactly like the core's 1-cycle out_valid
    reg iv_d, ich_d;
    always @(posedge clk) begin
        iv_d  <= i_valid;
        ich_d <= i_ch;
    end

    assign k_out   = ich_d ? k1 : k0;
    assign k_valid = iv_d;
    assign k_ch    = ich_d;

endmodule

`default_nettype wire
```

### `interp_cascade.v` — 7 ступеней, общий MAC, канальный тег

```verilog
// ============================================================================
//  interp_cascade — 7 halfband stages x2 (x128), 26-bit stereo samples
//  One shared 18x27 MAC served to all stages; stages can overlap in MAC, so a
//  priority grant serialises them. Samples carry a channel bit so the same
//  hardware interpolates L and R with per-channel histories.
// ============================================================================
`default_nettype none

module interp_cascade (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    input  wire               in_ch,
    input  wire signed [25:0] in_data,
    output wire               in_ready,
    output wire               out_valid,
    output wire               out_ch,
    output wire signed [25:0] out_data,
    input  wire               out_ready
);

    wire               v [0:7];
    wire               r [0:7];
    wire               c [0:7];
    wire signed [25:0] d [0:7];

    wire [5:0] ca0;
    wire [3:0] ca1;
    wire [2:0] ca2, ca3, ca4, ca5, ca6;
    wire signed [17:0] cd0, cd1, cd2, cd3, cd4, cd5, cd6;

    coef_rom_0 rom0 (.addr(ca0), .data(cd0));
    coef_rom_1 rom1 (.addr(ca1), .data(cd1));
    coef_rom_2 rom2 (.addr(ca2), .data(cd2));
    coef_rom_3 rom3 (.addr(ca3), .data(cd3));
    coef_rom_4 rom4 (.addr(ca4), .data(cd4));
    coef_rom_5 rom5 (.addr(ca5), .data(cd5));
    coef_rom_6 rom6 (.addr(ca6), .data(cd6));

    assign v[0] = in_valid;
    assign c[0] = in_ch;
    assign d[0] = in_data;
    assign in_ready  = r[0];
    assign out_valid = v[7];
    assign out_ch    = c[7];
    assign out_data  = d[7];
    assign r[7]      = out_ready;

    wire        m0, m1, m2, m3, m4, m5, m6;
    wire        g0, g1, g2, g3, g4, g5, g6;
    assign g0 = m0;
    assign g1 = m1 & ~m0;
    assign g2 = m2 & ~m0 & ~m1;
    assign g3 = m3 & ~m0 & ~m1 & ~m2;
    assign g4 = m4 & ~m0 & ~m1 & ~m2 & ~m3;
    assign g5 = m5 & ~m0 & ~m1 & ~m2 & ~m3 & ~m4;
    assign g6 = m6 & ~m0 & ~m1 & ~m2 & ~m3 & ~m4 & ~m5;

    wire signed [25:0] x1_0, x2_0, x1_1, x2_1, x1_2, x2_2;
    wire signed [25:0] x1_3, x2_3, x1_4, x2_4, x1_5, x2_5, x1_6, x2_6;
    wire signed [44:0] prod;

    hb_stage #(.L(100), .AW(6)) s0 (.clk(clk), .rst(rst), .in_valid(v[0]), .in_ch(c[0]), .in_data(d[0]),
        .in_ready(r[0]), .out_valid(v[1]), .out_ch(c[1]), .out_data(d[1]), .out_ready(r[1]),
        .caddr(ca0), .mac_req(m0), .mac_gnt(g0), .x1(x1_0), .x2(x2_0), .prod(prod));
    hb_stage #(.L(18), .AW(4))  s1 (.clk(clk), .rst(rst), .in_valid(v[1]), .in_ch(c[1]), .in_data(d[1]),
        .in_ready(r[1]), .out_valid(v[2]), .out_ch(c[2]), .out_data(d[2]), .out_ready(r[2]),
        .caddr(ca1), .mac_req(m1), .mac_gnt(g1), .x1(x1_1), .x2(x2_1), .prod(prod));
    hb_stage #(.L(14), .AW(3))  s2 (.clk(clk), .rst(rst), .in_valid(v[2]), .in_ch(c[2]), .in_data(d[2]),
        .in_ready(r[2]), .out_valid(v[3]), .out_ch(c[3]), .out_data(d[3]), .out_ready(r[3]),
        .caddr(ca2), .mac_req(m2), .mac_gnt(g2), .x1(x1_2), .x2(x2_2), .prod(prod));
    hb_stage #(.L(12), .AW(3))  s3 (.clk(clk), .rst(rst), .in_valid(v[3]), .in_ch(c[3]), .in_data(d[3]),
        .in_ready(r[3]), .out_valid(v[4]), .out_ch(c[4]), .out_data(d[4]), .out_ready(r[4]),
        .caddr(ca3), .mac_req(m3), .mac_gnt(g3), .x1(x1_3), .x2(x2_3), .prod(prod));
    hb_stage #(.L(12), .AW(3))  s4 (.clk(clk), .rst(rst), .in_valid(v[4]), .in_ch(c[4]), .in_data(d[4]),
        .in_ready(r[4]), .out_valid(v[5]), .out_ch(c[5]), .out_data(d[5]), .out_ready(r[5]),
        .caddr(ca4), .mac_req(m4), .mac_gnt(g4), .x1(x1_4), .x2(x2_4), .prod(prod));
    hb_stage #(.L(12), .AW(3))  s5 (.clk(clk), .rst(rst), .in_valid(v[5]), .in_ch(c[5]), .in_data(d[5]),
        .in_ready(r[5]), .out_valid(v[6]), .out_ch(c[6]), .out_data(d[6]), .out_ready(r[6]),
        .caddr(ca5), .mac_req(m5), .mac_gnt(g5), .x1(x1_5), .x2(x2_5), .prod(prod));
    hb_stage #(.L(12), .AW(3))  s6 (.clk(clk), .rst(rst), .in_valid(v[6]), .in_ch(c[6]), .in_data(d[6]),
        .in_ready(r[6]), .out_valid(v[7]), .out_ch(c[7]), .out_data(d[7]), .out_ready(r[7]),
        .caddr(ca6), .mac_req(m6), .mac_gnt(g6), .x1(x1_6), .x2(x2_6), .prod(prod));

    // ---- shared MAC operand mux (granted stage only) ----
    wire signed [25:0] x1s = g0 ? x1_0 : g1 ? x1_1 : g2 ? x1_2 : g3 ? x1_3 :
                             g4 ? x1_4 : g5 ? x1_5 : g6 ? x1_6 : 26'sd0;
    wire signed [25:0] x2s = g0 ? x2_0 : g1 ? x2_1 : g2 ? x2_2 : g3 ? x2_3 :
                             g4 ? x2_4 : g5 ? x2_5 : g6 ? x2_6 : 26'sd0;
    wire signed [17:0] cs  = g0 ? cd0 : g1 ? cd1 : g2 ? cd2 : g3 ? cd3 :
                             g4 ? cd4 : g5 ? cd5 : g6 ? cd6 : 18'sd0;

    assign prod = cs * (x1s + x2s);          // 18 x 27 -> 45 bit

endmodule

`default_nettype wire
```

### `hb_stage.v` — ступень halfband: 2 банка истории, mac_req/gnt

```verilog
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
```

### `sdm_core.v` — ΣΔ-ядро 5-го порядка

```verilog
// ============================================================================
//  sdm_core — 5th-order multibit sigma-delta modulator (AK4499EX MBD path)
//
//  Bit-exact hardware twin of sdm_golden_model.py (golden_vectors.txt).
//  Structure (error feedback, cascade of sections, b0 = 1 in every section):
//      f  = s1[0] + s1[1] + s1[2]
//      y  = x_in + f
//      k  = clip( round_half_up(y / 2^22), -63 .. +63 )
//      e  = (k << 22) - y
//      u  = e
//      for i = 0..2:
//          o      = u + s1[i]
//          s1[i] <= (B1[i]*u + 2^13) >>> 14  -  (A1[i]*o + 2^13) >>> 14  + s2[i]
//          s2[i] <= (B2[i]*u + 2^13) >>> 14  -  (A2[i]*o + 2^13) >>> 14
//          u      = o
//      clamp s1[i], s2[i] to +-2 LSB = +-8388608
//  All shifts are arithmetic; rounding constant = 2^(FRAC_C-1) = 8192, matching Python.
//
//  Fixed point: FRAC_S = 22 (states/input/output in LSB units of 1 DAC step),
//               FRAC_C = 14 (coefficients Q3.14).
//  One sample per clk, latency 1 (k_out/out_valid registered).
//  Reset: synchronous, active high, clears states and pipeline.
// ============================================================================
`default_nettype none
`timescale 1ns/1ps

module sdm_core (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    input  wire signed [28:0] x_in,      // x * 63 * 2^22 (LSB units), signed
    output reg  signed [7:0]  k_out,     // -63..+63
    output reg                out_valid
);

    // ---- final coefficients, Q3.14 (SPEC §4.1) ----
    localparam signed [16:0] B1_0 = 17'sh1C000;   // -16384
    localparam signed [16:0] A1_0 = 17'sh1C99D;   // -13923
    localparam signed [16:0] B2_0 = 17'sh00000;
    localparam signed [16:0] A2_0 = 17'sh00000;

    localparam signed [16:0] B1_1 = 17'sh18003;   // -32765
    localparam signed [16:0] A1_1 = 17'sh187AD;   // -30803
    localparam signed [16:0] B2_1 = 17'sh04000;   // +16384
    localparam signed [16:0] A2_1 = 17'sh039EC;   // +14828

    localparam signed [16:0] B1_2 = 17'sh18008;   // -32760
    localparam signed [16:0] A1_2 = 17'sh19043;   // -28605
    localparam signed [16:0] B2_2 = 17'sh04000;   // +16384
    localparam signed [16:0] A2_2 = 17'sh03139;   // +12601

    localparam signed [24:0] CLAMP_S = 25'sd8388608;   // 2 LSB << 22

    // ---- state registers (25-bit: clamp value +8388608 must be representable) ----
    reg signed [24:0] s1_0, s1_1, s1_2;
    reg signed [24:0] s2_0, s2_1, s2_2;

    // ---- combinational datapath ----
    // f: sum of first states (26..27 bits), y: x + f (30 bits + headroom)
    wire signed [26:0] f  = s1_0 + s1_1 + s1_2;
    wire signed [29:0] y  = x_in + f;
    wire signed [30:0] yr = y + 31'sd2097152;          // + 2^21 (round half up)
    wire signed [31:0] kf = yr >>> 22;

    wire signed [7:0] k = (kf > 32'sd63)  ? 8'sd63 :
                          (kf < -32'sd63) ? -8'sd63 : kf[7:0];

    wire signed [29:0] v  = {k, 22'b0};               // k << 22, sign-correct in 30 bits
    wire signed [30:0] ef = v - y;
    wire signed [26:0] e  = ef[26:0];                  // |e| fits 27 bits by design (see SPEC §4.3)

    // section 0 (first order)
    wire signed [26:0] s1_0_se = {{2{s1_0[24]}}, s1_0};      // signed: keeps the expression signed
    wire signed [31:0] s2_0_se = {{7{s2_0[24]}}, s2_0};
    wire signed [26:0] u0 = e;
    wire signed [26:0] o0 = u0 + s1_0_se;
    wire signed [43:0] P_B1_0 = $signed(B1_0) * $signed({{17{u0[26]}}, u0});
    wire signed [43:0] P_A1_0 = $signed(A1_0) * $signed({{17{o0[26]}}, o0});
    wire signed [29:0] T_B1_0 = (P_B1_0 + 44'sd8192) >>> 14;
    wire signed [29:0] T_A1_0 = (P_A1_0 + 44'sd8192) >>> 14;
    wire signed [31:0] s1_0_nx = T_B1_0 - T_A1_0 + s2_0_se;

    // section 1 (biquad)
    wire signed [26:0] s1_1_se = {{2{s1_1[24]}}, s1_1};
    wire signed [31:0] s2_1_se = {{7{s2_1[24]}}, s2_1};
    wire signed [26:0] u1 = o0;
    wire signed [26:0] o1 = u1 + s1_1_se;
    wire signed [43:0] P_B1_1 = $signed(B1_1) * $signed({{17{u1[26]}}, u1});
    wire signed [43:0] P_A1_1 = $signed(A1_1) * $signed({{17{o1[26]}}, o1});
    wire signed [43:0] P_B2_1 = $signed(B2_1) * $signed({{17{u1[26]}}, u1});
    wire signed [43:0] P_A2_1 = $signed(A2_1) * $signed({{17{o1[26]}}, o1});
    wire signed [29:0] T_B1_1 = (P_B1_1 + 44'sd8192) >>> 14;
    wire signed [29:0] T_A1_1 = (P_A1_1 + 44'sd8192) >>> 14;
    wire signed [29:0] T_B2_1 = (P_B2_1 + 44'sd8192) >>> 14;
    wire signed [29:0] T_A2_1 = (P_A2_1 + 44'sd8192) >>> 14;
    wire signed [31:0] s1_1_nx = T_B1_1 - T_A1_1 + s2_1_se;
    wire signed [31:0] s2_1_nx = T_B2_1 - T_A2_1;

    // section 2 (biquad)
    wire signed [26:0] s1_2_se = {{2{s1_2[24]}}, s1_2};
    wire signed [31:0] s2_2_se = {{7{s2_2[24]}}, s2_2};
    wire signed [26:0] u2 = o1;
    wire signed [26:0] o2 = u2 + s1_2_se;
    wire signed [43:0] P_B1_2 = $signed(B1_2) * $signed({{17{u2[26]}}, u2});
    wire signed [43:0] P_A1_2 = $signed(A1_2) * $signed({{17{o2[26]}}, o2});
    wire signed [43:0] P_B2_2 = $signed(B2_2) * $signed({{17{u2[26]}}, u2});
    wire signed [43:0] P_A2_2 = $signed(A2_2) * $signed({{17{o2[26]}}, o2});
    wire signed [29:0] T_B1_2 = (P_B1_2 + 44'sd8192) >>> 14;
    wire signed [29:0] T_A1_2 = (P_A1_2 + 44'sd8192) >>> 14;
    wire signed [29:0] T_B2_2 = (P_B2_2 + 44'sd8192) >>> 14;
    wire signed [29:0] T_A2_2 = (P_A2_2 + 44'sd8192) >>> 14;
    wire signed [31:0] s1_2_nx = T_B1_2 - T_A1_2 + s2_2_se;
    wire signed [31:0] s2_2_nx = T_B2_2 - T_A2_2;

    // clamp helper: saturate a 32-bit signed value to +-CLAMP_S
    function signed [24:0] sat;
        input signed [31:0] v;
        begin
            if (v > 32'sd8388608)       sat = CLAMP_S;
            else if (v < -32'sd8388608) sat = -CLAMP_S;
            else                        sat = v[24:0];
        end
    endfunction

    wire signed [24:0] s1_0_c = sat(s1_0_nx);
    wire signed [24:0] s1_1_c = sat(s1_1_nx);
    wire signed [24:0] s1_2_c = sat(s1_2_nx);
    wire signed [24:0] s2_1_c = sat(s2_1_nx);
    wire signed [24:0] s2_2_c = sat(s2_2_nx);

    always @(posedge clk) begin
        if (rst) begin
            s1_0 <= 25'sd0; s1_1 <= 25'sd0; s1_2 <= 25'sd0;
            s2_0 <= 25'sd0; s2_1 <= 25'sd0; s2_2 <= 25'sd0;
            k_out <= 8'sd0;
            out_valid <= 1'b0;
        end else begin
            if (in_valid) begin
                s1_0 <= s1_0_c;
                s1_1 <= s1_1_c;
                s1_2 <= s1_2_c;
                s2_0 <= 25'sd0;             // section 0 is first order: B2 = A2 = 0
                s2_1 <= s2_1_c;
                s2_2 <= s2_2_c;
                k_out <= k;
            end
            out_valid <= in_valid;
        end
    end

endmodule

`default_nettype wire
```

### `interp_coeffs.v` — коэффициенты (Q1.17), ROM-кейсы

```verilog
// generated by interp_design.py - halfband odd-phase coefficients, Q1.17
// each ROM holds the first L/2 coefficients (folded symmetric FIR)
// stage 0: L=100 taps (symmetric), folded 50 MACs, sum = 131072
module coef_rom_0 (input wire [5:0] addr, output reg signed [17:0] data);
    always @(*) begin
        case (addr)
            6'd0: data = 18'sd0;
            6'd1: data = 18'sd0;
            6'd2: data = 18'sd0;
            6'd3: data = 18'sd0;
            6'd4: data = 18'sd0;
            6'd5: data = 18'sd0;
            6'd6: data = -18'sd1;
            6'd7: data = 18'sd1;
            6'd8: data = -18'sd2;
            6'd9: data = 18'sd3;
            6'd10: data = -18'sd4;
            6'd11: data = 18'sd6;
            6'd12: data = -18'sd9;
            6'd13: data = 18'sd13;
            6'd14: data = -18'sd18;
            6'd15: data = 18'sd24;
            6'd16: data = -18'sd32;
            6'd17: data = 18'sd42;
            6'd18: data = -18'sd55;
            6'd19: data = 18'sd72;
            6'd20: data = -18'sd92;
            6'd21: data = 18'sd116;
            6'd22: data = -18'sd146;
            6'd23: data = 18'sd181;
            6'd24: data = -18'sd224;
            6'd25: data = 18'sd275;
            6'd26: data = -18'sd335;
            6'd27: data = 18'sd405;
            6'd28: data = -18'sd487;
            6'd29: data = 18'sd583;
            6'd30: data = -18'sd694;
            6'd31: data = 18'sd822;
            6'd32: data = -18'sd970;
            6'd33: data = 18'sd1140;
            6'd34: data = -18'sd1335;
            6'd35: data = 18'sd1561;
            6'd36: data = -18'sd1822;
            6'd37: data = 18'sd2124;
            6'd38: data = -18'sd2477;
            6'd39: data = 18'sd2893;
            6'd40: data = -18'sd3389;
            6'd41: data = 18'sd3990;
            6'd42: data = -18'sd4735;
            6'd43: data = 18'sd5688;
            6'd44: data = -18'sd6958;
            6'd45: data = 18'sd8751;
            6'd46: data = -18'sd11511;
            6'd47: data = 18'sd16394;
            6'd48: data = -18'sd27637;
            6'd49: data = 18'sd83385;
            default: data = 18'sd0;
        endcase
    end
endmodule

// stage 1: L=18 taps (symmetric), folded 9 MACs, sum = 131072
module coef_rom_1 (input wire [3:0] addr, output reg signed [17:0] data);
    always @(*) begin
        case (addr)
            4'd0: data = 18'sd0;
            4'd1: data = -18'sd4;
            4'd2: data = 18'sd47;
            4'd3: data = -18'sd281;
            4'd4: data = 18'sd1125;
            4'd5: data = -18'sd3466;
            4'd6: data = 18'sd9009;
            4'd7: data = -18'sd22347;
            4'd8: data = 18'sd81453;
            default: data = 18'sd0;
        endcase
    end
endmodule

// stage 2: L=14 taps (symmetric), folded 7 MACs, sum = 131072
module coef_rom_2 (input wire [2:0] addr, output reg signed [17:0] data);
    always @(*) begin
        case (addr)
            3'd0: data = 18'sd0;
            3'd1: data = -18'sd12;
            3'd2: data = 18'sd196;
            3'd3: data = -18'sd1337;
            3'd4: data = 18'sd5716;
            3'd5: data = -18'sd19091;
            3'd6: data = 18'sd80064;
            default: data = 18'sd0;
        endcase
    end
endmodule

// stage 3: L=12 taps (symmetric), folded 6 MACs, sum = 131072
module coef_rom_3 (input wire [2:0] addr, output reg signed [17:0] data);
    always @(*) begin
        case (addr)
            3'd0: data = 18'sd0;
            3'd1: data = 18'sd26;
            3'd2: data = -18'sd499;
            3'd3: data = 18'sd3646;
            3'd4: data = -18'sd16397;
            3'd5: data = 18'sd78760;
            default: data = 18'sd0;
        endcase
    end
endmodule

// stage 4: L=12 taps (symmetric), folded 6 MACs, sum = 131072
module coef_rom_4 (input wire [2:0] addr, output reg signed [17:0] data);
    always @(*) begin
        case (addr)
            3'd0: data = 18'sd0;
            3'd1: data = 18'sd26;
            3'd2: data = -18'sd499;
            3'd3: data = 18'sd3646;
            3'd4: data = -18'sd16397;
            3'd5: data = 18'sd78760;
            default: data = 18'sd0;
        endcase
    end
endmodule

// stage 5: L=12 taps (symmetric), folded 6 MACs, sum = 131072
module coef_rom_5 (input wire [2:0] addr, output reg signed [17:0] data);
    always @(*) begin
        case (addr)
            3'd0: data = 18'sd0;
            3'd1: data = 18'sd26;
            3'd2: data = -18'sd499;
            3'd3: data = 18'sd3646;
            3'd4: data = -18'sd16397;
            3'd5: data = 18'sd78760;
            default: data = 18'sd0;
        endcase
    end
endmodule

// stage 6: L=12 taps (symmetric), folded 6 MACs, sum = 131072
module coef_rom_6 (input wire [2:0] addr, output reg signed [17:0] data);
    always @(*) begin
        case (addr)
            3'd0: data = 18'sd0;
            3'd1: data = 18'sd26;
            3'd2: data = -18'sd499;
            3'd3: data = 18'sd3646;
            3'd4: data = -18'sd16397;
            3'd5: data = 18'sd78760;
            default: data = 18'sd0;
        endcase
    end
endmodule
```

### `pcm_rom.v` — L PCM ROM (сгенерирован из pcm_l.txt)

```verilog
// generated from pcm_in.txt: 256 x 24-bit signed PCM test vector
module pcm_rom (input wire [7:0] addr, output reg signed [23:0] data);
    always @(*) begin
        case (addr)
            8'd0: data = 24'sd1485322;
            8'd1: data = 24'sd2507700;
            8'd2: data = 24'sd3479564;
            8'd3: data = 24'sd4381335;
            8'd4: data = 24'sd5194850;
            8'd5: data = 24'sd5903720;
            8'd6: data = 24'sd6493667;
            8'd7: data = 24'sd6952806;
            8'd8: data = 24'sd7271889;
            8'd9: data = 24'sd7444488;
            8'd10: data = 24'sd7467127;
            8'd11: data = 24'sd7339348;
            8'd12: data = 24'sd7063727;
            8'd13: data = 24'sd6645816;
            8'd14: data = 24'sd6094032;
            8'd15: data = 24'sd5419490;
            8'd16: data = 24'sd4635780;
            8'd17: data = 24'sd3758687;
            8'd18: data = 24'sd2805879;
            8'd19: data = 24'sd1796550;
            8'd20: data = 24'sd751032;
            8'd21: data = -24'sd309615;
            8'd22: data = -24'sd1364025;
            8'd23: data = -24'sd2390958;
            8'd24: data = -24'sd3369728;
            8'd25: data = -24'sd4280619;
            8'd26: data = -24'sd5105282;
            8'd27: data = -24'sd5827105;
            8'd28: data = -24'sd6431547;
            8'd29: data = -24'sd6906433;
            8'd30: data = -24'sd7242197;
            8'd31: data = -24'sd7432076;
            8'd32: data = -24'sd7472244;
            8'd33: data = -24'sd7361892;
            8'd34: data = -24'sd7103243;
            8'd35: data = -24'sd6701507;
            8'd36: data = -24'sd6164778;
            8'd37: data = -24'sd5503865;
            8'd38: data = -24'sd4732084;
            8'd39: data = -24'sd3864981;
            8'd40: data = -24'sd2920022;
            8'd41: data = -24'sd1916242;
            8'd42: data = -24'sd873862;
            8'd43: data = 24'sd186121;
            8'd44: data = 24'sd1242355;
            8'd45: data = 24'sd2273563;
            8'd46: data = 24'sd3258972;
            8'd47: data = 24'sd4178734;
            8'd48: data = 24'sd5014320;
            8'd49: data = 24'sd5748897;
            8'd50: data = 24'sd6367671;
            8'd51: data = 24'sd6858174;
            8'd52: data = 24'sd7210528;
            8'd53: data = 24'sd7417634;
            8'd54: data = 24'sd7475320;
            8'd55: data = 24'sd7382424;
            8'd56: data = 24'sd7140818;
            8'd57: data = 24'sd6755368;
            8'd58: data = 24'sd6233839;
            8'd59: data = 24'sd5586737;
            8'd60: data = 24'sd4827096;
            8'd61: data = 24'sd3970219;
            8'd62: data = 24'sd3033367;
            8'd63: data = 24'sd2035411;
            8'd64: data = 24'sd996453;
            8'd65: data = -24'sd62576;
            8'd66: data = -24'sd1120345;
            8'd67: data = -24'sd2155546;
            8'd68: data = -24'sd3147326;
            8'd69: data = -24'sd4075707;
            8'd70: data = -24'sd4921987;
            8'd71: data = -24'sd5669120;
            8'd72: data = -24'sd6302055;
            8'd73: data = -24'sd6808042;
            8'd74: data = -24'sd7176888;
            8'd75: data = -24'sd7401165;
            8'd76: data = -24'sd7476354;
            8'd77: data = -24'sd7400940;
            8'd78: data = -24'sd7176443;
            8'd79: data = -24'sd6807384;
            8'd80: data = -24'sd6301199;
            8'd81: data = -24'sd5668083;
            8'd82: data = -24'sd4920790;
            8'd83: data = -24'sd4074374;
            8'd84: data = -24'sd3145884;
            8'd85: data = -24'sd2154023;
            8'd86: data = -24'sd1118773;
            8'd87: data = -24'sd60986;
            8'd88: data = 24'sd998030;
            8'd89: data = 24'sd2036941;
            8'd90: data = 24'sd3034821;
            8'd91: data = 24'sd3971567;
            8'd92: data = 24'sd4828311;
            8'd93: data = 24'sd5587794;
            8'd94: data = 24'sd6234717;
            8'd95: data = 24'sd6756050;
            8'd96: data = 24'sd7141289;
            8'd97: data = 24'sd7382675;
            8'd98: data = 24'sd7475346;
            8'd99: data = 24'sd7417434;
            8'd100: data = 24'sd7210107;
            8'd101: data = 24'sd6857541;
            8'd102: data = 24'sd6366837;
            8'd103: data = 24'sd5747880;
            8'd104: data = 24'sd5013140;
            8'd105: data = 24'sd4177415;
            8'd106: data = 24'sd3257541;
            8'd107: data = 24'sd2272047;
            8'd108: data = 24'sd1240786;
            8'd109: data = 24'sd184531;
            8'd110: data = -24'sd875442;
            8'd111: data = -24'sd1917780;
            8'd112: data = -24'sd2921486;
            8'd113: data = -24'sd3866342;
            8'd114: data = -24'sd4733316;
            8'd115: data = -24'sd5504942;
            8'd116: data = -24'sd6165677;
            8'd117: data = -24'sd6702212;
            8'd118: data = -24'sd7103739;
            8'd119: data = -24'sd7362169;
            8'd120: data = -24'sd7472296;
            8'd121: data = -24'sd7431903;
            8'd122: data = -24'sd7241802;
            8'd123: data = -24'sd6905824;
            8'd124: data = -24'sd6430736;
            8'd125: data = -24'sd5826108;
            8'd126: data = -24'sd5104120;
            8'd127: data = -24'sd4279315;
            8'd128: data = -24'sd3368308;
            8'd129: data = -24'sd2389451;
            8'd130: data = -24'sd1362461;
            8'd131: data = -24'sd308025;
            8'd132: data = 24'sd752615;
            8'd133: data = 24'sd1798094;
            8'd134: data = 24'sd2807353;
            8'd135: data = 24'sd3760061;
            8'd136: data = 24'sd4637028;
            8'd137: data = 24'sd5420586;
            8'd138: data = 24'sd6094953;
            8'd139: data = 24'sd6646544;
            8'd140: data = 24'sd7064248;
            8'd141: data = 24'sd7339651;
            8'd142: data = 24'sd7467205;
            8'd143: data = 24'sd7444341;
            8'd144: data = 24'sd7271519;
            8'd145: data = 24'sd6952221;
            8'd146: data = 24'sd6492879;
            8'd147: data = 24'sd5902744;
            8'd148: data = 24'sd5193706;
            8'd149: data = 24'sd4380046;
            8'd150: data = 24'sd3478156;
            8'd151: data = 24'sd2506202;
            8'd152: data = 24'sd1483763;
            8'd153: data = 24'sd431436;
            8'd154: data = -24'sd629582;
            8'd155: data = -24'sd1677918;
            8'd156: data = -24'sd2692454;
            8'd157: data = -24'sd3652754;
            8'd158: data = -24'sd4539473;
            8'd159: data = -24'sd5334750;
            8'd160: data = -24'sd6022564;
            8'd161: data = -24'sd6589061;
            8'd162: data = -24'sd7022828;
            8'd163: data = -24'sd7315129;
            8'd164: data = -24'sd7460075;
            8'd165: data = -24'sd7454746;
            8'd166: data = -24'sd7299250;
            8'd167: data = -24'sd6996719;
            8'd168: data = -24'sd6553248;
            8'd169: data = -24'sd5977768;
            8'd170: data = -24'sd5281873;
            8'd171: data = -24'sd4479581;
            8'd172: data = -24'sd3587053;
            8'd173: data = -24'sd2622268;
            8'd174: data = -24'sd1604661;
            8'd175: data = -24'sd554729;
            8'd176: data = 24'sd506377;
            8'd177: data = 24'sd1557283;
            8'd178: data = 24'sd2576819;
            8'd179: data = 24'sd3544448;
            8'd180: data = 24'sd4440678;
            8'd181: data = 24'sd5247456;
            8'd182: data = 24'sd5948530;
            8'd183: data = 24'sd6529777;
            8'd184: data = 24'sd6979490;
            8'd185: data = 24'sd7288609;
            8'd186: data = 24'sd7450907;
            8'd187: data = 24'sd7463115;
            8'd188: data = 24'sd7324988;
            8'd189: data = 24'sd7039307;
            8'd190: data = 24'sd6611827;
            8'd191: data = 24'sd6051159;
            8'd192: data = 24'sd5368598;
            8'd193: data = 24'sd4577893;
            8'd194: data = 24'sd3694971;
            8'd195: data = 24'sd2737618;
            8'd196: data = 24'sd1725119;
            8'd197: data = 24'sd677870;
            8'd198: data = -24'sd383034;
            8'd199: data = -24'sd1436223;
            8'd200: data = -24'sd2460480;
            8'd201: data = -24'sd3435174;
            8'd202: data = -24'sd4340671;
            8'd203: data = -24'sd5158729;
            8'd204: data = -24'sd5872871;
            8'd205: data = -24'sd6468710;
            8'd206: data = -24'sd6934245;
            8'd207: data = -24'sd7260098;
            8'd208: data = -24'sd7439704;
            8'd209: data = -24'sd7469446;
            8'd210: data = -24'sd7348724;
            8'd211: data = -24'sd7079971;
            8'd212: data = -24'sd6668600;
            8'd213: data = -24'sd6122898;
            8'd214: data = -24'sd5453857;
            8'd215: data = -24'sd4674954;
            8'd216: data = -24'sd3801880;
            8'd217: data = -24'sd2852221;
            8'd218: data = -24'sd1845107;
            8'd219: data = -24'sd800826;
            8'd220: data = 24'sd259587;
            8'd221: data = 24'sd1314770;
            8'd222: data = 24'sd2343470;
            8'd223: data = 24'sd3324962;
            8'd224: data = 24'sd4239477;
            8'd225: data = 24'sd5068593;
            8'd226: data = 24'sd5795608;
            8'd227: data = 24'sd6405877;
            8'd228: data = 24'sd6887107;
            8'd229: data = 24'sd7229604;
            8'd230: data = 24'sd7426469;
            8'd231: data = 24'sd7473736;
            8'd232: data = 24'sd7370453;
            8'd233: data = 24'sd7118702;
            8'd234: data = 24'sd6723552;
            8'd235: data = 24'sd6192964;
            8'd236: data = 24'sd5537625;
            8'd237: data = 24'sd4770738;
            8'd238: data = 24'sd3907750;
            8'd239: data = 24'sd2966044;
            8'd240: data = 24'sd1964591;
            8'd241: data = 24'sd923563;
            8'd242: data = -24'sd136068;
            8'd243: data = -24'sd1192959;
            8'd244: data = -24'sd2225819;
            8'd245: data = -24'sd3213842;
            8'd246: data = -24'sd4137126;
            8'd247: data = -24'sd4977073;
            8'd248: data = -24'sd5716762;
            8'd249: data = -24'sd6341293;
            8'd250: data = -24'sd6838087;
            8'd251: data = -24'sd7197135;
            8'd252: data = -24'sd7411205;
            8'd253: data = -24'sd7475985;
            8'd254: data = -24'sd7390169;
            8'd255: data = -24'sd7155488;
            default: data = 24'sd0;
        endcase
    end
endmodule
```

### `pcm_rom_r.v` — R PCM ROM (сгенерирован из pcm_r.txt)

```verilog
// generated from pcm_r.txt: 256 x 24-bit signed PCM (right channel)
module pcm_rom_r (input wire [7:0] addr, output reg signed [23:0] data);
    always @(*) begin
        case (addr)
            8'd0: data = 24'sd5935935;
            8'd1: data = 24'sd6372869;
            8'd2: data = 24'sd6613318;
            8'd3: data = 24'sd6649869;
            8'd4: data = 24'sd6481396;
            8'd5: data = 24'sd6113091;
            8'd6: data = 24'sd5556311;
            8'd7: data = 24'sd4828222;
            8'd8: data = 24'sd3951271;
            8'd9: data = 24'sd2952498;
            8'd10: data = 24'sd1862694;
            8'd11: data = 24'sd715461;
            8'd12: data = -24'sd453830;
            8'd13: data = -24'sd1609130;
            8'd14: data = -24'sd2714817;
            8'd15: data = -24'sd3736803;
            8'd16: data = -24'sd4643578;
            8'd17: data = -24'sd5407185;
            8'd18: data = -24'sd6004080;
            8'd19: data = -24'sd6415861;
            8'd20: data = -24'sd6629832;
            8'd21: data = -24'sd6639395;
            8'd22: data = -24'sd6444256;
            8'd23: data = -24'sd6050431;
            8'd24: data = -24'sd5470063;
            8'd25: data = -24'sd4721045;
            8'd26: data = -24'sd3826471;
            8'd27: data = -24'sd2813920;
            8'd28: data = -24'sd1714613;
            8'd29: data = -24'sd562441;
            8'd30: data = 24'sd607071;
            8'd31: data = 24'sd1757867;
            8'd32: data = 24'sd2854465;
            8'd33: data = 24'sd3863055;
            8'd34: data = 24'sd4752543;
            8'd35: data = 24'sd5495502;
            8'd36: data = 24'sd6069027;
            8'd37: data = 24'sd6455435;
            8'd38: data = 24'sd6642813;
            8'd39: data = 24'sd6625383;
            8'd40: data = 24'sd6403683;
            8'd41: data = 24'sd5984549;
            8'd42: data = 24'sd5380902;
            8'd43: data = 24'sd4611354;
            8'd44: data = 24'sd3699631;
            8'd45: data = 24'sd2673844;
            8'd46: data = 24'sd1565618;
            8'd47: data = 24'sd409121;
            8'd48: data = -24'sd759989;
            8'd49: data = -24'sd1905668;
            8'd50: data = -24'sd2992592;
            8'd51: data = -24'sd3987250;
            8'd52: data = -24'sd4858975;
            8'd53: data = -24'sd5580892;
            8'd54: data = -24'sd6130741;
            8'd55: data = -24'sd6491571;
            8'd56: data = -24'sd6652256;
            8'd57: data = -24'sd6607842;
            8'd58: data = -24'sd6359700;
            8'd59: data = -24'sd5915478;
            8'd60: data = -24'sd5288874;
            8'd61: data = -24'sd4499206;
            8'd62: data = -24'sd3570821;
            8'd63: data = -24'sd2532343;
            8'd64: data = -24'sd1415788;
            8'd65: data = -24'sd255583;
            8'd66: data = 24'sd912502;
            8'd67: data = 24'sd2052453;
            8'd68: data = 24'sd3129124;
            8'd69: data = 24'sd4109320;
            8'd70: data = 24'sd4962820;
            8'd71: data = 24'sd5663308;
            8'd72: data = 24'sd6189189;
            8'd73: data = 24'sd6524248;
            8'd74: data = 24'sd6658155;
            8'd75: data = 24'sd6586781;
            8'd76: data = 24'sd6312328;
            8'd77: data = 24'sd5843256;
            8'd78: data = 24'sd5194028;
            8'd79: data = 24'sd4384661;
            8'd80: data = 24'sd3440109;
            8'd81: data = 24'sd2389493;
            8'd82: data = 24'sd1265205;
            8'd83: data = 24'sd101909;
            8'd84: data = -24'sd1064528;
            8'd85: data = -24'sd2198145;
            8'd86: data = -24'sd3263990;
            8'd87: data = -24'sd4229201;
            8'd88: data = -24'sd5064020;
            8'd89: data = -24'sd5742708;
            8'd90: data = -24'sd6244340;
            8'd91: data = -24'sd6553449;
            8'd92: data = -24'sd6660507;
            8'd93: data = -24'sd6562211;
            8'd94: data = -24'sd6261593;
            8'd95: data = -24'sd5767921;
            8'd96: data = -24'sd5096416;
            8'd97: data = -24'sd4267781;
            8'd98: data = -24'sd3307564;
            8'd99: data = -24'sd2245370;
            8'd100: data = -24'sd1113948;
            8'd101: data = 24'sd51819;
            8'd102: data = 24'sd1215988;
            8'd103: data = 24'sd2342666;
            8'd104: data = 24'sd3397117;
            8'd105: data = 24'sd4346829;
            8'd106: data = 24'sd5162523;
            8'd107: data = 24'sd5819048;
            8'd108: data = 24'sd6296164;
            8'd109: data = 24'sd6579160;
            8'd110: data = 24'sd6659311;
            8'd111: data = 24'sd6534146;
            8'd112: data = 24'sd6207523;
            8'd113: data = 24'sd5689514;
            8'd114: data = 24'sd4996089;
            8'd115: data = 24'sd4148627;
            8'd116: data = 24'sd3173257;
            8'd117: data = 24'sd2100050;
            8'd118: data = 24'sd962097;
            8'd119: data = -24'sd205520;
            8'd120: data = -24'sd1366800;
            8'd121: data = -24'sd2485940;
            8'd122: data = -24'sd3528434;
            8'd123: data = -24'sd4462142;
            8'd124: data = -24'sd5258276;
            8'd125: data = -24'sd5892289;
            8'd126: data = -24'sd6344634;
            8'd127: data = -24'sd6601366;
            8'd128: data = -24'sd6654567;
            8'd129: data = -24'sd6502599;
            8'd130: data = -24'sd6150146;
            8'd131: data = -24'sd5608076;
            8'd132: data = -24'sd4893100;
            8'd133: data = -24'sd4027263;
            8'd134: data = -24'sd3037259;
            8'd135: data = -24'sd1953613;
            8'd136: data = -24'sd809733;
            8'd137: data = 24'sd359111;
            8'd138: data = 24'sd1516884;
            8'd139: data = 24'sd2627889;
            8'd140: data = 24'sd3657872;
            8'd141: data = 24'sd4575078;
            8'd142: data = 24'sd5351227;
            8'd143: data = 24'sd5962391;
            8'd144: data = 24'sd6389725;
            8'd145: data = 24'sd6620055;
            8'd146: data = 24'sd6646279;
            8'd147: data = 24'sd6467588;
            8'd148: data = 24'sd6089493;
            8'd149: data = 24'sd5523650;
            8'd150: data = 24'sd4787504;
            8'd151: data = 24'sd3903753;
            8'd152: data = 24'sd2899644;
            8'd153: data = 24'sd1806134;
            8'd154: data = 24'sd656939;
            8'd155: data = -24'sd512511;
            8'd156: data = -24'sd1666159;
            8'd157: data = -24'sd2768438;
            8'd158: data = -24'sd3785361;
            8'd159: data = -24'sd4685576;
            8'd160: data = -24'sd5441328;
            8'd161: data = -24'sd6029316;
            8'd162: data = -24'sd6431412;
            8'd163: data = -24'sd6635217;
            8'd164: data = -24'sd6634450;
            8'd165: data = -24'sd6429133;
            8'd166: data = -24'sd6025596;
            8'd167: data = -24'sd5436281;
            8'd168: data = -24'sd4679359;
            8'd169: data = -24'sd3778164;
            8'd170: data = -24'sd2760484;
            8'd171: data = -24'sd1657693;
            8'd172: data = -24'sd503794;
            8'd173: data = 24'sd665638;
            8'd174: data = 24'sd1814547;
            8'd175: data = 24'sd2907512;
            8'd176: data = 24'sd3910833;
            8'd177: data = 24'sd4793578;
            8'd178: data = 24'sd5528530;
            8'd179: data = 24'sd6093030;
            8'd180: data = 24'sd6469672;
            8'd181: data = 24'sd6646845;
            8'd182: data = 24'sd6619086;
            8'd183: data = 24'sd6387252;
            8'd184: data = 24'sd5958489;
            8'd185: data = 24'sd5346017;
            8'd186: data = 24'sd4568720;
            8'd187: data = 24'sd3650563;
            8'd188: data = 24'sd2619853;
            8'd189: data = 24'sd1508370;
            8'd190: data = 24'sd350381;
            8'd191: data = -24'sd818410;
            8'd192: data = -24'sd1961969;
            8'd193: data = -24'sd3045037;
            8'd194: data = -24'sd4034222;
            8'd195: data = -24'sd4899027;
            8'd196: data = -24'sd5612787;
            8'd197: data = -24'sd6153497;
            8'd198: data = -24'sd6504486;
            8'd199: data = -24'sd6654932;
            8'd200: data = -24'sd6600197;
            8'd201: data = -24'sd6341968;
            8'd202: data = -24'sd5888208;
            8'd203: data = -24'sd5252905;
            8'd204: data = -24'sd4455648;
            8'd205: data = -24'sd3521016;
            8'd206: data = -24'sd2477827;
            8'd207: data = -24'sd1358242;
            8'd208: data = -24'sd196781;
            8'd209: data = 24'sd970747;
            8'd210: data = 24'sd2108345;
            8'd211: data = 24'sd3180940;
            8'd212: data = 24'sd4155463;
            8'd213: data = 24'sd5001866;
            8'd214: data = 24'sd5694054;
            8'd215: data = 24'sd6210687;
            8'd216: data = 24'sd6535835;
            8'd217: data = 24'sd6659474;
            8'd218: data = 24'sd6577792;
            8'd219: data = 24'sd6293307;
            8'd220: data = 24'sd5814790;
            8'd221: data = 24'sd5156994;
            8'd222: data = 24'sd4340202;
            8'd223: data = 24'sd3389594;
            8'd224: data = 24'sd2334481;
            8'd225: data = 24'sd1207392;
            8'd226: data = 24'sd43077;
            8'd227: data = -24'sd1122566;
            8'd228: data = -24'sd2253598;
            8'd229: data = -24'sd3315149;
            8'd230: data = -24'sd4274489;
            8'd231: data = -24'sd5102040;
            8'd232: data = -24'sd5772288;
            8'd233: data = -24'sd6264568;
            8'd234: data = -24'sd6563702;
            8'd235: data = -24'sd6660468;
            8'd236: data = -24'sd6551882;
            8'd237: data = -24'sd6241292;
            8'd238: data = -24'sd5738274;
            8'd239: data = -24'sd5058337;
            8'd240: data = -24'sd4222444;
            8'd241: data = -24'sd3256366;
            8'd242: data = -24'sd2189891;
            8'd243: data = -24'sd1055897;
            8'd244: data = 24'sd110651;
            8'd245: data = 24'sd1273787;
            8'd246: data = 24'sd2397651;
            8'd247: data = 24'sd3447592;
            8'd248: data = 24'sd4391238;
            8'd249: data = 24'sd5199497;
            8'd250: data = 24'sd5847447;
            8'd251: data = 24'sd6315112;
            8'd252: data = 24'sd6588073;
            8'd253: data = 24'sd6657914;
            8'd254: data = 24'sd6522483;
            8'd255: data = 24'sd6185953;
            default: data = 24'sd0;
        endcase
    end
endmodule
```

### `dt.gprj` — проект

```xml
<?xml version="1" encoding="UTF-8"?>
<!DOCTYPE gowin-fpga-project>
<Project>
    <Template>FPGA</Template>
    <Version>5</Version>
    <Device name="GW5A-25B" pn="GW5A-LV25MG121NC1/I0">gw5a25b-003</Device>
    <FileList>
        <File path="dt_dbg.v" type="file.verilog" enable="1"/>
        <File path="dt_chain.v" type="file.verilog" enable="1"/>
        <File path="interp_cascade.v" type="file.verilog" enable="1"/>
        <File path="hb_stage.v" type="file.verilog" enable="1"/>
        <File path="interp_coeffs.v" type="file.verilog" enable="1"/>
        <File path="sdm_core.v" type="file.verilog" enable="1"/>
        <File path="pcm_rom.v" type="file.verilog" enable="1"/>
        <File path="pcm_rom_r.v" type="file.verilog" enable="1"/>
        <File path="dbg.cst" type="file.cst" enable="1"/>
        <File path="dbg.sdc" type="file.sdc" enable="1"/>
    </FileList>
</Project>
```

### `dbg.cst` — пины

```text
IO_LOC "clk" E2;          // 50 MHz module oscillator
IO_PORT "clk" IO_TYPE=LVCMOS33 PULL_MODE=DOWN BANK_VCCIO=3.3;

IO_LOC "j3_out[0]" K2;    // J3.1: BCK
IO_PORT "j3_out[0]" IO_TYPE=LVCMOS33 PULL_MODE=NONE DRIVE=8 BANK_VCCIO=3.3;
IO_LOC "j3_out[1]" K1;    // J3.2: UART dump TX
IO_PORT "j3_out[1]" IO_TYPE=LVCMOS33 PULL_MODE=NONE DRIVE=8 BANK_VCCIO=3.3;
IO_LOC "j3_out[2]" L1;    // J3.3: LRCK
IO_PORT "j3_out[2]" IO_TYPE=LVCMOS33 PULL_MODE=NONE DRIVE=8 BANK_VCCIO=3.3;
IO_LOC "j3_out[3]" L2;    // J3.4: sine MSB
IO_PORT "j3_out[3]" IO_TYPE=LVCMOS33 PULL_MODE=NONE DRIVE=8 BANK_VCCIO=3.3;
IO_LOC "j3_out[4]" K4;    // J3.5: PLL lock
IO_PORT "j3_out[4]" IO_TYPE=LVCMOS33 PULL_MODE=NONE DRIVE=8 BANK_VCCIO=3.3;
IO_LOC "j3_out[5]" J4;    // J3.6: LRCK dup
IO_PORT "j3_out[5]" IO_TYPE=LVCMOS33 PULL_MODE=NONE DRIVE=8 BANK_VCCIO=3.3;
IO_LOC "j3_out[6]" G1;    // J3.7: lock dup
IO_PORT "j3_out[6]" IO_TYPE=LVCMOS33 PULL_MODE=NONE DRIVE=8 BANK_VCCIO=3.3;
IO_LOC "j3_out[7]" G2;    // J3.8: const HIGH
IO_PORT "j3_out[7]" IO_TYPE=LVCMOS33 PULL_MODE=NONE DRIVE=8 BANK_VCCIO=3.3;
```

### `dbg.sdc` — тайминг (clk25, 40 нс)

```text
create_clock -name sys_clk -period 20 -waveform {0 10} [get_ports {clk}]
create_clock -name clk25 -period 40 [get_nets {clk25}]
```

### `project_process_config.json` — настройки проекта (важно: CPU/SSPI=true, иначе E2 не размещается)

```json
{
 "Allow_Duplicate_Modules" : false,
 "Annotated_Properties_for_Analyst" : true,
 "BACKGROUND_PROGRAMMING" : "off",
 "CMSER" : false,
 "CMSER_CHECKSUM" : false,
 "CMSER_MODE" : "auto",
 "COMPRESS" : false,
 "CPU" : true,
 "CRC_CHECK" : true,
 "Clock_Conversion" : true,
 "Clock_Route_Order" : 0,
 "Correct_Hold_Violation" : true,
 "DONE" : false,
 "DOWNLOAD_SPEED" : "default",
 "Default_Enum_Encoding" : "default",
 "Disable_Insert_Pad" : false,
 "ENABLE_MERGE_MODE" : false,
 "ENCRYPTION_KEY" : false,
 "ENCRYPTION_KEY_TEXT" : "00000000000000000000000000000000",
 "ERROR_DECTION_AND_CORRECTION" : false,
 "ERROR_DECTION_ONLY" : false,
 "ERROR_INJECTION" : false,
 "EXTERNAL_MASTER_CONFIG_CLOCK" : false,
 "FORMAT" : "binary",
 "FREQUENCY_DIVIDER" : "1",
 "FSM Compiler" : true,
 "Fanout_Guide" : 10000,
 "Frequency" : "Auto",
 "Generate_Constraint_File_of_Ports" : false,
 "Generate_IBIS_File" : false,
 "Generate_Plain_Text_Timing_Report" : false,
 "Generate_Post_PNR_Simulation_Model_File" : false,
 "Generate_Post_Place_File" : false,
 "Generate_SDF_File" : false,
 "Generate_VHDL_Post_PNR_Simulation_Model_File" : false,
 "GwSyn_Loop_Limit" : 2000,
 "HOTBOOT" : false,
 "I2C" : false,
 "I2C_SLAVE_ADDR" : "00",
 "Implicit_Initial_Value_Support" : false,
 "IncludePath" : [

 ],
 "Incremental_Compile" : "",
 "Initialize_Primitives" : false,
 "JTAG" : false,
 "MODE_IO" : false,
 "MSPI" : false,
 "MSPI_JUMP" : false,
 "MULTIBOOT_ADDRESS_WIDTH" : "24",
 "MULTIBOOT_MODE" : "Normal",
 "MULTIBOOT_SPI_FLASH_ADDRESS" : "000000",
 "MULTIJUMP_ADDRESS_WIDTH" : "24",
 "MULTIJUMP_MODE" : "Normal",
 "MULTIJUMP_SPI_FLASH_ADDRESS" : "000000",
 "Multi_Boot" : false,
 "Multiple_File_Compilation_Unit" : true,
 "Number_of_Critical_Paths" : "",
 "Number_of_Start/End_Points" : "",
 "OSC_DIVIDER" : "8",
 "OUTPUT_BASE_NAME" : "sdm_dbg",
 "POWER_ON_RESET_MONITOR" : true,
 "PRINT_BSRAM_VALUE" : true,
 "PROGRAM_DONE_BYPASS" : false,
 "Pipelining" : false,
 "PlaceInRegToIob" : true,
 "PlaceIoRegToIob" : true,
 "PlaceOutRegToIob" : true,
 "Place_Option" : "0",
 "Process_Configuration_Verion" : "1.0",
 "Promote_Physical_Constraint_Warning_to_Error" : true,
 "Push_Tristates" : true,
 "READY" : false,
 "RECONFIG_N" : false,
 "Ram_RW_Check" : true,
 "Replicate_Resources" : false,
 "Report_Auto-Placed_Io_Information" : false,
 "Resolve_Mixed_Drivers" : false,
 "Resource_Sharing" : false,
 "Retiming" : false,
 "Route_Maxfan" : 23,
 "Route_Option" : "0",
 "Run_Timing_Driven" : true,
 "SECURE_MODE" : false,
 "SECURITY_BIT" : true,
 "SSPI" : true,
 "STOP_CMSER" : false,
 "Show_All_Warnings" : false,
 "Synthesis On/Off Implemented as Translate On/Off" : false,
 "Synthesize_tool" : "GowinSyn",
 "TclPre" : "",
 "TopModule" : "",
 "USERCODE" : "default",
 "Unused_Pin" : "As_input_tri_stated_with_pull_up",
 "Update_Compile_Point_Timing_Data" : false,
 "Use_Clock_Period_for_Unconstrainted IO" : false,
 "VCCAUX" : "3.3",
 "VCCX" : "3.3",
 "VHDL_Standard" : "VHDL_Std_1993",
 "Verilog_Standard" : "Vlg_Std_2001",
 "WAKE_UP" : "0",
 "Write_Vendor_Constraint_File" : true,
 "show_all_warnings" : false,
 "turn_off_bg" : false
}
```

---

## 8. Ожидаемые значения для сверки (стерео)

- Модель: `rtl/dt_model_st.py` → `pcm_l.txt`, `pcm_r.txt`, `k_l_exp.txt`, `k_r_exp.txt` (по 32 768 кодов).
- Ожидаемый дамп при `CAP_OFF=8192, N_CAP=256`: 512 hex L + 512 hex R.
  Первые 8 символов: L `24232324`, R `17161616`.
- При `N_CAP=4` строка целиком: `2423232417161616`.

## 9. Что просим у верификатора

1. Определить, доходит ли `clk25` до регистров в прошитой стерео-сборке (анализ `.tr`/`.vg` + минимальный
   тест с выводом `clk25`/делителя на пин).
2. Проверить корректность снятия `rst` и наличие «замороженных» регистров.
3. Дать конкретный фикс (RTL/констрейнты/настройки проекта) либо точный план бисекции, если причина
   в PnR/тактовой сети.
