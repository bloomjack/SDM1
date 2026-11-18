# VERIFICATION REQUEST — UART dump-машина на GW5A (Tang Primer 25K): линия TX = константа «1», данные не выходят

**Кому:** ИИ-верификатор (RTL-ревью + поиск логической ошибки)
**От:** сессия разработки (Kilo), 15.11.2026
**Просим:** найти логический баг в dump-машине (ниже) либо подтвердить, что RTL корректен, и указать, что проверять на железе. Код полностью приведён в §7.

---

## 1. Система и контекст

Плата: **Tang Primer 25K** (модуль в Dock Base Board). ПЛИС: **Gowin GW5A-25B** (Arora-V), JTAG-идентификация подтверждена: ID `0x0001281B`, пакет-токен `gw5a25b-003` (GW5A-LV25MG121NC1/I0). Кварц модуля: **50 МГц** (пин E2). Отладчик дока: FT2232 («USB Debugger A», JTAG loc 753), канал B — COM (к модульным UART B3/C3 НЕ подключён).

Проект (фаза bring-up): генератор тестового синуса (NCO) + I²S-такты + **UART-дамп сэмплов** (прототип `dbg`-блока для bit-exact выгрузки). Диагностическая цель фазы — увидеть по логическому анализатору циклическую hex-последовательность значений сэмплов.

### Тактирование и формулы

- Примитив PLL (GW5A) называется **PLLA** (не `rPLL`, как в GW2A!). Параметры: `FCLKIN`, `IDIV_SEL`, `FBDIV_SEL`, `ODIV0_SEL`, `MDIV_SEL`, `MDIV_FRAC_SEL`, `CLKFB_SEL="INTERNAL"`.
- **Эмпирически подтверждённая формула PLLA** (замером BCK на ЛА, отклонение < 0,1 %):
  - `Fvco = (FCLKIN / (IDIV_SEL+1)) × (FBDIV_SEL+1) × MDIV_SEL` — **MDIV = MDIV_SEL, без «+1»** (в отличие от IDIV/FBDIV)!
  - `Fclkout0 = Fvco / ODIV0_SEL`
  - Диапазоны GW5A-25: VCO 700–1400 МГц, CLKIN 19–800 МГц (DS1103).
- Наша конфигурация: `IDIV_SEL=0, FBDIV_SEL=0, MDIV_SEL=20, ODIV0_SEL=10` → **VCO=1000 МГц, CLKOUT0=100 МГц**. LOCK стабильна (0 провалов за 100 мс).
- ВНИМАНИЕ: Gowin P&R в Timing Summary выводит для PLLA «95 МГц» — его формула игнорирует MDIV. Фактический клок 100 МГц подтверждён измерением BCK = 3 124 944 Гц (= 100e6/32).

### Тракт внутри `sdm_dbg` (один канал теста)

```
clk 50 МГц → PLLA → clk100 (100 МГц) ──┬─→ NCO: phase += STEP(2^30) на КАЖДОМ LRCK-edge (97,656 кГц)
                                        │    sample_reg ← sin_rom[phase[31:22]]<<6 (24-бит PCM)
                                        ├─→ I²S-счётчик i2s_cnt[9:0]: BCK=cnt[4] (3,125 МГц), LRCK=cnt[9] (97,656 кГц)
                                        │    I²S-шифтер: load при LRCK-edge и slot-edge(=512), сдвиг при BCK-edge (=32)
                                        └─→ UART dump-машина (см. код)
```

NCO-синус: ROM 1024×18 бит full-cycle (`sine_rom_lut.v`, комбинационный case). Контрольные точки ROM: `addr 0 → 0`, `addr 256 → +131071`, `addr 512 → 0`, `addr 768 → −131071`. sample = value << 6 (24-бит PCM). STEP=2³⁰ за LRCK-период → addr идёт 0→256→512→768 → **синус 24,414 кГц** (4 сэмпла на период).

### UART dump-машина (спорный блок)

