# HANDOFF: отладочный I2S-тракт 1 кГц -> PCM5102A (Tang Primer 25K, GW5A-25B)

**Дата:** 16.11.2026  
**Кому:** агенту-верификатору  
**Проект:** `rtl/i2s.gprj`, топ `rtl/i2s_dbg.v`

---

## 1. Что собрано

Цепочка для «послушать» модулятор через обычный PCM-ЦАП:

```
NCO 1 кГц (sine_rom_lut, шаг адреса 84) -> dt_chain (gain 0.668 -> interp x128
  26-бит, общий/2 MAC -> 2x sdm_core 7-бит) -> cic128 (N=4, R=128) ->
  i2s_tx (Philips, 24 бита в 32-битном слоте) -> PCM5102A
```

Частоты (всё от 25 МГц, целочисленно):

| Величина | Значение | Откуда |
|---|---|---|
| fs (LRCK) | **12 200 Гц** | 25 МГц / 2048 |
| BCK | **781 250 Гц** | 25 МГц / 32 = 64·fs |
| Модулятор | 1.5625 МГц | 128·fs (MS=8 у `dt_chain`) |
| Тон | ~1 001 Гц | шаг ROM 84/1024 · fs |

Пины:

| Сигнал | Пин J3 | Балл | LA канал |
|---|---|---|---|
| BCK | J3.1 | K2 | D3 |
| DIN | J3.2 | K1 | D6 |
| LRCK | J3.3 | L1 | D7 |
| pcm_stb (диагностика) | J3.6 | J4 | D0 |
| pending | J3.7 | G1 | D1 |
| k[6] | J3.4 | L2 | D4 |
| LOCK | J3.5 | K4 | D5 |
| const 1 | J3.8 | G2 | D2 |
| **dac_bck** | **J3.13** | **C2** | — (на ЦАП) |
| **dac_lrck** | **J3.14** | **B2** (ножка I2C; `I2C=true` в настройках проекта) | — |
| **dac_din** | **J3.15** | **F1** | — |

## 2. Что проверено (факты)

- **ЛА (sigrok, 25 MSps):** BCK 781 240 Гц, LRCK 12 200 Гц, `pcm_stb` = 12 200 Гц — **точно совпадает
  с LRCK** (повторов/пропусков нет). Ранее было 11 830 Гц (3 % повторов) — это давало «квадрат» с
  боковыми полосами; лечится `MS=8` у `dt_chain` (интерполятор получает двукратный запас).
- **Декод I2S штатным декодером sigrok** (`i2s:sck=D3:ws=D7:sd=D6`): слова вида `09D3CB80`,
  `7FE45700`, … — **7 младших бит всегда 0** (наш формат: dummy + 24 бита + 7 нулей), L=R,
  амплитуда ±1.3 млн (≈16 % FS), клипа нет. Тон ~1 кГц.
- **Самодельный Python-декодер ранее давал ложный «клип»** — ошибка выравнивания; использовать
  sigrok, не самописный разбор.
- **Синтез:** проект собирается, PnR размещает C2/B2/F1 без ошибок (после `I2C=true`).
- **ЦАП:** SCK=GND (внутренний PLL), FMT=GND (I2S), XSMT=3.3 В; на OUTL ~2.1 Вpp, тон 1 кГц.
  BCK/LRCK измерены непосредственно на ножках платы ЦАП — доходят.

## 2a. Совместимость потока с PCM5102A (проверено по даташиту)

| Требование PCM5102A | Наш поток | Статус |
|---|---|---|
| fs (LRCK) 8…384 кГц | 12.2 кГц | ОК (3 кГц были ниже минимума — отсюда прежняя тишина) |
| BCK = 64·fs (стандартный слот) | 781.25 кГц = 64·12.2 кГц | ОК |
| Формат I2S (Philips), MSB через 1 BCK | кадр `dummy+24+7` | ОК (FMT=GND) |
| 24 бита в 32-битном слоте | 7 младших бит нули (подтверждено sigrok) | ОК |
| SCK=GND -> внутренний PLL от BCK | 781 кГц | ОК, но PLL у границы при низком fs |
| XSMT=3.3 В (не mute) | 3.3 В | ОК |