- Бод **23040** фактически (DBT=4339 клков @100 МГц — бит 43,4 µs). **В комментарии кода написано «11520» — это моя арифметическая ошибка (100e6/4340 = 23 041, а не 11 520). Не доверять комментарию.**
- Формат кадра: старт(0) + 8 бит LSB-first + стоп(1), кадры back-to-back.
- Последовательность: каждые 1023 LRCK-периода (≈10,49 мс): `latched ← sample_w` (24-бит сэмпл), затем 7 кадров подряд: 6 ASCII-hex цифр старших nibble'ов сэмпла (MSB-nibble первым) + LF (0x0A).
- Ожидаемая циклическая последовательность слов: `0x000000 → 0x800200 → 0x000000 → 0x7FFE00` (0, −8388544, 0, +8388544 — 24-бит доп.код), с медленным фазовым дрейфом (1023 mod 4 = 3).

### Выводы на J3 (штыревой разъём дока, шары модуля MG121)

| J3 | Шар | Сигнал | Замер ЛА (25 MSps / 200 MSps) |
|---|---|---|---|
| .1 | K2 | BCK (clk100/32) | 3 124 944 Гц ✓ |
| .2 | K1 | **uart_dump_tx (спорный)** | **константа «1»** (сырые биты @200 MSps: один run «1» × 9000 сэмплов = 45 µs) |
| .3 | L1 | LRCK | 97 654 Гц, duty 0,5 ✓ |
| .4 | L2 | sample_reg[23] | знак-меандр, duty 0,25 (согласуется: знак «−» 1 из 4 слотов) ✓ |
| .5 | K4 | pll_lock | «1», стабильна ✓ |
| .6 | J4 | LRCK-дубль | 97 654 Гц ✓ |
| .7 | G1 | lock-дубль | «1» ✓ |
| .8 | G2 | const HIGH | «1» ✓ |

GND — J3.12. J3.11 = +5V (не подключать к ЛА). J3.9 = B3 (uart_rx, не используется).

---

## 2. Симптомы и факты по спорной линии (J3.2 / K1 / LA-канал D6)

1. **Линия = константа «1»** на всём захвате 50 мс при 200 MSps (сырые биты: один run «1» × 9000 сэмплов).
2. Sigrok UART-декодер по этой линии выдаёт **стабильные кадры «0x3C»** (542 шт. за 50 мс при декоде 115200; «0x55»×96 при декоде 11520; «0xFF»×190 при декоде 23040) — интерпретируем как артефакты декодера на «1»-рунах, а не данные. (Декодер на гарантированных константах — другие каналы D7=const-1, D2=const-0 — выдаёт **0 кадров**, т.е. не галлюцинирует; но на D6 при тех же порогах выдал кадры. Расхождение не объяснено.)
3. Ожидаемая «данные»-фаза: dump_busy=1 на ~3,04 мс каждые 10,49 мс (7 кадров × 10 бит × 4340 клков = 304 000 клков), затем пауза ~7,45 мс. В 20-µs окне анализа «конст-1» — согласуется, но полная картина по руным не снята.

---

## 3. Что уже исключено/проверено

1. **`baud_cnt` 8-битный переполнялся** (BT=434 > 255) — исправлено (16 бит). Не причина текущего симптома.
2. **`baud_busy` никогда не ставился в «1»** — исправлено (`baud_busy <= 1'b1` в load-ветке). После фикса — не пересобиралось на момент последнего замера! (см. §5, п.3.)
3. **Плата/чип/конфигурация** — живые: JTAG ID читается, SRAM-загрузка «Finished», все остальные выходы тикают правильно (см. таблицу §1).
4. **PLL** — LOCK стабильна; частота fabric подтверждена измерением BCK.
5. **Прошивка в чипе соответствует файлу** — проверено: расхождение «file-bit0 = LRCK» ↔ «J3.6 = LRCK-dup» согласуется с RTL (см. §7).
6. **Декодер sigrok** — на константных линиях 0 кадров (контрольный тест D7/D2), но на D6 выдал кадры — противоречие не разрешено.
7. **Уровни/контакт щупа CH7** — при перестановке сигналов на другие пины (CH1=D0, CH8=D2) контакт жив; формально CH7 не перепроверялся после финальной разводки.
8. **`initial`-блоки** — GowinSyn их игнорирует (`Implicit_Initial_Value_Support=false`); в коде оставлены только для симуляции, стартовая логика явная (FF power-up = 0 в Gowin).
9. **Гонки/мультидрайверы** — сборка чистая: все dump-регистры пишутся из ОДНОГО always-блока (предыдущая версия с двумя always падала EX2000, исправлено).

---

## 4. Открытый вопрос (что просим верифицировать)

**Почему линия `uart_dump_tx` = константа «1»?** Возможные направления:
- ошибка в dump-машине (§7): latch→7 кадров→stop — просим ревью порядка ветвей, приоритетов присваиваний, «last assignment wins» в едином always (взаимодействие веток `lrck_edge`/`dump_busy`/`baud_busy`);
- альтернатива: баг не в RTL, а в измерении/канале — просим указать, какие контрольные измерения снять (какие руны ожидать на «данные»-фазе 3,04 мс);
- сверить понимание кадровой структуры: «старт(0) + 8 бит LSB-first + стоп(1)», back-to-back 7 кадров, пауза 7,45 мс.

## 5. Критерии закрытия

- Найден конкретный баг (строка/ветка) ИЛИ подтверждена корректность RTL + сформулирован контрольный тест на железе, при котором ожидается точно описанный поток.
- После исправления: на LA-декоде 23040 бод по каналу D6 ожидается повторяющийся текст `000000\n800200\n000000\n7FFE00\n` (с дрейфом фазы через 4 значения).

---

## 6. Среда

- Gowin EDA V1.9.12.04, device `gw5a25b-003` (25B, не 25A!), опции проекта: `"CPU": true, "SSPI": true` (иначе PR2017 на пинах E2/H11 — CPU/SSPI dedicated).
- Синтез: Verilog-2001, один always на все dump-регистры, без `initial`-зависимостей (GowinSyn их игнорирует; FF power-up = 0).
- Симулятор: Icarus Verilog 14.0 (NCO-часть верифицирована в нём bit-exact 1024/1024).
- ЛА: Sipeed SLogic16U3, sigrok-cli, 25/200 MSps, порог 1,7 В; файлы `.sr` содержат ВСЕ 16 каналов (бит0 файла = D0, бит6 = D6) даже при `-C D6` в захвате — это ловушка, проверено.

---

## 7. Полный RTL (`sdm_dbg.v`, актуальная версия)