Вывод: поток корректен и ЦАП обязан его играть. Если на OUTL всё ещё не синус при
подтверждённом sigrok-декодере потоке, причины вне цифры:

1. **Внутренний PLL (SCK=GND) при низком fs.** Самый вероятный фиктор — дать внешний MCLK.
   План: вывести на свободную ножку MCLK = 12.5 МГц (25/2) или 6.25 МГц (25/4, = 512/256·fs)
   и поставить джампер SCK на него. Кандидаты: J3.16 = F2, J3.17 = A1 (одна строка в `i2s.cst`
   + один assign в топе).
2. **Целостность линий до ЦАП** (781 кГц по проводам, общий GND): смотреть BCK/DIN/LRCK
   осциллографом прямо на ножках платы ЦАП — звон/просадки/ступеньки.
3. **Стрепы модуля**: на клонах FMT бывает инвертирован; DEMP/FLT влияют на АЧХ, но не дают
   «квадрат».

Замеры последней сборки (MS=8, синхронный поток): `pcm_stb` = LRCK = 12 200 Гц;
sigrok I2S: 1220 слов L и 1220 R за 100 мс, L == R, 7 младших бит нулевые,
диапазон после `>>7`: −2 638 286 … +2 638 286 (31.5 % FS, без клипа).

## 3. Открытые вопросы / что смотреть

1. Форма сигнала на OUTL при **строго синхронном** потоке (`pcm_stb`=LRCK): ожидается чистый синус
   ~1 кГц, 0.4–0.6 Вpp вокруг ~2.1 В. Если остаётся «квадрат» — проверить:
   - целостность BCK/DIN/LRCK на стороне платы ЦАП (звон, просадки, общий GND);
   - поведение внутреннего PLL PCM5102A при fs 12.2 кГц (попробовать MCLK 12.5 МГц вместо SCK=GND);
   - FMT-стреп (на клонах бывает инвертирован).
2. **Повышение fs.** При 2 MAC интерполятор тратит ~480 тактов/отсчёт; влезает 24.4 кГц
   (период 1024) и, вероятно, 48.83 кГц при большем числе MAC. 44.1 кГц — только с генератором
   22.5792 МГц (или дробным PLL).
3. **`cic128`**: проверен в изоляции (k=+10 -> 655360, k=0 -> 0, k=-10 -> -655360), в полном топе
   выход чистый (±2.7 млн в симуляции). Гейн/OS: `OS=16`, `SH=GROW-OS`.
4. **Регрессия**: `rtl/regression.py` — 9 тестов (sdm_core golden/stress, interp, моно/стерео тракт,
   топ `dt_dbg` с заголовком rev D, хеши модели, захват `.sr`, MBD-сериализатор). После правок
   2-MAC — прогнать заново.

## 4. Источники

### `i2s_dbg.v` — топ 1 кГц -> тракт -> CIC -> I2S, выводы на J3 и ЦАП

```verilog
// ============================================================================
//  i2s_dbg — debug "listen" build: 1 kHz NCO -> dt_chain -> cic128 -> i2s_tx
//  fs = 25 MHz/1024 = 24.414 kHz, BCK = 25 MHz/16 = 1.5625 MHz (64*fs),
//  modulator = 25 MHz/8 = 3.125 MHz (128*fs, matches dt_chain MS=8).
//  J3.1/2/3 = BCK/DIN/LRCK for the logic analyser; J3.13/14/15 (C2/B2/F1)
//  carry the same three signals for the PCM5102A.
// ============================================================================
`default_nettype none