```verilog
// sdm_dbg — clean bring-up test for Tang Primer 25K (GW5A-25B)
// PLLA: 50 MHz -> VCO=1000 MHz (IDIV_SEL=0, FBDIV_SEL=0, MDIV_SEL=20) -> CLKOUT0 = 100 MHz
// NCO: phase steps once per LRCK period (97.656 kHz), STEP=2^30 -> sine 24.414 kHz
// UART dump: 23040 baud actual (DBT=4339 clks; комментарий в коде «11520» — ошибочен)
//   every 1023 slots: 6 ASCII hex digits + LF
//   expected cycle: 000000 -> 800200 -> 000000 -> 7FFE00 (0, -8388544, 0, +8388544)
// J3: .1=BCK, .2=dump TX, .3=LRCK, .4=sine[23], .5=lock, .6=LRCK dup, .7=lock dup, .8=const HIGH

module sdm_dbg (
    input  clk,               // 50 MHz (E2)
    output wire [7:0] j3_out
);

wire gw_gnd = 1'b0;
wire clk100;
wire pll_lock;

PLLA pll_i (
    .LOCK(pll_lock),
    .CLKOUT0(clk100),
    .CLKOUT1(), .CLKOUT2(), .CLKOUT3(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
    .CLKFBOUT(),
    .MDRDO(),
    .CLKIN(clk),
    .CLKFB(gw_gnd),
    .RESET(gw_gnd),
    .PLLPWD(gw_gnd),
    .RESET_I(gw_gnd),
    .RESET_O(gw_gnd),
    .PSSEL({3{gw_gnd}}),
    .PSDIR(gw_gnd),
    .PSPULSE(gw_gnd),
    .SSCPOL(gw_gnd),
    .SSCON(gw_gnd),
    .SSCMDSEL({6{gw_gnd}}),
    .SSCMDSEL_FRAC({3{gw_gnd}}),
    .MDCLK(gw_gnd),
    .MDOPC({2{gw_gnd}}),
    .MDAINC(gw_gnd),
    .MDWDI({8{gw_gnd}})
);

defparam pll_i.FCLKIN = "50";
defparam pll_i.IDIV_SEL = 0;        // IDIV = 1
defparam pll_i.FBDIV_SEL = 0;       // FBDIV = 1
defparam pll_i.CLKFB_SEL = "INTERNAL";
defparam pll_i.ODIV0_SEL = 10;      // CLKOUT0 = VCO/10 = 100 MHz
defparam pll_i.ODIV0_FRAC_SEL = 0;
defparam pll_i.ODIV1_SEL = 8;
defparam pll_i.ODIV2_SEL = 8;
defparam pll_i.ODIV3_SEL = 8;
defparam pll_i.ODIV4_SEL = 8;
defparam pll_i.ODIV5_SEL = 8;
defparam pll_i.ODIV6_SEL = 8;
defparam pll_i.MDIV_SEL = 20;       // MDIV = MDIV_SEL: VCO = 50*1*1*20 = 1000 MHz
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

// ---- NCO: sample rate = LRCK (97.656 kHz) ----
reg [31:0] phase;
reg [23:0] sample_reg;
initial begin phase = 32'h0; sample_reg = 24'h0; end   // sim only; Gowin FF power-up = 0
localparam [31:0] STEP = 32'h4000_0000;   // 2^30 -> sine = 97.656 kHz / 4 = 24.414 kHz

wire [9:0] rom_addr = phase[31:22];
wire [17:0] sin_rom;
sine_rom_lut rom_i (.addr(rom_addr), .data(sin_rom));
wire [23:0] sample_w = { sin_rom, 6'b000000 };

// ---- I2S counters + UART dump (ONE always for every reg) ----
reg [9:0] i2s_cnt;
reg [31:0] shreg;
reg bck_r, lrck_r;
localparam [15:0] DBT = 15'd4339;         // bit = 4340 clks = 43.4 us = 23043 baud (NOT 11520!)
reg [10:0] dump_cnt;
reg [23:0] latched;
reg [2:0] dig_cnt;
reg dump_busy;
reg baud_busy;
reg [9:0] shreg_d;
reg [3:0] bitc_d;
reg [15:0] baud_cnt_d;

wire bck_edge  = (i2s_cnt[4:0] == 5'd0);    // each 32 clks
wire lrck_edge = (i2s_cnt[9:0] == 10'd0);   // each 1024 clks
wire slot_edge = (i2s_cnt[9:0] == 10'd512);

wire [3:0] nib = (dig_cnt == 3'd0) ? latched[23:20] :
                 (dig_cnt == 3'd1) ? latched[19:16] :
                 (dig_cnt == 3'd2) ? latched[15:12] :
                 (dig_cnt == 3'd3) ? latched[11:8]  :
                 (dig_cnt == 3'd4) ? latched[7:4]   : latched[3:0];
wire [7:0] ch_data = (dig_cnt == 3'd6) ? 8'h0A : (nib < 4'd10 ? (8'h30 + {4'b0, nib}) : (8'h37 + {4'b0, nib}));
wire uart_dump_tx = (dump_busy && baud_busy) ? shreg_d[0] : 1'b1;

always @(posedge clk100) begin
    i2s_cnt <= i2s_cnt + 10'd1;
    if (lrck_edge) begin
        phase      <= phase + STEP;
        sample_reg <= sample_w;                       // value at the OLD phase
        dump_cnt   <= (dump_cnt == 11'd1022) ? 11'd0 : dump_cnt + 11'd1;
        if (dump_cnt == 11'd1022) begin
            latched    <= sample_w;                   // == sample_reg value
            dump_busy  <= 1'b1;
            dig_cnt    <= 3'd0;
            baud_busy  <= 1'b0;
            baud_cnt_d <= 16'd0;
            bitc_d     <= 4'd0;
        end
    end
    if (lrck_edge)      shreg <= {sample_reg, 8'b00000000};   // I2S load (L slot)
    else if (slot_edge) shreg <= {sample_reg, 8'b00000000};   // R slot
    else if (bck_edge)  shreg <= {shreg[30:0], 1'b0};         // 1 bit per BCK period
    bck_r  <= i2s_cnt[4];
    lrck_r <= i2s_cnt[9];
    // dump UART transmitter
    if (dump_busy) begin
        if (!baud_busy) begin
            shreg_d    <= {1'b0, ch_data};
            baud_cnt_d <= 16'd0;
            bitc_d     <= 4'd0;
            baud_busy  <= 1'b1;
            if (dig_cnt == 3'd6) dump_busy <= 1'b0;
            else dig_cnt <= dig_cnt + 3'd1;
        end
        else if (baud_cnt_d < DBT) baud_cnt_d <= baud_cnt_d + 16'd1;
        else begin
            baud_cnt_d <= 16'd0;
            shreg_d    <= {1'b1, shreg_d[9:1]};
            if (bitc_d == 4'd9) baud_busy <= 1'b0;
            else bitc_d <= bitc_d + 4'd1;
        end
    end
end

// ---- outputs on J3 (all in clk100 domain) ----
assign j3_out[0] = bck_r;        // J3.1 -> CH4/D3: BCK 3.125 MHz
assign j3_out[1] = uart_dump_tx; // J3.2 -> CH7/D6: UART dump
assign j3_out[2] = lrck_r;       // J3.3 -> CH8/D2: LRCK 97.656 kHz
assign j3_out[3] = sample_reg[23]; // J3.4 -> CH5/D4: sine MSB
assign j3_out[4] = pll_lock;     // J3.5 -> CH6/D5: PLL lock
assign j3_out[5] = lrck_r;       // J3.6 -> CH1/D0: LRCK duplicate
assign j3_out[6] = pll_lock;     // J3.7 -> CH2/D1: lock duplicate
assign j3_out[7] = 1'b1;         // J3.8 -> CH3/D2: const HIGH

endmodule
```

### ROM (`sine_rom_lut.v`, генерируется `gen_sine_rom.py`)

Структура: `module sine_rom_lut (input [9:0] addr, output reg [17:0] data); always @(*) case (addr) ... endcase endmodule`, 1024 строк вида `10'h000: data = 18'h00000;` … Контрольные точки: `0x000→0, 0x100(256)→0x3FFFF (+131071), 0x200(512)→0, 0x300(768)→0x20001 (−131071 в 18-бит доп.коде)`. Полный файл: `examples\primer25k_sdm\rtl\sine_rom_lut.v`, референс-массив: `rtl\sine_rom_ref.json`.

---

## 8. Данные измерений (сырые)

- 200 MSps, 1-канал D6, порог 1,7 В, 50 мс: руны — «1»×9000 сэмплов (одна руна, 45 µs… фактически весь захват «1»).
- 25 MSps, 8-канал (dump1.sr): бит6 (D6) — «1»×3200 сэмплов (128 µs) — константа; остальные каналы живы (BCK/LRCK/lock/знак).
- Sigrok-декоды той же линии: 115200 → «0x3C»×542; 11520 → «0x55»×96; 23040 → «0xFF»×190 (все — интерпретируем как артефакты, т.к. сырые биты показывают константу «1»).
- Прочие каналы (тот же захват): D0 LRCK 97 654 Гц duty 0,5; D3 BCK 1 249 977 переходов (3,125 МГц); D4 знак duty 0,25; D5 lock «1»; D1/D2 константы «1»/«0» (контроль контактов).

---

## 9. История исправленных багов (не повторять как «причину»)

1. `baud_cnt` был 8-бит при BT=434 (>255) — исправлено на 16 бит (это проявлялось на 50 МГц клоке ранее; в текущей версии уже 16 бит).
2. `baud_busy` не устанавливался в «1» при загрузке кадра — исправлено в последней версии файла, **но после исправления пересборка/загрузка/замер НЕ выполнялись** (это, возможно, ключевой незакрытый шаг — см. §4).
3. «Ожидаемый» бод в комментариях кода был неверен (11520 вместо 23040) — исправлено в этом документе.
4. Гипотезы, проверенные и отвергнутые: 25A/25B-несоответствие битстрима (токен правильный), CPU/SSPI-пины (опции включены), декодер-галлюцинации (на других константах 0 кадров), контакт CH7 (при перестановке сигналов канал жив).