module i2s_dbg (
    input  wire       clk,
    output wire [7:0] j3_out,
    output wire       dac_bck,
    output wire       dac_lrck,
    output wire       dac_din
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
    defparam pll_i.CLKFB_SEL = "INTERNAL";
    defparam pll_i.MDIV_SEL = 20;       // VCO 1000 MHz
    defparam pll_i.ODIV0_SEL = 40;      // 25 MHz
    defparam pll_i.CLKOUT0_EN = "TRUE";

    reg [1:0] lock_s;
    wire rst = ~lock_s[1];
    always @(posedge clk25) lock_s <= {lock_s[0], pll_lock};

    // ---- 1 kHz test tone: ROM address step 42 (1024 points) ----
    reg [9:0]  addr;
    wire [17:0] sin_rom;
    sine_rom_lut rom_i (.addr(addr), .data(sin_rom));
    wire signed [23:0] pcm_src = {sin_rom, 6'b000000};

    reg  [10:0] tick;                   // fs = clk25/2048 = 12.207 kHz
    wire       fs_tick = (tick == 11'd0);
    reg        pending;

    wire               pcm_ready;
    wire signed [7:0]  k_out;
    wire               k_valid, k_ch;

    dt_chain #(.MS(8)) chain (
        .clk(clk25), .rst(rst),
        .pcm_valid(pending && pcm_ready), .pcm_ch(1'b0), .pcm(pcm_src),
        .pcm_ready(pcm_ready), .k_out(k_out), .k_valid(k_valid), .k_ch(k_ch),
        .dbg_iv(), .dbg_ich(), .dbg_xint(), .dbg_v0(), .dbg_v1()
    );

    always @(posedge clk25) begin
        if (rst) begin
            tick <= 11'd0; addr <= 10'd0; pending <= 1'b0;
        end else begin
            tick <= tick + 10'd1;
            if (fs_tick) pending <= 1'b1;
            if (pending && pcm_ready) begin
                pending <= 1'b0;
                addr    <= addr + 10'd84;
            end
        end
    end

    // ---- CIC decimator 128 (N=4) ----
    wire signed [23:0] pcm;
    wire               pcm_stb;
    cic128 #(.N(4), .R(128), .OS(16)) cic (
        .clk(clk25), .rst(rst), .k(k_out), .k_stb(k_valid),
        .pcm(pcm), .pcm_stb(pcm_stb)
    );

    // ---- I2S transmitter ----
    reg signed [23:0] pcm_l, pcm_r;
    reg               pcm_load;
    always @(posedge clk25) begin
        if (rst) begin
            pcm_l <= 24'sd0; pcm_r <= 24'sd0; pcm_load <= 1'b0;
        end else begin
            pcm_load <= pcm_stb;
            if (pcm_stb) begin
                pcm_l <= pcm;
                pcm_r <= pcm;
            end
        end
    end

    wire bck, lrck, sdout;
    i2s_tx #(.DIV(32)) tx (
        .clk(clk25), .rst(rst), .pcm_l(pcm_l), .pcm_r(pcm_r), .pcm_stb(pcm_load),
        .bck(bck), .lrck(lrck), .sdout(sdout)
    );

    assign j3_out[0] = bck;
    assign j3_out[1] = sdout;
    assign j3_out[2] = lrck;
    assign j3_out[3] = k_out[6];
    assign j3_out[4] = pll_lock;
    assign j3_out[5] = pcm_stb;
    assign j3_out[6] = pending;
    assign j3_out[7] = 1'b1;

    assign dac_bck  = bck;
    assign dac_lrck = lrck;
    assign dac_din  = sdout;

endmodule

`default_nettype wire
```

### `i2s_tx.v` — I2S-мастер (Philips, 24-в-32), данные по падающему фронту BCK

```verilog
// ============================================================================
//  i2s_tx — I2S master transmitter (Philips, 24-bit in 32-bit slots)
//  BCK period = DIV clk cycles, LRCK = BCK/64.
//  Frame {dummy, L[23:0], 7'b0, dummy, R[23:0], 7'b0}: the data is updated on
//  every BCK FALLING edge, so the receiver (PCM5102A) latches it on the RISING
//  edge. LRCK is low for the left slot, high for the right one.
// ============================================================================
`default_nettype none

module i2s_tx #(
    parameter integer DIV = 32
) (
    input  wire               clk,
    input  wire               rst,
    input  wire signed [23:0] pcm_l,
    input  wire signed [23:0] pcm_r,
    input  wire               pcm_stb,
    output reg                bck,
    output reg                lrck,
    output reg                sdout
);
    reg [6:0]  ph;
    reg [5:0]  bitc;
    reg [63:0] sr;
    reg [63:0] next;

    always @(posedge clk) begin
        if (rst) begin
            ph <= 7'd0; bitc <= 6'd0; bck <= 1'b0; lrck <= 1'b0;
            sdout <= 1'b0; sr <= 64'd0; next <= 64'd0;
        end else begin
            if (pcm_stb)
                next <= {1'b0, pcm_l, 7'b0, 1'b0, pcm_r, 7'b0};

            if (ph == (DIV / 2 - 1)) begin
                ph  <= 7'd0;
                bck <= ~bck;
                if (bck) begin                       // BCK falls on this edge
                    sdout <= sr[63];
                    if (bitc == 6'd63) begin
                        bitc <= 6'd0;
                        sr   <= next;                // next frame
                        lrck <= 1'b0;
                    end else begin
                        bitc <= bitc + 6'd1;
                        sr   <= {sr[62:0], 1'b0};
                        lrck <= (bitc + 6'd1) >= 6'd32;
                    end
                end
            end else begin
                ph <= ph + 7'd1;
            end
        end
    end

endmodule

`default_nettype wire
```

### `cic128.v` — CIC-дециматор 7-бит -> 24-бит PCM

```verilog
// ============================================================================
//  cic128 — CIC decimator: 7-bit modulator stream -> 24-bit PCM at fs
//  N integrators at the modulator rate, decimate by R, N combs at fs.
//  The CIC gain R^N is removed and the result is scaled so that a full-scale
//  modulator code (63) maps to ~+16 bits (about -2 dBFS), then clamped to 24 bit.
//  Debug listen build: N=4, R=128, fs = 24.4 kHz, modulator 3.125 MHz.
// ============================================================================
`default_nettype none

module cic128 #(
    parameter integer N  = 4,
    parameter integer R  = 128,
    parameter integer OS = 16           // extra output scaling bits (LSBs kept)
) (
    input  wire              clk,
    input  wire              rst,
    input  wire signed [6:0] k,
    input  wire              k_stb,
    output reg signed [23:0] pcm,
    output reg               pcm_stb
);
    localparam integer GROW = (N == 1) ? 7 : (N == 2) ? 14 : (N == 3) ? 21 : (N == 4) ? 28 : 35;
    localparam integer SH   = GROW - OS;             // bits to drop after the combs

    reg signed [47:0] integ [0:N-1];
    reg signed [47:0] nx    [0:N-1];
    reg signed [47:0] prev  [0:N-1];
    reg [7:0] dcnt;
    reg signed [47:0] v, c;
    integer i;

    // combinational next state of the integrator chain
    always @(*) begin
        nx[0] = integ[0] + {{41{k[6]}}, k};
        for (i = 1; i < N; i = i + 1) nx[i] = integ[i] + nx[i-1];
    end

    always @(posedge clk) begin
        if (rst) begin
            dcnt <= 8'd0;
            pcm  <= 24'sd0;
            pcm_stb <= 1'b0;
            for (i = 0; i < N; i = i + 1) begin
                integ[i] <= 48'sd0;
                prev[i]  <= 48'sd0;
            end
        end else begin
            pcm_stb <= 1'b0;
            if (k_stb) begin
                for (i = 0; i < N; i = i + 1) integ[i] <= nx[i];
                if (dcnt == (R - 1)) begin
                    dcnt <= 8'd0;
                    v = nx[N-1];
                    for (i = 0; i < N; i = i + 1) begin
                        c = v - prev[i];
                        prev[i] = v;
                        v = c;
                    end
                    // round and scale, clamp to signed 24 bit
                    v = v + (48'sd1 << (SH - 1));
                    v = v >>> SH;
                    if (v > 48'sd8388607)        pcm <= 24'sd8388607;
                    else if (v < -48'sd8388608)  pcm <= -24'sd8388608;
                    else                         pcm <= v[23:0];
                    pcm_stb <= 1'b1;
                end else begin
                    dcnt <= dcnt + 8'd1;
                end
            end
        end
    end

endmodule

`default_nettype wire
```

### `dt_chain.v` — тракт: gain -> interp -> 2x sdm, throttle MS, отладочные тапы

```verilog
// ============================================================================
//  dt_chain — stereo PCM -> gain 0.668 -> interp x128 (26-bit) -> 2x SDM
//
//  The interpolator and the gain are shared; only the two SDM cores are
//  per-channel. The modulator input is passed through a holding register and
//  issued at most once every MS clocks: this makes the deep sdm_core datapath
//  a genuine multi-cycle path (see dbg.sdc: set_multicycle_path MS/MS-1) and
//  does not change any sample value.
//
//  MS = 8  : 24.4 kHz base rate @25 MHz debug clock
//  MS = 20 : 44.1 kHz base rate @112.896 MHz final fabric clock
//
//  Bit-exact with dt_model_st.py (the model only sees sample values/order).
// ============================================================================
`default_nettype none

module dt_chain #(
    parameter integer MS = 8                       // min clk25 cycles between modulator samples
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               pcm_valid,
    input  wire               pcm_ch,
    input  wire signed [23:0] pcm,
    output wire               pcm_ready,
    output wire signed [7:0]  k_out,
    output wire               k_valid,
    output wire               k_ch,
    // debug taps (rev D, no functional effect; leave unconnected in production)
    output wire               dbg_iv,      // interpolator out_valid
    output wire               dbg_ich,     // interpolator out channel
    output wire signed [28:0] dbg_xint,    // modulator input (conversion output)
    output wire               dbg_v0,      // core0 out_valid
    output wire               dbg_v1       // core1 out_valid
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

    // throttle: accept is allowed only when the holding register is free
    reg [4:0]          gap;
    wire               slot_free = (gap == 5'd0);
    wire               take      = i_valid & slot_free;

    interp_cascade interp (
        .clk(clk), .rst(rst),
        .in_valid(pcm_valid), .in_ch(pcm_ch), .in_data(gsat), .in_ready(i_ready),
        .out_valid(i_valid), .out_ch(i_ch), .out_data(i_data), .out_ready(slot_free)
    );
    assign pcm_ready = i_ready;

    // ---- Q1.25 -> modulator units ----
    wire signed [32:0] p63  = i_data * 8'sd63;
    wire signed [32:0] psh  = (p63 + 33'sd4) >>> 3;
    wire signed [28:0] xint = (psh > 33'sd268435455)  ? 29'sd268435455 :
                              (psh < -33'sd268435456) ? -29'sd268435456 : psh[28:0];

    // ---- one-deep holding register: xq is stable for MS clocks ----
    reg signed [28:0] xq;
    reg               xq_ch, xq_v;
    reg               v_d, ch_d;

    always @(posedge clk) begin
        if (rst) begin
            gap <= 5'd0; xq <= 29'sd0; xq_ch <= 1'b0; xq_v <= 1'b0; v_d <= 1'b0; ch_d <= 1'b0;
        end else begin
            xq_v <= take;
            if (take) begin
                xq    <= xint;
                xq_ch <= i_ch;
                gap   <= MS[4:0] - 5'd1;
            end else if (gap != 5'd0) begin
                gap <= gap - 5'd1;
            end
            v_d  <= xq_v;
            ch_d <= xq_ch;
        end
    end

    // ---- two modulators ----
    wire signed [7:0] k0, k1;
    wire              v0, v1;

    sdm_core core0 (.clk(clk), .rst(rst), .in_valid(xq_v & ~xq_ch), .x_in(xq),
                    .k_out(k0), .out_valid(v0));
    sdm_core core1 (.clk(clk), .rst(rst), .in_valid(xq_v &  xq_ch), .x_in(xq),
                    .k_out(k1), .out_valid(v1));

    assign k_out   = ch_d ? k1 : k0;
    assign k_valid = v_d;
    assign k_ch    = ch_d;

    assign dbg_iv   = take;         // one pulse per accepted interpolator sample (throttle-aware)
    assign dbg_ich  = i_ch;
    assign dbg_xint = xint;
    assign dbg_v0   = v0;
    assign dbg_v1   = v1;

endmodule

`default_nettype wire
```

### `interp_cascade.v` — 7 halfband-ступеней, 2 MAC-группы, канальный тег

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
    assign g6 = m6 & ~m0 & ~m1 & ~m2;
    assign g3 = m3;
    assign g4 = m4 & ~m3;
    assign g5 = m5 & ~m3 & ~m4;

    wire signed [25:0] x1_0, x2_0, x1_1, x2_1, x1_2, x2_2;
    wire signed [25:0] x1_3, x2_3, x1_4, x2_4, x1_5, x2_5, x1_6, x2_6;
    wire signed [44:0] prod, prod_b;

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
        .caddr(ca3), .mac_req(m3), .mac_gnt(g3), .x1(x1_3), .x2(x2_3), .prod(prod_b));
    hb_stage #(.L(12), .AW(3))  s4 (.clk(clk), .rst(rst), .in_valid(v[4]), .in_ch(c[4]), .in_data(d[4]),
        .in_ready(r[4]), .out_valid(v[5]), .out_ch(c[5]), .out_data(d[5]), .out_ready(r[5]),
        .caddr(ca4), .mac_req(m4), .mac_gnt(g4), .x1(x1_4), .x2(x2_4), .prod(prod_b));
    hb_stage #(.L(12), .AW(3))  s5 (.clk(clk), .rst(rst), .in_valid(v[5]), .in_ch(c[5]), .in_data(d[5]),
        .in_ready(r[5]), .out_valid(v[6]), .out_ch(c[6]), .out_data(d[6]), .out_ready(r[6]),
        .caddr(ca5), .mac_req(m5), .mac_gnt(g5), .x1(x1_5), .x2(x2_5), .prod(prod_b));
    hb_stage #(.L(12), .AW(3))  s6 (.clk(clk), .rst(rst), .in_valid(v[6]), .in_ch(c[6]), .in_data(d[6]),
        .in_ready(r[6]), .out_valid(v[7]), .out_ch(c[7]), .out_data(d[7]), .out_ready(r[7]),
        .caddr(ca6), .mac_req(m6), .mac_gnt(g6), .x1(x1_6), .x2(x2_6), .prod(prod));

    // ---- shared MAC operand mux (granted stage only) ----
    wire signed [25:0] x1a = g0 ? x1_0 : g1 ? x1_1 : g2 ? x1_2 : g6 ? x1_6 : 26'sd0;
    wire signed [25:0] x2a = g0 ? x2_0 : g1 ? x2_1 : g2 ? x2_2 : g6 ? x2_6 : 26'sd0;
    wire signed [17:0] csa = g0 ? cd0 : g1 ? cd1 : g2 ? cd2 : g6 ? cd6 : 18'sd0;
    wire signed [25:0] x1b = g3 ? x1_3 : g4 ? x1_4 : g5 ? x1_5 : 26'sd0;
    wire signed [25:0] x2b = g3 ? x2_3 : g4 ? x2_4 : g5 ? x2_5 : 26'sd0;
    wire signed [17:0] csb = g3 ? cd3 : g4 ? cd4 : g5 ? cd5 : 18'sd0;

    assign prod   = csa * (x1a + x2a);
    assign prod_b = csb * (x1b + x2b);

endmodule

`default_nettype wire
```

### `hb_stage.v` — ступень halfband (26 бит, 2 банка истории)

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

### `interp_coeffs.v` — коэффициенты Q1.17 (ROM-кейсы)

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

### `i2s.cst` — пины J3 + дубликаты на ЦАП

```text
IO_LOC "clk" E2;
IO_PORT "clk" IO_TYPE=LVCMOS33 PULL_MODE=DOWN BANK_VCCIO=3.3;

IO_LOC "j3_out[0]" K2;    // J3.1  BCK  (LA D3)
IO_PORT "j3_out[0]" IO_TYPE=LVCMOS33 PULL_MODE=NONE DRIVE=8 BANK_VCCIO=3.3;
IO_LOC "j3_out[1]" K1;    // J3.2  DIN  (LA D6)
IO_PORT "j3_out[1]" IO_TYPE=LVCMOS33 PULL_MODE=NONE DRIVE=8 BANK_VCCIO=3.3;
IO_LOC "j3_out[2]" L1;    // J3.3  LRCK (LA D7)
IO_PORT "j3_out[2]" IO_TYPE=LVCMOS33 PULL_MODE=NONE DRIVE=8 BANK_VCCIO=3.3;
IO_LOC "j3_out[3]" L2;    // J3.4  k[6]
IO_PORT "j3_out[3]" IO_TYPE=LVCMOS33 PULL_MODE=NONE DRIVE=8 BANK_VCCIO=3.3;
IO_LOC "j3_out[4]" K4;    // J3.5  LOCK
IO_PORT "j3_out[4]" IO_TYPE=LVCMOS33 PULL_MODE=NONE DRIVE=8 BANK_VCCIO=3.3;
IO_LOC "j3_out[5]" J4;    // J3.6  pcm_stb
IO_PORT "j3_out[5]" IO_TYPE=LVCMOS33 PULL_MODE=NONE DRIVE=8 BANK_VCCIO=3.3;
IO_LOC "j3_out[6]" G1;    // J3.7  pending
IO_PORT "j3_out[6]" IO_TYPE=LVCMOS33 PULL_MODE=NONE DRIVE=8 BANK_VCCIO=3.3;
IO_LOC "j3_out[7]" G2;    // J3.8  const 1
IO_PORT "j3_out[7]" IO_TYPE=LVCMOS33 PULL_MODE=NONE DRIVE=8 BANK_VCCIO=3.3;

IO_LOC "dac_bck"  C2;     // J3.13 -> PCM5102A BCK
IO_PORT "dac_bck" IO_TYPE=LVCMOS33 PULL_MODE=NONE DRIVE=8 BANK_VCCIO=3.3;
IO_LOC "dac_lrck" B2;     // J3.14 -> PCM5102A LRCK
IO_PORT "dac_lrck" IO_TYPE=LVCMOS33 PULL_MODE=NONE DRIVE=8 BANK_VCCIO=3.3;
IO_LOC "dac_din"  F1;     // J3.15 -> PCM5102A DIN
IO_PORT "dac_din" IO_TYPE=LVCMOS33 PULL_MODE=NONE DRIVE=8 BANK_VCCIO=3.3;
```

### `i2s.sdc` — clocks (sys_clk 50 МГц, clk25 25 МГц)

```text
create_clock -name sys_clk -period 20 -waveform {0 10} [get_ports {clk}]
create_clock -name clk25 -period 40 [get_nets {clk25}]
```

### `i2s.gprj` — проект

```xml
<?xml version="1" encoding="UTF-8"?>
<!DOCTYPE gowin-fpga-project>
<Project>
    <Template>FPGA</Template>
    <Version>5</Version>
    <Device name="GW5A-25B" pn="GW5A-LV25MG121NC1/I0">gw5a25b-003</Device>
    <FileList>
        <File path="i2s_dbg.v" type="file.verilog" enable="1"/>
        <File path="dt_chain.v" type="file.verilog" enable="1"/>
        <File path="hb_stage.v" type="file.verilog" enable="1"/>
        <File path="interp_cascade.v" type="file.verilog" enable="1"/>
        <File path="interp_coeffs.v" type="file.verilog" enable="1"/>
        <File path="sdm_core.v" type="file.verilog" enable="1"/>
        <File path="cic128.v" type="file.verilog" enable="1"/>
        <File path="i2s_tx.v" type="file.verilog" enable="1"/>
        <File path="sine_rom_lut.v" type="file.verilog" enable="1"/>
        <File path="i2s.cst" type="file.cst" enable="1"/>
        <File path="i2s.sdc" type="file.sdc" enable="1"/>
    </FileList>
</Project>
```

---

## 5. Воспроизведение

```powershell
cd D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl
'open_project i2s.gprj
run all
exit' | & 'D:\Gowin\Gowin_V1.9.12.04_x64\IDE\bin\gw_sh.exe' *> build.log
& 'D:\Gowin\Gowin_V1.9.12.04_x64\Programmer\bin\programmer_cli.exe' `
  --device GW5A-25B --cable "USB Debugger A" --location 753 --run 2 --fsFile impl\pnr\sdm_dbg.fs

$s = "$env:TEMP\SLogic\sigrok-cli-73180c8c9d3dc907\bin\sigrok-cli.exe"
& $s -d sipeed-slogic-analyzer --config samplerate=25m --channels D0,D1,D2,D3,D4,D5,D6,D7 `
   --samples 2500000 -o cap.sr
& $s -i cap.sr -P "i2s:sck=D3:ws=D7:sd=D6" -A i2s   # слова I2S, 7 младших бит = 0
```

## 6. Замечания по коду (уроки этой итерации)

- Счётчик фазы BCK в `i2s_tx` был 5-битным: при `DIV=128` (BCK/2 = 64) он не досчитывал и BCK
  останавливался — расширен до 7 бит.
- `dt_chain.MS` задаёт минимальный интервал между отсчётами модулятора. При MS=16 интерполятор
  работает ровно «в ноль» (128·16 = период fs) → любое дрожание даёт пропуски; **MS=8** даёт
  двукратный запас.
- Разделение общего MAC на две группы (ступени 0,1,2,6 и 3,4,5) уменьшило время на отсчёт
  (~816 → ~480 тактов) и сохранило bit-exact стерео-тракт (регрессия PASS).

---

## 7. Обновление: устранено дрожание частоты (16.11.2026, вечер)

Симптом: тон плавал (702-988 Гц), на осциллографе «квадрат». Причина — не данные, а
**неравномерные моменты выборки**: интерполятор выдаёт 128 отсчётов пачкой, модулятор
потреблял их рывками, CIC выдавал PCM в моменты окончания пачки → jitter порядка периода fs.

Исправление в `dt_chain`:
- FIFO 256x27 между выходом интерполятора и входом модулятора (пачки развязываются);
- модулятор тактируется строгой сеткой `MS` тактов (`MS=16`: 1/1.5625 МГц = 128·fs при fs=12.2 кГц).

Проверка на ЛА (25 MSps): `pcm_stb` и LRCK = **12 210/12 200 Гц**, интервалы
**2048/2048/2049** тактов (джиттер ±1 такт = ±40 нс), BCK 781.23 кГц.
sigrok I2S: слова вида `0B807580`, `01DD8700` — 7 младших бит нули, L==R.

Ожидание: стабильный синус ~1 кГц на OUTL. Если частота всё ещё «плывёт» — смотреть
линию до ЦАП/PLL (см. §2a).

---

## 8. ИТОГ: I2S -> PCM5102A РАБОТАЕТ (16.11.2026)

Причина «квадрата» на OUTL — баг в `i2s_tx`: в кадре был **двойной dummy-бит** (явный нулевой бит
+ задержка регистра `sdout`), MSB приходил через 2 BCK после фронта LRCK вместо 1. PCM5102A
(FMT=GND, Philips I2S) читал лишний ноль как знаковый бит: положительная полуволна — половинной
амплитуды, отрицательная — около +0.84…1.0 FS. Отсюда прямоугольник и постоянная ~+1.3 В.

**Исправление (rev 2, от верификатора, `i2s_tx.v`):**
```verilog
next <= {pcm_l, 8'b0, pcm_r, 8'b0};   // без явного dummy; задержку даёт регистр sdout
```

Итоговая рабочая конфигурация:
- fs = 24.4 кГц (25 МГц/1024), BCK = 1.5625 МГц (25/16), LRCK = pcm_stb = 24.41 кГц (интервалы 1024/1024/1025);
- тон 1526 Гц (ROM-шаг 64, 16 отсчётов на период), амплитуда ±2 663 515, 8 младших бит нули;
- интерполятор с 4 MAC-группами (ступени 6 / 5 / 4 / 0-3), FIFO 256 между интерполятором и модулятором,
  строгая сетка MS=8;
- ресурсы: DSP 22/28 (79 %), Logic 39 %, регистры ~27 %;
- на осциллографе: чистый синус 1526 Гц на OUTL (подтверждено).

Регрессия: добавлен `T10` (кадр I2S против эталонного приёмника Philips, `tb_i2s_tx.v` из пакета
верификатора) — всего 10 тестов.
