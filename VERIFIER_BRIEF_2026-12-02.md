# Задание верификатору: латентный дефект сборки RTL (primer25k_sdm)

**Дата:** 02.12.2026. **Устройство:** GW5A-25B, Tang Primer 25K. **Проект:** `primer25k_sdm`.

## 0. Что нужно найти

На железе поведение цифрового тракта **детерминированно зависит от нетлиста**, хотя RTL один, вход
один и тот же, а тайминг закрыт. Два образа, отличающиеся **только тем, какие внутренние сигналы
выведены на отладочные пины J3.33–40**, ведут себя по-разному:

- в одном на входе ΣΔ-модулятора `xq ≈ +5.3·10⁷` (тракт работает, на MBD идёт правильный код);
- в другом `xq ≈ 0` и MBD выдаёт idle-цикл ±1 (цифровая тишина).

Нужно найти в RTL конструкцию, из-за которой нетлист меняет функцию (а не только отводы), и
предложить исправление. Ниже — весь код проекта (RTL + тестбенчи) и собранные факты.

## 1. Устройство и тракт

- PLLA: 22.5792 МГц → **112.896 МГц**; `fs` = 112.896/2560 = **44.1 кГц** (тик `fs_tick`), кодовая
  частота 5.6448 МГц (MS=10), SPI CCLK 4.03 МГц (HP=14).
- Тракт (release, `.AA(0)`):
  I2S (44.1…192 кГц; 16/24/32-битные слоты) → `asrc_rx_i2s` → `asrc_dec2` (÷2 для 176.4/192) →
  `asrc_core_t` (x16 каскад `asrc_hb3s` + два окна Лагранжа `asrc_lag`, параметр TWO_WIN) →
  `asrc_servo` (PI, два окна φ и φ+R/2) → `asrc_feeder` → защёлка пары в `dac_top` → `dt_chain`
  (gain 0.805, интерполятор x128 = 7 ступеней `hb_stage`, 2 FIFO по 256, 2×ΣΔ 7 бит) →
  `mbd_out` (BCK 5.6448 МГц, fixed dual-mono) + `spi_init` (AK4499EX) + `fade_muten` + `fault_agg`.
- AA-опция (`.AA(1)`): второе окно (φ+R/2) + HB255 (`asrc_hb255`, 64 отвода, Q1.27, стопбэнд
  142.7 дБ) → 44.1 кГц.
- Ключевые параметры: `GAIN_NOM=105513` (0.805 Q1.17, AK4499EX 0 дБFS), FRAC_S=22, FRAC_C=14,
  `dt_chain MS=10`, `mbd_out HALF=10`, `spi_init HP=14`.

## 2. Симптом на железе (сводка)

| образ | отводы J3.33–40 | xq на входе ΣΔ | MBD | стабильность |
|---|---|---|---|---|
| `DBG_MBD=8` | латч `asrc_l_r[21:20]`, `xq[25:23]`, fade, gain, stream_ok | **+5.3·10⁷** | (нет отвода кода) | 4 загрузки подряд — good |
| `DBG_MBD=10` | `mbd_w[6:0]` + `xq[25]` | **≈0** (`xq[25]`=0) | idle ±1 | стабильно bad |
| `DBG_MBD=1` | `mbd_w[6:0]` + BCK | — | idle ±1 | стабильно bad |

Чередование образов: `mix → good, mbdxq → bad, mix → good, mbdxq → bad` (4 пары).
Оба образа: **Fmax 129.669 / 133.155 МГц, TNS 0 (setup/hold)** — тайминг закрыт.
`UserCode` mix = `0x66CA`, mbdxq = `0xE273`.

## 3. Что уже исключено / проверено

- **Вход I2S**: прямой декод J3.1–3 (J3.1→D6 BCK, J3.2→D3 LRCK, J3.3→D7 DIN) даёт ровно то, что
  подаём: DC 0.25 FS (`0x200000`), тон 997 Гц −6 дБFS (±4204262). На 192k транспорт отдаёт 32 BCK
  на кадр (16-битные слоты) — `asrc_rx_i2s` это принимает.
- **ASRC**: статусы (`dac_aa.fs`, DBG_MBD=0): 44.1k / 48k / 192k → `stream_ok=1, locked=1,
  fs_ok=1, udf=0`; латч `asrc_l_r[23:20]` несёт 0.25 FS.
- **Симуляция**: T32 (AA-шов, feeder+HB255 бит-в-бит, 867/867, единственный сдвиг 4), T33
  (интерполятор 2.24 PCM/тик, надо 2.0), T3/T4/T5 (x128 и цепь бит-в-бит), T20 (glue→dt_chain→CIC,
  k L/R без расхождений) — проходят.
- **Питание/JTAG/ЛА**: JTAG `--location 16689`, SLogic16U3 на USB3, захваты стабильны.

## 4. Гипотезы (проверить в порядке приоритета)

1. **Режим BSRAM read-during-write.** Кандидаты: `hb_stage` history (`mema`/`memb`, синхронное
   чтение `doa/ dob <= mem[...]` + запись в конце), FIFO `dt_chain` (`fifo_l/fifo_r`), FIFO
   `mbd_out`, кольцо `asrc_core_t`, ROM-ы. Если RTL читает адрес, в который в этом же такте идёт
   запись, и молча полагается на «read-before-write», Gowin может выбрать write-through/transparent
   → функция зависит от нетлиста. Проверить: найти такие пары такт-в-такт и/или сделать явный bypass.
2. **Сброс/инициализация.** `rst = ~lock_s[1]` (2-стадийная синхронизация `pll_lock`), очистка RAM
   в `hb_stage` (S_CLR), сброс FSM/счётчиков/FIFO-указателей, `mbd_out`. Асинхронный старт/короткий
   импульс → разные начальные состояния.
3. **Ширины/переполнения.** `hb_stage` gain: `s_r*c_r2` (18×27), `(p_r+65536)>>>17`, сатурация
   26 бит; `dt_chain`: `fd_se<<<6 - fd_se`, `(p63+4)>>>3`, `xint_c` sat 29 бит; квантователь
   `sdm_core`. Проверить битовые ширины на предельных кодах (gain 105513).
4. **Хрупкость синтеза от неиспользуемых generate-ветвей.** В `dac_top` теперь 10 ветвей
   `DBG_MBD` (0..10); при `DBG_MBD=1/10` используются не все. Проверить, не меняет ли добавление
   неиспользуемой ветви нетлист датапаса (сравнить синтезированные нетлисты/ресурсы).
5. **Мульти-драйвер / недопустимая конструкция**: двойное присваивание, `inout`, latch, сигнал,
   который в одном режиме не управляется.
6. **CDC на входе** (`asrc_rx_i2s`: `bck_s/lrck_s/din_s` 2–3 стадии) — маловероятно, но проверить
   метастабильность на 16-битных слотах 192k.

## 5. Как воспроизвести

```
# сборка (из каталога rtl)
gw_sh ..\cmds_rel_top.txt        # release  (132.678 МГц, DSP 27/28)
gw_sh ..\cmds_aa_top.txt         # AA       (128.744, 28/28)
gw_sh ..\cmds_dbg_top.txt        # AA+DBG   (113.204)
gw_sh ..\cmds_mix_top.txt        # DBG_MBD=8  (good: латч/xq/fade)
gw_sh ..\cmds_mbdxq_top.txt      # DBG_MBD=10 (bad: mbd_w+xq25)
python check_sta.py

# прошивка (SRAM)
programmer_cli --device GW5A-25B --cable "USB Debugger A" --location 16689 --run 2 --fs <img.fs>

# подача (REFLEX, WASAPI index 12, 48k)
python rtl/tools/siggen/siggen.py play --in dc025.wav --device 12 --loop
# захват (SLogic16U3, USB3): 16 каналов, 25 МГц, 1.6–2M отсчётов, порог 1.7 В
```

Карта ЛА (проверена): J3.1→D6 BCK, J3.2→D3 LRCK, J3.3→D7 DIN; J3.33→D14, J3.34→D12, J3.35→D13,
J3.36→D15, J3.37→D8, J3.38→D10, J3.39→D9, J3.40→D11.

Отладочные ветви `DBG_MBD` (в `dac_top.v`): 1 = MBD L (BCK+L1..L7); 2 = kill/ovf/sat/spi_done/gain;
3 = `asrc_l[25:22]`+флаги; 4 = fade state/gain; 5 = латч `asrc_l_r[23:20]`; 6 = `xq[25:23]`+v0/v1;
7 = выход интерполятора/FIFO; 8 = латч+xq+fade (good); 9 = xq[25:23]+`mbd_w[6:3]`; 10 = `mbd_w[6:0]`
+`xq[25]` (bad).

## 6. Файлы

Ниже — исходники входящие в проект (release `dac.gprj`, `dac_aa.gprj`, `dac_aa_dbg.gprj`,
отладочные `dac_rel_dbg/mix/mbdxq.gprj`) и все тестбенчи `tb_*.v` (корень и `asrc/`). Не включены
резервные копии (`backup_revA/`, `revF_backup/`, `asrc/revA_backup/`), мёртвые варианты
(`asrc/asrc_fd*`, `pcm_rom*`, `sine_rom_lut`, `sdm_dbg.v`, `dt_dbg.v`, `i2s_dbg.v`, `test_gen.v` — не входят
в текущие проекты) и крупные таблицы `asrc_fd_coef.v` (8739 строк, не используется в текущем тракте).

---

# Исходный код


Список файлов (86):

- `dac_top.v`
- `dac_rel_top.v`
- `dac_aa_top.v`
- `dac_aa_dbg_top.v`
- `dac_rel_dbg_top.v`
- `dac_rel_mix_top.v`
- `dac_rel_mbdxq_top.v`
- `dac_rel_diag_top.v`
- `dac_rel_latch_top.v`
- `dac_rel_xq_top.v`
- `dac_rel_xqm_top.v`
- `dac_rel_idata_top.v`
- `dac_rel_fade_top.v`
- `dac_rel_asrc_top.v`
- `dt_chain.v`
- `hb_stage.v`
- `interp_cascade.v`
- `interp_coeffs.v`
- `sdm_core.v`
- `mbd_out.v`
- `spi_init.v`
- `fade_muten.v`
- `fade_lut.v`
- `fault_agg.v`
- `asrc/asrc_feeder.v`
- `asrc/asrc_rx_i2s.v`
- `asrc/asrc_dec2.v`
- `asrc/dec2_coef.v`
- `asrc/asrc_servo.v`
- `asrc/asrc_core_t.v`
- `asrc/asrc_hb3s.v`
- `asrc/asrc_lag.v`
- `asrc/asrc_lag_coef.v`
- `asrc/asrc_coef_1.v`
- `asrc/asrc_coef_2.v`
- `asrc/asrc_coef_3.v`
- `asrc/asrc_coef_4.v`
- `asrc/asrc_hb255.v`
- `asrc/hb255_coef.v`
- `tb_aa_sys.v`
- `tb_asrc_hb255.v`
- `tb_asrc_hb255_vec.v`
- `tb_cic_dc.v`
- `tb_core_two_win.v`
- `tb_dbg2.v`
- `tb_dt_chain.v`
- `tb_dt_chain_mono.v`
- `tb_dt_chain_st.v`
- `tb_fade_muten.v`
- `tb_fault_agg.v`
- `tb_hb0.v`
- `tb_hb6.v`
- `tb_i2s_tx.v`
- `tb_interp.v`
- `tb_interp_rate.v`
- `tb_mbd_out.v`
- `tb_sdm_core.v`
- `tb_servo_win.v`
- `tb_spi_mode.v`
- `tb_test_gen.v`
- `tb_top_lr.v`
- `asrc/tb_asrc_fd.v`
- `asrc/tb_asrc_fd_b.v`
- `asrc/tb_asrc_hb.v`
- `asrc/tb_asrc_hb_bp.v`
- `asrc/tb_asrc_lag.v`
- `asrc/tb_asrc_lag_lat.v`
- `asrc/tb_asrc_tick.v`
- `asrc/tb_asrc_top.v`
- `asrc/tb_asrc_top_chk.v`
- `asrc/tb_asrc_top_s.v`
- `asrc/tb_dec2_dc.v`
- `asrc/tb_dec2_tone.v`
- `asrc/tb_feeder.v`
- `asrc/tb_hb3s.v`
- `asrc/tb_hb3s_full.v`
- `asrc/tb_lag_golden_lag_revA.v`
- `asrc/tb_lag_golden_lag_worst.v`
- `asrc/tb_pcm_mon.v`
- `asrc/tb_pd.v`
- `asrc/tb_pd2.v`
- `asrc/tb_rx.v`
- `asrc/tb_rx2.v`
- `asrc/tb_rx_b.v`
- `asrc/tb_servo_div.v`
- `asrc/tb_t441.v`


## `rtl/dac_top.v`

~~~verilog
// ============================================================================
//  dac_top — 112.896 MHz build: asrc_feeder -> dt_chain (stereo) -> mbd_out (AK4499EX)
//                               + spi_init; fixed dual-mono (bus A on J4, bus B on J6).
//  rev T33 (2026-12-01): the PCM5102A monitor branch (2x cic128 + pcm_mon + i2s_tx) was
//  removed from the final implementation - the release path ends at MBD for a pure 4499.
//  fs = 112.896 MHz / 2560 = 44.1 kHz; modulator 5.6448 MHz per channel (dt_chain MS=10, L/R slots);
//  I2S BCK = 112.896/40 = 2.8224 MHz (64 fs); MBD BCK = 112.896/20 = 5.6448 MHz (128 fs, OSR128).
//
//  rev B (verifier, 2026-11-18):
//   * pend_l/pend_r cleared for the WRONG channel in rev A (L fed continuously, R never);
//     set-on-fs_tick now has priority over clear;
//   * mbd_out HALF 20 -> 10: AK4499EX OSR128 needs BCK 5..6.912 MHz, MCLK:BCK = 2 or 4;
//   * spi_init HP 4 -> 14: CCLK 14.1 MHz -> 4.03 MHz (datasheet max 5 MHz).
//
//  rev G (verifier, 2026-11-19), MUTEN FSM:
//   * new state M_FLUSH: after gain=0 MUTEN stays high FLUSH_TICKS=128 fs (2.9 ms) so the
//     zeros reach the pins (measured drain ~1.5 ms; rev F cut the DAC at -4.5 dB -> click);
//   * M_MUTED hold counts fs_tick, not clocks: MUTEN low >= 8 fs = 181 us (rev F: ~4 us
//     possible, DS p.35 requires >= 100 us);
//   * stream_ok return during FLUSH -> FADEIN without toggling MUTEN.
//
//  rev H (2026-11-20), fade topology:
//   * fade/MUTEN moved to fade_muten.v + fade_lut.v; the ramps are raised-cosine, so the
//     envelope's first sidelobe drops from ~-27 dB (linear) to ~-45 dB at the same length;
//   * asymmetric: fade-out 2 ms (must finish inside the ~2.5 ms of valid audio still in
//     the pipeline), fade-in 10 ms (nothing bounds it except time-to-sound);
//   * a stream loss now HOLDS the last valid sample pair instead of injecting zeros, so
//     the ramp acts on audio and the ending is a decay instead of a step.
// ============================================================================
`default_nettype none

module dac_top #(
    // MBD is FIXED dual-mono: bus A (L) on J4, bus B (R) on J6, CSN_A J3.18, CSN_B J5.5.
    // One DAC populated = mono build (bus A); two = dual-mono. Release top = dac_rel_top.v.
    parameter integer AA = 0,          // 1 = anti-aliasing: two Lagrange windows + HB255 88.2->44.1
    parameter integer DBG_MBD = 0      // 1 = LA test: J3.33..40 carry MBD bus L (BCK + L1..L7)
) (
    input  wire       clk,
    input  wire       i2s_bck,     // I2S input from the transport (J3.30)
    input  wire       i2s_lrck,    //                              (J3.31)
    input  wire       i2s_din,     //                              (J3.32)
    output wire [7:0] j3_out,
    output wire [16:0] j3_hi,      // J3.13 .. J3.29 (SPI + MUTEN; J3.21-28 parked)
    output wire [7:0]  j3_dbg,     // J3.33 .. J3.40 (LA diagnostic taps)
    output wire [7:0]  mbd_l,      // J4.5..12: BCK_L + MBD_L1..7
    output wire [7:0]  mbd_r,      // J6.5..12: BCK_R + MBD_R1..7
    output wire        csn_r       // J5.5: CSN chip R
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
    defparam pll_i.FCLKIN = "22.5792";
    defparam pll_i.CLKFB_SEL = "INTERNAL";
    defparam pll_i.MDIV_SEL = 40;       // VCO 903.168 MHz
    defparam pll_i.ODIV0_SEL = 8;       // 112.896 MHz fabric
    defparam pll_i.CLKOUT0_EN = "TRUE";

    reg [1:0] lock_s;
    wire rst = ~lock_s[1];
    always @(posedge clk25) lock_s <= {lock_s[0], pll_lock};

    // MBD mode is fixed: mono per chip, dual-mono buses (bus A=L, bus B=R).

    // ---- NCO removed: final path is external I2S -> ASRC ----

    reg  [11:0] tick;                   // fs = clk25/2560 = 44.1 kHz
    // rev H7f: register the tick pulse next to the counter. The combinational
    // (tick==0) compare drove the feeder's stream_ok CE through a long route
    // (tick_9 -> af/stream_ok/CE = 8.10 ns in the H7e build).
    wire        fs_tick_now = (tick == 12'd0);
    reg         fs_tick;
    always @(posedge clk25) fs_tick <= fs_tick_now;
    reg         pend_l, pend_r;
    reg  signed [23:0] asrc_l_r, asrc_r_r;      // ASRC outputs latched at fs_tick
    wire signed [25:0] asrc_l, asrc_r;
    wire               asrc_valid;
    wire        [15:0] dbg_status;
    wire               dbg_slow;
    wire               dt_ovf, mbd_ovf, sdm_sat;   // datapath faults
    wire               dbg_iv, dbg_ich, dbg_v0, dbg_v1;   // dt_chain taps (DBG_MBD=6)
    wire signed [28:0] dbg_xint;
    wire signed [25:0] dbg_idata;
    wire               dbg_empty, dbg_afull;
    wire               fault_kill;
    wire [1:0]         fault_level;
    wire [7:0]         fault_src;

    wire               pcm_ready;
    wire signed [7:0]  k_out;
    wire               k_valid, k_ch;

    // ---- digital fade + MUTEN (rev H) --------------------------------------
    // Raised-cosine ramps, hold-last-frame topology: fade-out 2 ms (bounded by the
    // ~2.5 ms of valid audio still inside the pipeline), fade-in 10 ms. The DAC is
    // hard-muted only after gain=0 and the zeros have reached the pins (fade_muten).
    wire        stream_ok;                 // from asrc_feeder
    wire        spi_done;                  // from spi_init
    wire [17:0] gain_r;
    wire        muten_r;
    wire [2:0]  fade_state;                // reserved for a debug tap

    fade_muten fade (
        .clk(clk25), .rst(rst), .tick(fs_tick),
        .stream_ok(stream_ok), .spi_done(spi_done),
        .gain(gain_r), .muten(muten_r), .state(fade_state), .kill(fault_kill)
    );

    wire               feed_ch    = ~pend_l;                    // L first, then R
    wire               feed_valid = (pend_l | pend_r) & pcm_ready;
    // rev H: on loss the last VALID sample pair is held (sample-and-hold) instead of
    // feeding zeros. The stream stays continuous, so the raised-cosine ramp is what
    // brings the output to zero; feeding zeros made the ramp multiply silence and the
    // audio stopped with a step at the dt_chain input.
    wire signed [23:0] feed_pcm   = feed_ch ? asrc_r_r : asrc_l_r;

    asrc_feeder #(.AA(AA)) af(.clk(clk25), .rst(rst), .tick(fs_tick),
        .bck_i(i2s_bck), .lrck_i(i2s_lrck), .din_i(i2s_din),
        .out_l(asrc_l), .out_r(asrc_r), .out_valid(asrc_valid), .stream_ok(stream_ok),
        .dbg_locked(), .dbg_timeout(), .dbg_frame(), .dbg_slow(dbg_slow), .dbg_status(dbg_status));

    // ---- fault policy: one place decides what a fault means -----------------
    // critical (data already damaged) -> kill: mute now, no fade
    // warning (legal during re-acquire) -> level only, audio keeps playing
    fault_agg fagg (.clk(clk25), .rst(rst), .tick(fs_tick),
        .run(dbg_status[14]),
        .core_udf(dbg_status[8]), .core_ovf(dbg_status[7]), .core_late(dbg_status[6]),
        .rx_ovf(dbg_status[5]), .slot_err(dbg_status[4]),
        .dt_ovf(dt_ovf), .mbd_ovf(mbd_ovf), .sdm_sat(sdm_sat),
        .kill(fault_kill), .level(fault_level), .src(fault_src));

    dt_chain #(.MS(10)) chain (
        .clk(clk25), .rst(rst),
        .pcm_valid(feed_valid), .pcm_ch(feed_ch), .pcm(feed_pcm), .gain(gain_r),
        .pcm_ready(pcm_ready), .k_out(k_out), .k_valid(k_valid), .k_ch(k_ch),
        .dbg_iv(dbg_iv), .dbg_ich(dbg_ich), .dbg_xint(dbg_xint), .dbg_v0(dbg_v0), .dbg_v1(dbg_v1),
        .dbg_idata(dbg_idata), .dbg_empty(dbg_empty), .dbg_afull(dbg_afull),
        .ovf(dt_ovf), .sdm_sat(sdm_sat)
    );

    always @(posedge clk25) begin
        if (rst) begin
            tick <= 12'd0; pend_l <= 1'b0; pend_r <= 1'b0;
            asrc_l_r <= 24'sd0; asrc_r_r <= 24'sd0;
        end else begin
            tick <= (tick == 12'd2559) ? 12'd0 : tick + 12'd1;
            // rev B: clear the channel that was actually fed (feed_ch=0 -> L), set wins
            pend_l <= fs_tick | (pend_l & ~(feed_valid & ~feed_ch));
            pend_r <= fs_tick | (pend_r & ~(feed_valid &  feed_ch));
            if (fs_tick && stream_ok) begin         // rev H: hold the last VALID pair
                asrc_l_r <= asrc_l[25:2];          // Q1.25 -> Q1.23
                asrc_r_r <= asrc_r[25:2];
            end
        end
    end

    // ---- AK4499EX MBD serializer (fixed dual-mono) ----
    wire              mbd_bck_w, mbd_bck_b_w, mbd_lrck_w, mbd_ready;
    wire signed [6:0] mbd_w, mbd_b_w;
    mbd_out #(.HALF(10), .LRCK_BCK(128), .PHASE(0)) mbd (       // BCK 5.6448 MHz
        .clk(clk25), .rst(rst),
        .k_valid(k_valid), .k_ch(k_ch), .k_code(k_out),
        .k_ready(mbd_ready), .bck(mbd_bck_w), .bck_b(mbd_bck_b_w), .lrck(mbd_lrck_w),
        .mbd(mbd_w), .mbd_b(mbd_b_w), .ovf(mbd_ovf)
    );

    // ---- AK4499EX control (SPI): fixed two chips, MONO bytes ----
    wire pd_n, cs_n, cs_n_b_w, sclk_c, mosi_w;
    spi_init #(.HP(14)) spi (                          // CCLK 4.03 MHz
        .clk(clk25), .rst(rst),
        .pd_n(pd_n), .cs_n(cs_n), .cs_n_b(cs_n_b_w),
        .sclk(sclk_c), .mosi(mosi_w), .done(spi_done)
    );

    // ---- necessary signals only: I2S to DAC + SPI + LOCK ----
    // TEMP TEST MAP: AK4499EX MBD on the first LA pod (DAC I2S still on J3.13-15)
    // rev H2: the first LA pod (J3.1-8) carries the RAW transport input instead of the MBD
    // duplicates - MBD was verified bit-exact (T9) and is still on J3.21-28 for the DAC.
    // Tapped before the receiver's synchroniser, so the LA sees the true Reflex waveform.
    assign j3_out[0] = i2s_bck;    // J3.1 K2  transport BCK
    assign j3_out[1] = i2s_lrck;   // J3.2 K1  transport LRCK
    assign j3_out[2] = i2s_din;    // J3.3 L1  transport DIN
    assign j3_out[3] = 1'b0;       // J3.4 L2
    assign j3_out[4] = 1'b0;       // J3.5 K4
    assign j3_out[5] = 1'b0;       // J3.6 J4
    assign j3_out[6] = 1'b0;       // J3.7 G1
    assign j3_out[7] = 1'b0;       // J3.8 G2

    // ---- J3.13..J3.29: AK4499EX control + MUTEN (j3_hi[0] = J3.13) ----
assign j3_hi[0]    = 1'b0;       // J3.13 C2  free (PCM5102A monitor removed)
assign j3_hi[1]    = 1'b0;       // J3.14 B2  free
assign j3_hi[2]    = 1'b0;       // J3.15 F1  free
    assign j3_hi[3]    = 1'b0;       // J3.16 free (MCLK comes from the DAC board)
    assign j3_hi[4]    = pd_n;       // J3.17 A1  PDN
    assign j3_hi[5]    = cs_n;       // J3.18 E1  CSN
    assign j3_hi[6]    = sclk_c;     // J3.19 D1  CCLK
    assign j3_hi[7]    = mosi_w;     // J3.20 E3  CDTI
    // J3.21-28 (old single-chip MBD bus) are parked at 0: the MBD goes to J4/J6.
    assign j3_hi[8]    = 1'b0;      // J3.21 J2
    assign j3_hi[9]    = 1'b0;      // J3.22 J1
    assign j3_hi[10]   = 1'b0;      // J3.23 H4
    assign j3_hi[11]   = 1'b0;      // J3.24 G4
    assign j3_hi[12]   = 1'b0;      // J3.25 H2
    assign j3_hi[13]   = 1'b0;      // J3.26 H1
    assign j3_hi[14]   = 1'b0;      // J3.27 J7
    assign j3_hi[15]   = 1'b0;      // J3.28 K7
    // ---- MUTEN pin: owned by fade_muten (fade -> flush -> mute at zero output) ----
    assign j3_hi[16]    = muten_r;   // J3.29 L8  MUTEN pin

    // ---- LA taps on J3.33..40; DBG_MBD=1 replaces the status flags with MBD bus L ----
    generate if (DBG_MBD == 10) begin : g_dbgmbdxq
        // full serialized code + xq magnitude bit (DBG_MBD=10)
        assign j3_dbg[0] = mbd_w[0];                      // J3.33 -> D14 (L1)
        assign j3_dbg[1] = mbd_w[1];                      // J3.34 -> D12
        assign j3_dbg[2] = mbd_w[2];                      // J3.35 -> D13
        assign j3_dbg[3] = mbd_w[3];                      // J3.36 -> D15
        assign j3_dbg[4] = mbd_w[4];                      // J3.37 -> D8
        assign j3_dbg[5] = mbd_w[5];                      // J3.38 -> D10
        assign j3_dbg[6] = mbd_w[6];                      // J3.39 -> D9
        assign j3_dbg[7] = dbg_xint[25];                  // J3.40 -> D11 xq>=0.5*2^26?
    end else if (DBG_MBD == 9) begin : g_dbgxqmbd
        // xq and the serialized code at the same time (DBG_MBD=9)
        assign j3_dbg[0] = dbg_xint[25];                  // J3.33 -> D14
        assign j3_dbg[1] = dbg_xint[24];                  // J3.34 -> D12
        assign j3_dbg[2] = dbg_xint[23];                  // J3.35 -> D13
        assign j3_dbg[3] = mbd_w[6];                      // J3.36 -> D15
        assign j3_dbg[4] = mbd_w[5];                      // J3.37 -> D8
        assign j3_dbg[5] = mbd_w[4];                      // J3.38 -> D10
        assign j3_dbg[6] = mbd_w[3];                      // J3.39 -> D9
        assign j3_dbg[7] = (fade_state == 3'd3);          // J3.40 -> D11
    end else if (DBG_MBD == 8) begin : g_dbgmix
        // combined probe (DBG_MBD=8): latch vs SDM input vs fade
        assign j3_dbg[0] = asrc_l_r[21];                  // J3.33 -> D14
        assign j3_dbg[1] = asrc_l_r[20];                  // J3.34 -> D12
        assign j3_dbg[2] = dbg_xint[25];                  // J3.35 -> D13
        assign j3_dbg[3] = dbg_xint[24];                  // J3.36 -> D15
        assign j3_dbg[4] = dbg_xint[23];                  // J3.37 -> D8
        assign j3_dbg[5] = (fade_state == 3'd3);          // J3.38 -> D10  M_IDLE
        assign j3_dbg[6] = gain_r[16];                    // J3.39 -> D9
        assign j3_dbg[7] = stream_ok;                     // J3.40 -> D11
    end else if (DBG_MBD == 7) begin : g_dbgidata
        // interp output / FIFO state probe (DBG_MBD=7)
        assign j3_dbg[0] = dbg_idata[25];                 // J3.33 -> D14
        assign j3_dbg[1] = dbg_idata[24];                 // J3.34 -> D12
        assign j3_dbg[2] = dbg_idata[23];                 // J3.35 -> D13
        assign j3_dbg[3] = dbg_idata[22];                 // J3.36 -> D15
        assign j3_dbg[4] = dbg_iv;                        // J3.37 -> D8
        assign j3_dbg[5] = dbg_empty;                     // J3.38 -> D10
        assign j3_dbg[6] = dbg_afull;                     // J3.39 -> D9
        assign j3_dbg[7] = dbg_ich;                       // J3.40 -> D11
    end else if (DBG_MBD == 6) begin : g_dbgxq
        // dt_chain internal probe (DBG_MBD=6): SDM input xq top bits + handshake
        assign j3_dbg[0] = dbg_xint[25];                  // J3.33 -> D14
        assign j3_dbg[1] = dbg_xint[24];                  // J3.34 -> D12
        assign j3_dbg[2] = dbg_xint[23];                  // J3.35 -> D13
        assign j3_dbg[3] = dbg_iv;                        // J3.36 -> D15 interp out_valid
        assign j3_dbg[4] = dbg_ich;                       // J3.37 -> D8
        assign j3_dbg[5] = dbg_v0;                        // J3.38 -> D10
        assign j3_dbg[6] = dbg_v1;                        // J3.39 -> D9
        assign j3_dbg[7] = pcm_ready;                     // J3.40 -> D11
    end else if (DBG_MBD == 5) begin : g_dbglatch
        // latch/dt_chain input probe (DBG_MBD=5)
        assign j3_dbg[0] = asrc_l_r[23];                  // J3.33 -> D14 latch bit 23
        assign j3_dbg[1] = asrc_l_r[22];                  // J3.34 -> D12
        assign j3_dbg[2] = asrc_l_r[21];                  // J3.35 -> D13
        assign j3_dbg[3] = asrc_l_r[20];                  // J3.36 -> D15
        assign j3_dbg[4] = asrc_l[23];                    // J3.37 -> D8  ASRC output (ref)
        assign j3_dbg[5] = feed_valid;                    // J3.38 -> D10
        assign j3_dbg[6] = pcm_ready;                     // J3.39 -> D9
        assign j3_dbg[7] = stream_ok;                     // J3.40 -> D11
    end else if (DBG_MBD == 4) begin : g_dbgfade
        // fade/gain probe (DBG_MBD=4): state 0=MUTED 1=UNMUTE 2=FADEIN 3=IDLE 4=FADEOUT 5=FLUSH
        assign j3_dbg[0] = fade_state[0];                 // J3.33 -> D14
        assign j3_dbg[1] = fade_state[1];                 // J3.34 -> D12
        assign j3_dbg[2] = fade_state[2];                 // J3.35 -> D13
        assign j3_dbg[3] = muten_r;                       // J3.36 -> D15
        assign j3_dbg[4] = gain_r[17];                    // J3.37 -> D8
        assign j3_dbg[5] = gain_r[16];                    // J3.38 -> D10
        assign j3_dbg[6] = gain_r[15];                    // J3.39 -> D9
        assign j3_dbg[7] = asrc_l[23];                    // J3.40 -> D11 (input is flowing)
    end else if (DBG_MBD == 3) begin : g_dbgasrc
        // ASRC output probe (DBG_MBD=3): bits 25..22 of asrc_l (Q1.25) + handshake flags
        assign j3_dbg[0] = asrc_l[25];                    // J3.33 -> D14
        assign j3_dbg[1] = asrc_l[24];                    // J3.34 -> D12
        assign j3_dbg[2] = asrc_l[23];                    // J3.35 -> D13
        assign j3_dbg[3] = asrc_l[22];                    // J3.36 -> D15
        assign j3_dbg[4] = asrc_valid;                    // J3.37 -> D8  feeder out_valid
        assign j3_dbg[5] = stream_ok;                     // J3.38 -> D10
        assign j3_dbg[6] = pcm_ready;                     // J3.39 -> D9  dt_chain in_ready
        assign j3_dbg[7] = pend_l;                        // J3.40 -> D11 feed pending L
    end else if (DBG_MBD == 2) begin : g_dbgflt
        // bench diagnosis of the mute/gain path (DBG_MBD=2); pin map as the status build
        assign j3_dbg[0] = stream_ok;                     // J3.33 -> D14
        assign j3_dbg[1] = spi_done;                      // J3.34 -> D12
        assign j3_dbg[2] = muten_r;                       // J3.35 -> D13
        assign j3_dbg[3] = fault_kill;                    // J3.36 -> D15
        assign j3_dbg[4] = dt_ovf;                        // J3.37 -> D8
        assign j3_dbg[5] = mbd_ovf;                       // J3.38 -> D10
        assign j3_dbg[6] = sdm_sat;                       // J3.39 -> D9
        assign j3_dbg[7] = (gain_r == 18'd105513);        // J3.40 -> D11 gain == GAIN_NOM
    end else if (DBG_MBD) begin : g_dbgmbd
        assign j3_dbg[0] = mbd_bck_w;      // J3.33 K9  MBD BCK_L 5.6448 MHz
        assign j3_dbg[1] = mbd_w[0];       // J3.34 L9  L1 (LSB)
        assign j3_dbg[2] = mbd_w[1];       // J3.35 K8
        assign j3_dbg[3] = mbd_w[2];       // J3.36 J8
        assign j3_dbg[4] = mbd_w[3];       // J3.37 F6
        assign j3_dbg[5] = mbd_w[4];       // J3.38 F7
        assign j3_dbg[6] = mbd_w[5];       // J3.39 J10
        assign j3_dbg[7] = mbd_w[6];       // J3.40 J11 L7
    end else begin : g_dbgst
        assign j3_dbg[0]    = stream_ok;      // J3.33 K9  ASRC open
        assign j3_dbg[1]    = dbg_status[13]; // J3.34 L9  locked
        assign j3_dbg[2]    = dbg_status[9];  // J3.35 K8  fs_ok
        assign j3_dbg[3]    = dbg_status[8];  // J3.36 J8  udf (sticky)
        assign j3_dbg[4]    = dbg_status[7];  // J3.37 F6  ovf (sticky)
        assign j3_dbg[5]    = dbg_status[6];  // J3.38 F7  late (sticky)
        assign j3_dbg[6]    = dbg_status[5];  // J3.39 J10 rx_ovf (sticky)
        assign j3_dbg[7]    = dbg_status[4];  // J3.40 J11 slot_err (sticky)
    end endgenerate

    // ---- fixed dual-mono: bus A (L) on J4.5..12, bus B (R) on J6.5..12 -----------
    // J4.5  C11_IOL5A  BCK_L      J4.6  C10_IOL5B  L1 (LSB)   ... J4.12 G10_IOT7B  L7
    // J6.5  H5_IOT61A  BCK_R      J6.6  J5_IOT61B  R1 (LSB)   ... J6.12 G5_IOT72B  R7
    assign mbd_l[0] = mbd_bck_w;
    assign mbd_l[1] = mbd_w[0];
    assign mbd_l[2] = mbd_w[1];
    assign mbd_l[3] = mbd_w[2];
    assign mbd_l[4] = mbd_w[3];
    assign mbd_l[5] = mbd_w[4];
    assign mbd_l[6] = mbd_w[5];
    assign mbd_l[7] = mbd_w[6];
    assign mbd_r[0] = mbd_bck_b_w;
    assign mbd_r[1] = mbd_b_w[0];
    assign mbd_r[2] = mbd_b_w[1];
    assign mbd_r[3] = mbd_b_w[2];
    assign mbd_r[4] = mbd_b_w[3];
    assign mbd_r[5] = mbd_b_w[4];
    assign mbd_r[6] = mbd_b_w[5];
    assign mbd_r[7] = mbd_b_w[6];
    assign csn_r    = cs_n_b_w;                        // J5.5 L5: CSN chip R



endmodule

`default_nettype wire
~~~

## `rtl/dac_rel_top.v`

~~~verilog
// ============================================================================
//  dac_rel_top — release top: fixed dual-mono MBD, no PCM5102A monitor.
//  bus A (L) on J4, bus B (R) on J6, CSN_A J3.18, CSN_B J5.5; one DAC populated =
//  mono build (bus A), two = dual-mono. No mode strap, no stereo DDR.
// ============================================================================
`default_nettype none

module dac_rel_top #(
    parameter integer AA = 0,
    parameter integer DBG_MBD = 0
) (
    input  wire        clk,
    input  wire        i2s_bck,
    input  wire        i2s_lrck,
    input  wire        i2s_din,
    output wire [7:0]  j3_out,
    output wire [16:0] j3_hi,
    output wire [7:0]  j3_dbg,
    output wire [7:0]  mbd_l,
    output wire [7:0]  mbd_r,
    output wire        csn_r
);
    dac_top #(.AA(AA), .DBG_MBD(DBG_MBD)) u_dac (
        .clk(clk), .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_din(i2s_din),
        .j3_out(j3_out), .j3_hi(j3_hi), .j3_dbg(j3_dbg),
        .mbd_l(mbd_l), .mbd_r(mbd_r), .csn_r(csn_r)
    );
endmodule

`default_nettype wire
~~~

## `rtl/dac_aa_top.v`

~~~verilog
// AA release top: same path and hierarchy as dac_rel_top (u_dac = dac_top), with
// the anti-aliasing stage enabled (two Lagrange windows -> HB255 88.2->44.1).
// Keeping the single u_dac level matches i2s_rel.sdc (u_dac/clk25, u_dac/lock_s[1]).
`default_nettype none

module dac_aa_top (
    input  wire        clk,
    input  wire        i2s_bck,
    input  wire        i2s_lrck,
    input  wire        i2s_din,
    output wire [7:0]  j3_out,
    output wire [16:0] j3_hi,
    output wire [7:0]  j3_dbg,
    output wire [7:0]  mbd_l,
    output wire [7:0]  mbd_r,
    output wire        csn_r
);
    dac_top #(.AA(1), .DBG_MBD(0)) u_dac (
        .clk(clk), .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_din(i2s_din),
        .j3_out(j3_out), .j3_hi(j3_hi), .j3_dbg(j3_dbg),
        .mbd_l(mbd_l), .mbd_r(mbd_r), .csn_r(csn_r)
    );
endmodule

`default_nettype wire
~~~

## `rtl/dac_aa_dbg_top.v`

~~~verilog
// LA test top: AA enabled, and J3.33..40 carry the MBD bus L (BCK + L1..L7) instead
// of the status flags, so the logic analyzer (J3 first/last 8 pins) can capture the
// ASRC I2S input echo (J3.1..3) and the MBD output of channel L on the same header.
`default_nettype none

module dac_aa_dbg_top (
    input  wire        clk,
    input  wire        i2s_bck,
    input  wire        i2s_lrck,
    input  wire        i2s_din,
    output wire [7:0]  j3_out,
    output wire [16:0] j3_hi,
    output wire [7:0]  j3_dbg,
    output wire [7:0]  mbd_l,
    output wire [7:0]  mbd_r,
    output wire        csn_r
);
    dac_top #(.AA(1), .DBG_MBD(1)) u_dac (
        .clk(clk), .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_din(i2s_din),
        .j3_out(j3_out), .j3_hi(j3_hi), .j3_dbg(j3_dbg),
        .mbd_l(mbd_l), .mbd_r(mbd_r), .csn_r(csn_r)
    );
endmodule

`default_nettype wire
~~~

## `rtl/dac_rel_dbg_top.v`

~~~verilog
// ============================================================================
//  dac_rel_dbg_top — release path (AA=0, no PCM5102A monitor) with the MBD tap on
//  J3.33..40 (DBG_MBD=1), for measuring the REAL release output on the bench:
//  J3.33 = BCK_L 5.6448 MHz, J3.34..40 = L1..L7 (LSB first). The DAC buses J4/J6
//  keep carrying the same MBD. Same ports and hierarchy as dac_rel_top (u_dac), so
//  the hierarchical constraints in i2s_rel.sdc (u_dac/clk25) still apply.
// ============================================================================
`default_nettype none

module dac_rel_dbg_top (
    input  wire        clk,
    input  wire        i2s_bck,
    input  wire        i2s_lrck,
    input  wire        i2s_din,
    output wire [7:0]  j3_out,
    output wire [16:0] j3_hi,
    output wire [7:0]  j3_dbg,
    output wire [7:0]  mbd_l,
    output wire [7:0]  mbd_r,
    output wire        csn_r
);
    dac_top #(.AA(0), .DBG_MBD(1)) u_dac (
        .clk(clk), .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_din(i2s_din),
        .j3_out(j3_out), .j3_hi(j3_hi), .j3_dbg(j3_dbg),
        .mbd_l(mbd_l), .mbd_r(mbd_r), .csn_r(csn_r)
    );
endmodule

`default_nettype wire
~~~

## `rtl/dac_rel_mix_top.v`

~~~verilog
// ============================================================================
//  dac_rel_mix_top — release path (AA=0) with the MUTE/GAIN/FAULT taps on J3.33..40
//  (DBG_MBD=2): [0]=stream_ok [1]=spi_done [2]=muten [3]=kill [4]=dt_ovf [5]=mbd_ovf
//  [6]=sdm_sat [7]=gain==GAIN_NOM. Same ports/hierarchy as dac_rel_top (u_dac).
// ============================================================================
`default_nettype none

module dac_rel_mix_top (
    input  wire        clk,
    input  wire        i2s_bck,
    input  wire        i2s_lrck,
    input  wire        i2s_din,
    output wire [7:0]  j3_out,
    output wire [16:0] j3_hi,
    output wire [7:0]  j3_dbg,
    output wire [7:0]  mbd_l,
    output wire [7:0]  mbd_r,
    output wire        csn_r
);
    dac_top #(.AA(0), .DBG_MBD(8)) u_dac (
        .clk(clk), .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_din(i2s_din),
        .j3_out(j3_out), .j3_hi(j3_hi), .j3_dbg(j3_dbg),
        .mbd_l(mbd_l), .mbd_r(mbd_r), .csn_r(csn_r)
    );
endmodule

`default_nettype wire
~~~

## `rtl/dac_rel_mbdxq_top.v`

~~~verilog
// ============================================================================
//  dac_rel_mbdxq_top — release path (AA=0) with the MUTE/GAIN/FAULT taps on J3.33..40
//  (DBG_MBD=2): [0]=stream_ok [1]=spi_done [2]=muten [3]=kill [4]=dt_ovf [5]=mbd_ovf
//  [6]=sdm_sat [7]=gain==GAIN_NOM. Same ports/hierarchy as dac_rel_top (u_dac).
// ============================================================================
`default_nettype none

module dac_rel_mbdxq_top (
    input  wire        clk,
    input  wire        i2s_bck,
    input  wire        i2s_lrck,
    input  wire        i2s_din,
    output wire [7:0]  j3_out,
    output wire [16:0] j3_hi,
    output wire [7:0]  j3_dbg,
    output wire [7:0]  mbd_l,
    output wire [7:0]  mbd_r,
    output wire        csn_r
);
    dac_top #(.AA(0), .DBG_MBD(10)) u_dac (
        .clk(clk), .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_din(i2s_din),
        .j3_out(j3_out), .j3_hi(j3_hi), .j3_dbg(j3_dbg),
        .mbd_l(mbd_l), .mbd_r(mbd_r), .csn_r(csn_r)
    );
endmodule

`default_nettype wire
~~~

## `rtl/dac_rel_diag_top.v`

~~~verilog
// ============================================================================
//  dac_rel_diag_top — release path (AA=0) with the MUTE/GAIN/FAULT taps on J3.33..40
//  (DBG_MBD=2): [0]=stream_ok [1]=spi_done [2]=muten [3]=kill [4]=dt_ovf [5]=mbd_ovf
//  [6]=sdm_sat [7]=gain==GAIN_NOM. Same ports/hierarchy as dac_rel_top (u_dac).
// ============================================================================
`default_nettype none

module dac_rel_diag_top (
    input  wire        clk,
    input  wire        i2s_bck,
    input  wire        i2s_lrck,
    input  wire        i2s_din,
    output wire [7:0]  j3_out,
    output wire [16:0] j3_hi,
    output wire [7:0]  j3_dbg,
    output wire [7:0]  mbd_l,
    output wire [7:0]  mbd_r,
    output wire        csn_r
);
    dac_top #(.AA(0), .DBG_MBD(2)) u_dac (
        .clk(clk), .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_din(i2s_din),
        .j3_out(j3_out), .j3_hi(j3_hi), .j3_dbg(j3_dbg),
        .mbd_l(mbd_l), .mbd_r(mbd_r), .csn_r(csn_r)
    );
endmodule

`default_nettype wire
~~~

## `rtl/dac_rel_latch_top.v`

~~~verilog
// ============================================================================
//  dac_rel_latch_top — release path (AA=0) with the MUTE/GAIN/FAULT taps on J3.33..40
//  (DBG_MBD=2): [0]=stream_ok [1]=spi_done [2]=muten [3]=kill [4]=dt_ovf [5]=mbd_ovf
//  [6]=sdm_sat [7]=gain==GAIN_NOM. Same ports/hierarchy as dac_rel_top (u_dac).
// ============================================================================
`default_nettype none

module dac_rel_latch_top (
    input  wire        clk,
    input  wire        i2s_bck,
    input  wire        i2s_lrck,
    input  wire        i2s_din,
    output wire [7:0]  j3_out,
    output wire [16:0] j3_hi,
    output wire [7:0]  j3_dbg,
    output wire [7:0]  mbd_l,
    output wire [7:0]  mbd_r,
    output wire        csn_r
);
    dac_top #(.AA(0), .DBG_MBD(5)) u_dac (
        .clk(clk), .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_din(i2s_din),
        .j3_out(j3_out), .j3_hi(j3_hi), .j3_dbg(j3_dbg),
        .mbd_l(mbd_l), .mbd_r(mbd_r), .csn_r(csn_r)
    );
endmodule

`default_nettype wire
~~~

## `rtl/dac_rel_xq_top.v`

~~~verilog
// ============================================================================
//  dac_rel_xq_top — release path (AA=0) with the MUTE/GAIN/FAULT taps on J3.33..40
//  (DBG_MBD=2): [0]=stream_ok [1]=spi_done [2]=muten [3]=kill [4]=dt_ovf [5]=mbd_ovf
//  [6]=sdm_sat [7]=gain==GAIN_NOM. Same ports/hierarchy as dac_rel_top (u_dac).
// ============================================================================
`default_nettype none

module dac_rel_xq_top (
    input  wire        clk,
    input  wire        i2s_bck,
    input  wire        i2s_lrck,
    input  wire        i2s_din,
    output wire [7:0]  j3_out,
    output wire [16:0] j3_hi,
    output wire [7:0]  j3_dbg,
    output wire [7:0]  mbd_l,
    output wire [7:0]  mbd_r,
    output wire        csn_r
);
    dac_top #(.AA(0), .DBG_MBD(6)) u_dac (
        .clk(clk), .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_din(i2s_din),
        .j3_out(j3_out), .j3_hi(j3_hi), .j3_dbg(j3_dbg),
        .mbd_l(mbd_l), .mbd_r(mbd_r), .csn_r(csn_r)
    );
endmodule

`default_nettype wire
~~~

## `rtl/dac_rel_xqm_top.v`

~~~verilog
// ============================================================================
//  dac_rel_xqm_top — release path (AA=0) with the MUTE/GAIN/FAULT taps on J3.33..40
//  (DBG_MBD=2): [0]=stream_ok [1]=spi_done [2]=muten [3]=kill [4]=dt_ovf [5]=mbd_ovf
//  [6]=sdm_sat [7]=gain==GAIN_NOM. Same ports/hierarchy as dac_rel_top (u_dac).
// ============================================================================
`default_nettype none

module dac_rel_xqm_top (
    input  wire        clk,
    input  wire        i2s_bck,
    input  wire        i2s_lrck,
    input  wire        i2s_din,
    output wire [7:0]  j3_out,
    output wire [16:0] j3_hi,
    output wire [7:0]  j3_dbg,
    output wire [7:0]  mbd_l,
    output wire [7:0]  mbd_r,
    output wire        csn_r
);
    dac_top #(.AA(0), .DBG_MBD(9)) u_dac (
        .clk(clk), .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_din(i2s_din),
        .j3_out(j3_out), .j3_hi(j3_hi), .j3_dbg(j3_dbg),
        .mbd_l(mbd_l), .mbd_r(mbd_r), .csn_r(csn_r)
    );
endmodule

`default_nettype wire
~~~

## `rtl/dac_rel_idata_top.v`

~~~verilog
// ============================================================================
//  dac_rel_idata_top — release path (AA=0) with the MUTE/GAIN/FAULT taps on J3.33..40
//  (DBG_MBD=2): [0]=stream_ok [1]=spi_done [2]=muten [3]=kill [4]=dt_ovf [5]=mbd_ovf
//  [6]=sdm_sat [7]=gain==GAIN_NOM. Same ports/hierarchy as dac_rel_top (u_dac).
// ============================================================================
`default_nettype none

module dac_rel_idata_top (
    input  wire        clk,
    input  wire        i2s_bck,
    input  wire        i2s_lrck,
    input  wire        i2s_din,
    output wire [7:0]  j3_out,
    output wire [16:0] j3_hi,
    output wire [7:0]  j3_dbg,
    output wire [7:0]  mbd_l,
    output wire [7:0]  mbd_r,
    output wire        csn_r
);
    dac_top #(.AA(0), .DBG_MBD(7)) u_dac (
        .clk(clk), .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_din(i2s_din),
        .j3_out(j3_out), .j3_hi(j3_hi), .j3_dbg(j3_dbg),
        .mbd_l(mbd_l), .mbd_r(mbd_r), .csn_r(csn_r)
    );
endmodule

`default_nettype wire
~~~

## `rtl/dac_rel_fade_top.v`

~~~verilog
// ============================================================================
//  dac_rel_fade_top — release path (AA=0) with the MUTE/GAIN/FAULT taps on J3.33..40
//  (DBG_MBD=2): [0]=stream_ok [1]=spi_done [2]=muten [3]=kill [4]=dt_ovf [5]=mbd_ovf
//  [6]=sdm_sat [7]=gain==GAIN_NOM. Same ports/hierarchy as dac_rel_top (u_dac).
// ============================================================================
`default_nettype none

module dac_rel_fade_top (
    input  wire        clk,
    input  wire        i2s_bck,
    input  wire        i2s_lrck,
    input  wire        i2s_din,
    output wire [7:0]  j3_out,
    output wire [16:0] j3_hi,
    output wire [7:0]  j3_dbg,
    output wire [7:0]  mbd_l,
    output wire [7:0]  mbd_r,
    output wire        csn_r
);
    dac_top #(.AA(0), .DBG_MBD(4)) u_dac (
        .clk(clk), .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_din(i2s_din),
        .j3_out(j3_out), .j3_hi(j3_hi), .j3_dbg(j3_dbg),
        .mbd_l(mbd_l), .mbd_r(mbd_r), .csn_r(csn_r)
    );
endmodule

`default_nettype wire
~~~

## `rtl/dac_rel_asrc_top.v`

~~~verilog
// ============================================================================
//  dac_rel_asrc_top — release path (AA=0) with the MUTE/GAIN/FAULT taps on J3.33..40
//  (DBG_MBD=2): [0]=stream_ok [1]=spi_done [2]=muten [3]=kill [4]=dt_ovf [5]=mbd_ovf
//  [6]=sdm_sat [7]=gain==GAIN_NOM. Same ports/hierarchy as dac_rel_top (u_dac).
// ============================================================================
`default_nettype none

module dac_rel_asrc_top (
    input  wire        clk,
    input  wire        i2s_bck,
    input  wire        i2s_lrck,
    input  wire        i2s_din,
    output wire [7:0]  j3_out,
    output wire [16:0] j3_hi,
    output wire [7:0]  j3_dbg,
    output wire [7:0]  mbd_l,
    output wire [7:0]  mbd_r,
    output wire        csn_r
);
    dac_top #(.AA(0), .DBG_MBD(3)) u_dac (
        .clk(clk), .i2s_bck(i2s_bck), .i2s_lrck(i2s_lrck), .i2s_din(i2s_din),
        .j3_out(j3_out), .j3_hi(j3_hi), .j3_dbg(j3_dbg),
        .mbd_l(mbd_l), .mbd_r(mbd_r), .csn_r(csn_r)
    );
endmodule

`default_nettype wire
~~~

## `rtl/dt_chain.v`

~~~verilog
// ============================================================================
//  dt_chain — stereo PCM -> gain 0.668 -> interp x128 (26-bit) -> 2x SDM
//
//  The interpolator produces 128 samples per PCM in a burst; a 256-entry FIFO
//  decouples that burst from the modulator, which is fed from a strict MS-clock
//  grid. This keeps the k-stream sample instants evenly spaced (no pitch jitter)
//  while the average rate is 128*fs.
//
//  Pipelined for 112.896 MHz: the input gain is a registered skid stage and the
//  FIFO -> modulator scaling takes two clocks. The k-stream is emitted by the
//  modulators' own out_valid (the cores are 6-step pipelines).
//
//  MS = 10 (final): grid 11.2896 MHz alternating L/R -> 5.6448 MHz = 128*fs per
//  channel, one sample per core every 20 clocks (core needs 9, CIC up to 18).
//  rev B (verifier, 2026-11-18): per-channel FIFOs + strict L/R slot alternation.
//
//  Bit-exact with dt_model_st.py (values/order unchanged by the FIFO).
// ============================================================================
`default_nettype none

module dt_chain #(
    parameter integer MS = 8
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               pcm_valid,
    input  wire               pcm_ch,
    input  wire signed [23:0] pcm,
    input  wire        [17:0] gain,          // Q1.17 fade coefficient (nominal 87556 = 0.668)
    output wire               pcm_ready,
    output wire signed [7:0]  k_out,
    output wire               k_valid,
    output wire               k_ch,
    output wire               dbg_iv,
    output wire               dbg_ich,
    output wire signed [28:0] dbg_xint,
    output wire               dbg_v0,
    output wire               dbg_v1,
    output wire signed [25:0] dbg_idata,
    output wire               dbg_empty,
    output wire               dbg_afull,
    output reg                ovf,           // interp FIFO write refused - sticky
    output wire               sdm_sat        // OR of both modulators' clamp pulses
);
    // ---- headroom gain 0.668 (Q1.17) is now applied by interp stage 0 (SCALE=1),
    // which frees the dedicated 26x18 multiplier (DSP 28 -> 27). Same arithmetic:
    // (x26 * gain + 65536) >>> 17, saturated, done in hb_stage before the MAC loop.
    wire signed [25:0] x26 = {pcm, 2'b00};                   // Q1.23 -> Q1.25

    // ---- interpolator (channel-tagged, one MAC unit per stage) ----
    // No skid stage any more: stage 0 applies the gain and needs in_valid for one cycle,
    // so pcm_ready is simply the cascade's in_ready (the feeder holds pend until then).
    wire               i_ready, i_valid, i_ch;
    wire signed [25:0] i_data;

    // ---- per-channel burst FIFOs: interp -> modulator (rev B) ----
    // The interpolator emits 128 samples of ONE channel in a burst. rev A used a
    // single FIFO, so one core received samples every MS clocks (sdm_core needs 9,
    // cic128 needs up to 18) -> silent drops at MS<9 and in the CIC.
    // rev B: one FIFO per channel; the MS grid alternates L, R, L, R ... so each
    // core (and each downstream CIC) sees exactly one sample per 2*MS clocks.
    // Per-channel values and order are unchanged -> still bit-exact.
    reg [25:0] fifo_l [0:255];
    reg [25:0] fifo_r [0:255];
    reg [8:0]  wp_l, rp_l, wp_r, rp_r;
    wire       empty_l = (wp_l == rp_l);
    wire       empty_r = (wp_r == rp_r);
    wire       full_l  = ((wp_l - rp_l) == 9'd256);
    wire       full_r  = ((wp_r - rp_r) == 9'd256);
    // rev G (timing): registered almost-full, threshold 248 of 256. One write per clock max
    // and 1-clk flag latency -> overflow impossible; measured max fill is 71, so no
    // functional change. Removes the subtract+compare from the CE / out_ready path.
    reg        afull_l, afull_r;
    always @(posedge clk) begin
        if (rst) begin afull_l <= 1'b0; afull_r <= 1'b0; end
        else begin
            afull_l <= ((wp_l - rp_l) >= 9'd248);
            afull_r <= ((wp_r - rp_r) >= 9'd248);
        end
    end
    wire       i_full  = i_ch ? afull_r : afull_l;    // back-pressure for the channel on the bus
    reg [4:0]  tick;
    reg        slot;                                  // 0 = L slot, 1 = R slot
    wire       grid = (tick == 5'd0);
    wire       pop_l = grid && !slot && !empty_l;
    wire       pop_r = grid &&  slot && !empty_r;
    wire       pop   = pop_l | pop_r;

    // ---- Q1.25 -> modulator units, two stages ----
    reg signed [25:0] fd_r;
    reg               fch_r, av, av2;
    reg signed [32:0] p63_r;
    wire signed [32:0] fd_se = {{7{fd_r[25]}}, fd_r};   // 26 -> 33 bit, x63 without losing MSBs
    wire signed [32:0] psh = (p63_r + 33'sd4) >>> 3;
    wire signed [28:0] xint_c = (psh > 33'sd268435455)  ? 29'sd268435455 :
                                (psh < -33'sd268435456) ? -29'sd268435456 : psh[28:0];

    reg signed [28:0] xq;
    reg               xq_ch, xq_v;

    always @(posedge clk) begin
        if (rst) begin
            wp_l <= 9'd0; rp_l <= 9'd0; wp_r <= 9'd0; rp_r <= 9'd0;
            tick <= 5'd0; slot <= 1'b0;
            fd_r <= 26'sd0; fch_r <= 1'b0; av <= 1'b0; av2 <= 1'b0; p63_r <= 33'sd0;
            xq <= 29'sd0; xq_ch <= 1'b0; xq_v <= 1'b0; ovf <= 1'b0;
        end else begin
            if (i_valid && !i_full) begin
                if (i_ch) begin fifo_r[wp_r[7:0]] <= i_data; wp_r <= wp_r + 9'd1; end
                else      begin fifo_l[wp_l[7:0]] <= i_data; wp_l <= wp_l + 9'd1; end
            end else if (i_valid && i_full) begin
                ovf <= 1'b1;                    // write refused -> a sample was lost
            end
            if (pop_l) rp_l <= rp_l + 9'd1;
            if (pop_r) rp_r <= rp_r + 9'd1;

            tick <= (tick == (MS[4:0] - 5'd1)) ? 5'd0 : tick + 5'd1;
            if (grid) slot <= ~slot;                  // strict L/R alternation of grid slots

            if (pop) begin
                fd_r  <= pop_r ? fifo_r[rp_r[7:0]] : fifo_l[rp_l[7:0]];
                fch_r <= pop_r;
                av    <= 1'b1;
            end else begin
                av <= 1'b0;
            end
            p63_r <= (fd_se <<< 6) - fd_se;    // exactly x63 in 33 bits (64x - x); verified by T5
            av2   <= av;
            xq    <= xint_c;
            xq_ch <= fch_r;
            xq_v  <= av2;
        end
    end

    interp_cascade interp (
        .clk(clk), .rst(rst),
        .in_valid(pcm_valid), .in_ch(pcm_ch), .in_data(x26), .gain(gain), .in_ready(i_ready),
        .out_valid(i_valid), .out_ch(i_ch), .out_data(i_data), .out_ready(!i_full)
    );
    assign pcm_ready = i_ready;

    // ---- two modulators ----
    wire signed [7:0] k0, k1;
    wire              v0, v1, ovl0, ovl1;

    assign sdm_sat = ovl0 | ovl1;

    sdm_core core0 (.clk(clk), .rst(rst), .in_valid(xq_v & ~xq_ch), .x_in(xq),
                    .k_out(k0), .out_valid(v0), .ovl(ovl0));
    sdm_core core1 (.clk(clk), .rst(rst), .in_valid(xq_v &  xq_ch), .x_in(xq),
                    .k_out(k1), .out_valid(v1), .ovl(ovl1));

    assign k_out   = v1 ? k1 : k0;
    assign k_valid = v0 | v1;
    assign k_ch    = v1;

    assign dbg_iv   = i_valid;
    assign dbg_ich  = i_ch;
    assign dbg_xint = xq;
    assign dbg_v0    = v0;
    assign dbg_v1    = v1;
    assign dbg_idata = i_data;
    assign dbg_empty = empty_l | empty_r;
    assign dbg_afull = afull_l | afull_r;

endmodule

`default_nettype wire
~~~

## `rtl/hb_stage.v`

~~~verilog
// ============================================================================
//  hb_stage — halfband x2 stage, 26-bit samples (Q1.25), stereo (2 banks)
//
//  112.896 MHz version:
//   * the delay line lives in BSRAM circular buffers; the channel is the top
//     address bit, so ONE array per read port serves both banks (no 26-bit
//     channel mux after the RAM: it was 0.5 ns + routing on the critical path);
//   * the 18x27 multiply reads fabric registers: s_r (the RAM pair sum) and
//     c_r2 (the coefficient) are both registered, so the DSP is fed by the
//     fabric, not by BSRAM DO (rev T33: the second pipeline register s_r2 was
//     removed - it cost one clock per MAC and the cascade could only take
//     1.676 PCM per 2560-clk tick instead of the required 2.000);
//
//    S_ISS/S_LOAD : read history pair + prefetch coefficient
//    S_SUM        : s_r = hist[j] + hist[L-1-j]        (fabric register)
//    S_MAC        : p_r = c_r2*s_r ; acc += p_r ; issue read j+1   (2 clocks/MAC)
//    S_FIN/S_SAT  : acc_f, round/shift/saturate
//    S_OUTE/S_OUTO: two output samples per input
//    SCALE=1      : the fade gain is applied by the stage-0 multiplier
//                   (S_9/S_10/S_11/S_12, same multiplier, same rounding)
//
//  Window after writing the new sample at wpw-1 (per bank!):
//    hist[i] = mem[{ch, (wpw_ch - 1 - i) mod L}]
//  Arithmetic order is unchanged (bit-identical to the FF-based version).
// ============================================================================
`default_nettype none

module hb_stage #(
    parameter integer L  = 100,
    parameter integer AW = 6,
    parameter integer SCALE = 0        // 1 = apply the fade gain here (stage 0)
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    input  wire               in_ch,
    input  wire signed [25:0] in_data,
    input  wire signed [17:0] gain,    // Q1.17 fade coefficient, used only when SCALE=1
    output wire               in_ready,
    output wire               out_valid,
    output wire               out_ch,
    output wire signed [25:0] out_data,
    input  wire               out_ready,
    output wire [AW-1:0]      caddr,
    input  wire signed        [17:0] coef
);
    localparam integer HALF = L / 2;
    localparam integer AWX  = (L > 64) ? 7 : (L > 32) ? 6 : (L > 16) ? 5 : 4;
    localparam signed [25:0] SMAX = 26'sd33554431;
    localparam signed [25:0] SMIN = -26'sd33554432;

    // ---- histories: 2 read ports x (2^(AWX+1)) entries, channel = top address bit ----
    // The array is sized to the full {channel, index} address space (2*L <= 2^(AWX+1)):
    // an L-deep-per-bank array with the channel as the top bit would address past the end
    // for channel 1.
    localparam integer MEMN = (2 << AWX);
    reg signed [25:0] mema [0:MEMN-1];
    reg signed [25:0] memb [0:MEMN-1];

    reg [AWX-1:0]     wpw0, wpw1, ji;
    reg [AW-1:0]      j;
    reg [3:0]         st;
    reg               ch_r;
    reg signed [17:0] c_r, c_r2;
    reg signed [26:0] s_r;
    reg signed [44:0] p_r;
    reg signed [54:0] acc, acc_f;
    reg               pv;                         // p_r holds a valid product
    reg signed [25:0] ev_sat, odd_r, doa, dob;
    wire [AWX-1:0]    wpw   = ch_r  ? wpw1 : wpw0;   // pointer of the sample in flight (reads)
    wire [AWX-1:0]    wpw_i = in_ch ? wpw1 : wpw0;   // pointer of the incoming sample (write)

    assign in_ready  = (st == 4'd0);
    assign caddr     = (st == 4'd4) ? (j + {{(AW-1){1'b0}}, 1'b1}) : j;   // prefetch coef(j+1) in MAC
    assign out_valid = (st == 4'd7) || (st == 4'd8);
    assign out_ch    = ch_r;
    assign out_data  = (st == 4'd7) ? ev_sat : odd_r;

    // ---- circular read addresses for index i1 ----
    wire [AWX:0] tA = {1'b0, wpw} + L - {1'b0, ji} - 1'b1;   // (wpw-1-ji) mod L
    wire [AWX:0] tB = {1'b0, wpw} + {1'b0, ji};              // (wpw+ji) mod L
    wire [AWX-1:0] addrA = (tA >= L) ? (tA - L) : tA[AWX-1:0];
    wire [AWX-1:0] addrB = (tB >= L) ? (tB - L) : tB[AWX-1:0];

    // BSRAM power-up state (hardware is 0; this keeps simulation deterministic)
    integer ii;
    initial begin
        for (ii = 0; ii < MEMN; ii = ii + 1) begin
            mema[ii] = 26'sd0; memb[ii] = 26'sd0;
        end
    end

    // ---- write ports (new sample becomes index 0 of the window) ----
    // SCALE=1: the fade gain is applied with the stage-0 multiplier (idle ~92 % of
    // the time). The product was registered in p_r during S_10, so the write path is
    // register -> add/shift/saturate -> BSRAM (no multiplier in the write path).
    reg [AWX-1:0]     wa_d;
    reg               wch_d;
    reg signed [25:0] gs_r;                        // SCALE=1: scaled sample, registered
    wire signed [44:0] gsh   = (p_r + 45'sd65536) >>> 17;
    wire signed [25:0] gsatv = (gsh > 45'sd33554431)  ? SMAX :
                               (gsh < -45'sd33554432) ? SMIN : gsh[25:0];

    always @(posedge clk) begin
        if (in_valid && (st == 4'd0) && !SCALE) begin
            mema[{in_ch, wpw_i}] <= in_data;
            memb[{in_ch, wpw_i}] <= in_data;
        end
        if (SCALE && st == 4'd12) begin
            mema[{wch_d, wa_d}] <= gs_r;
            memb[{wch_d, wa_d}] <= gs_r;
        end
    end

    // ---- two synchronous read ports; the channel is part of the address ----
    always @(posedge clk) begin
        doa <= mema[{ch_r, addrA}];
        dob <= memb[{ch_r, addrB}];
    end

    // ---- MAC datapath ----
    // ONE multiply expression, no operand mux. s_r and c_r2 are fabric registers in
    // front of the DSP (rev T33: s_r2 removed to get 2 clocks per MAC; the RAM pair
    // sum is still registered in s_r, so the DSP is not fed from BSRAM DO).
    wire signed [26:0]  ma      = s_r;
    wire signed [17:0]  mb      = c_r2;
    wire signed [26:0]  xsum    = {{1{doa[25]}}, doa} + {{1{dob[25]}}, dob};
    wire signed [44:0]  p_comb  = mb * ma;
    wire signed [54:0]  p_r_se  = {{10{p_r[44]}}, p_r};
    wire signed [54:0]  acc_n   = pv ? (acc + p_r_se) : acc;
    wire signed [54:0]  shr     = (acc_f + 55'sd65536) >>> 17;
    wire signed [25:0]  satv    = (shr > 55'sd33554431)  ? SMAX :
                                  (shr < -55'sd33554432) ? SMIN : shr[25:0];

    always @(posedge clk) begin
        if (rst) begin
            wpw0 <= {AWX{1'b0}};
            wpw1 <= {AWX{1'b0}};
            ji   <= {AWX{1'b0}};
            j    <= {AW{1'b0}};
            st   <= 4'd0;
            ch_r <= 1'b0;
            acc  <= 55'sd0; pv <= 1'b0;
        end else begin
            case (st)
            4'd0: begin
                if (in_valid) begin
                    if (in_ch) wpw1 <= (wpw1 == L - 1) ? {AWX{1'b0}} : wpw1 + 1'b1;
                    else       wpw0 <= (wpw0 == L - 1) ? {AWX{1'b0}} : wpw0 + 1'b1;
                    ji   <= {AWX{1'b0}};
                    j    <= {AW{1'b0}};
                    ch_r <= in_ch;
                    acc  <= 55'sd0;
                    pv   <= 1'b0;
                    if (SCALE) begin
                        wa_d  <= wpw_i;          // write address of the incoming sample
                        wch_d <= in_ch;
                        s_r   <= {in_data[25], in_data};   // latch NOW (handshake cycle)
                        c_r   <= gain;                      // gain of this sample
                        st    <= 4'd9;           // gain multiply first (same DSP)
                    end else begin
                        st <= 4'd1;
                    end
                end
            end
            4'd9: begin                             // SCALE=1: coefficient for the gain MAC
                c_r2 <= c_r;
                st   <= 4'd10;
            end
            4'd10: begin                            // SCALE=1: p_r = s_r * c_r2
                p_r <= p_comb;
                pv  <= 1'b0;
                st  <= 4'd11;
            end
            4'd11: begin                            // SCALE=1: round/saturate -> gs_r
                gs_r <= gsatv;
                st   <= 4'd12;
            end
            4'd12: st <= 4'd1;                      // gs_r written to the history this cycle
            4'd1: begin                             // fetch coef(0)
                c_r <= coef;
                st  <= 4'd2;
            end
            4'd2: begin                             // load operands: sum of the RAM pair
                s_r  <= xsum;
                c_r2 <= c_r;                        // coefficient for this MAC (prefetched)
                if (j == HALF - 1) odd_r <= doa;
                ji  <= j + {{(AWX-AW){1'b0}}, 1'b1};
                st  <= 4'd4;                        // rev T33: 2 clocks per MAC (S_3 removed)
            end
            4'd4: begin                             // multiply result + accumulate
                c_r <= coef;                        // prefetch coef(j+1)
                p_r <= p_comb;
                pv  <= 1'b1;
                acc <= acc_n;
                if (j == HALF - 1) begin
                    st <= 4'd5;
                end else begin
                    j   <= j + {{(AW-1){1'b0}}, 1'b1};
                    ji  <= j + {{(AWX-AW){1'b0}}, 2'd2};
                    st  <= 4'd2;
                end
            end
            4'd5: begin
                acc_f <= acc_n;
                st    <= 4'd6;
            end
            4'd6: begin
                ev_sat <= satv;
                st     <= 4'd7;
            end
            4'd7: if (out_ready) st <= 4'd8;
            4'd8: if (out_ready) st <= 4'd0;
            default: st <= 4'd0;
            endcase
        end
    end

endmodule

`default_nettype wire
~~~

## `rtl/interp_cascade.v`

~~~verilog
// ============================================================================
//  interp_cascade — 7 halfband stages x2 each (x128), 26-bit stereo samples
//  One dedicated 18x27 multiplier PER STAGE (7 DSP): the slowest stage (6) is
//  384 MACs per PCM, which fits 48.83 kHz (512 cycles/PCM) on a 25 MHz clock.
//  Samples carry a channel bit; each stage has two history banks.
// ============================================================================
`default_nettype none

module interp_cascade #(
    parameter integer SCALE0 = 1      // 1 = stage 0 applies the fade gain (dt_chain)
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    input  wire               in_ch,
    input  wire signed [25:0] in_data,
    input  wire signed [17:0] gain,      // fade, applied by stage 0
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


    hb_stage #(.L(100), .AW(6), .SCALE(SCALE0)) s0 (.clk(clk), .rst(rst), .in_valid(v[0]), .in_ch(c[0]),
        .in_data(d[0]), .gain(gain),
        .in_ready(r[0]), .out_valid(v[1]), .out_ch(c[1]), .out_data(d[1]), .out_ready(r[1]),
        .caddr(ca0), .coef(cd0));
    hb_stage #(.L(18), .AW(4))  s1 (.clk(clk), .rst(rst), .in_valid(v[1]), .in_ch(c[1]), .in_data(d[1]), .gain(18'sd0),
        .in_ready(r[1]), .out_valid(v[2]), .out_ch(c[2]), .out_data(d[2]), .out_ready(r[2]),
        .caddr(ca1), .coef(cd1));
    hb_stage #(.L(14), .AW(3))  s2 (.clk(clk), .rst(rst), .in_valid(v[2]), .in_ch(c[2]), .in_data(d[2]), .gain(18'sd0),
        .in_ready(r[2]), .out_valid(v[3]), .out_ch(c[3]), .out_data(d[3]), .out_ready(r[3]),
        .caddr(ca2), .coef(cd2));
    hb_stage #(.L(12), .AW(3))  s3 (.clk(clk), .rst(rst), .in_valid(v[3]), .in_ch(c[3]), .in_data(d[3]), .gain(18'sd0),
        .in_ready(r[3]), .out_valid(v[4]), .out_ch(c[4]), .out_data(d[4]), .out_ready(r[4]),
        .caddr(ca3), .coef(cd3));
    hb_stage #(.L(12), .AW(3))  s4 (.clk(clk), .rst(rst), .in_valid(v[4]), .in_ch(c[4]), .in_data(d[4]), .gain(18'sd0),
        .in_ready(r[4]), .out_valid(v[5]), .out_ch(c[5]), .out_data(d[5]), .out_ready(r[5]),
        .caddr(ca4), .coef(cd4));
    hb_stage #(.L(12), .AW(3))  s5 (.clk(clk), .rst(rst), .in_valid(v[5]), .in_ch(c[5]), .in_data(d[5]), .gain(18'sd0),
        .in_ready(r[5]), .out_valid(v[6]), .out_ch(c[6]), .out_data(d[6]), .out_ready(r[6]),
        .caddr(ca5), .coef(cd5));
    hb_stage #(.L(12), .AW(3))  s6 (.clk(clk), .rst(rst), .in_valid(v[6]), .in_ch(c[6]), .in_data(d[6]), .gain(18'sd0),
        .in_ready(r[6]), .out_valid(v[7]), .out_ch(c[7]), .out_data(d[7]), .out_ready(r[7]),
        .caddr(ca6), .coef(cd6));


endmodule

`default_nettype wire
~~~

## `rtl/interp_coeffs.v`

~~~verilog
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
~~~

## `rtl/sdm_core.v`

~~~verilog
// ============================================================================
//  sdm_core — 5th-order multibit sigma-delta modulator (AK4499EX MBD path)
//
//  Bit-exact hardware twin of sdm_golden_model.py (golden_vectors.txt), now
//  evaluated as a 6-step pipeline so one sample spans several clk cycles
//  (needed at 112.896 MHz). Arithmetic, widths and rounding are unchanged.
//
//   S0: latch x, f = s1[0]+s1[1]+s1[2]
//   S1: y = x + f
//   S2: k = clip(round_half_up(y/2^22))
//   S3: e = (k<<22) - y;  o0 = e+s1[0]; o1 = o0+s1[1]; o2 = o1+s1[2]
//   S4: 10 coefficient products registered
//   S5: shifts, sums, clamp; states updated, k_out/out_valid
//
//  Fixed point: FRAC_S = 22 (states in LSB units of 1 DAC step),
//               FRAC_C = 14 (coefficients Q3.14).
//  rev C (verifier, 2026-11-18):
//   * S9 added: every multiplier gets its own operand register (DSP input
//     register), products are pure CE registers (DSP output register);
//   * no reset on pure datapath registers (states s1/s2 and k_out keep reset);
//   * latency 10 clk from in_valid to out_valid; ONE SAMPLE PER 10 CLK MAX.
//     in_valid while busy is ignored (dt_chain rev B gives 20 clk per core).
//  (rev A header said "1 sample per 6 clk" - wrong: rev A needed 9 clk.)
// ============================================================================
`default_nettype none
`timescale 1ns/1ps

module sdm_core (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    input  wire signed [28:0] x_in,      // x * 63 * 2^22 (LSB units), signed
    output reg  signed [7:0]  k_out,     // -63..+63
    output reg                out_valid,
    output reg                ovl         // 1-clk pulse when a state would have clamped
);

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

    // ---- state registers ----
    reg signed [24:0] s1_0, s1_1, s1_2;
    reg signed [24:0] s2_0, s2_1, s2_2;

    // ---- pipeline registers ----
    reg [3:0]          st;
    reg signed [28:0]  xr;
    reg signed [26:0]  f_r;
    reg signed [29:0]  y_r, yr_r;
    reg signed [30:0]  em;
    reg signed [7:0]   k_r;
    reg signed [26:0]  e_r, o0_r, o1_r, o2_r;
    reg signed [43:0]  PB1_0, PA1_0;
    reg signed [43:0]  PB1_1, PA1_1, PB2_1, PA2_1;
    reg signed [43:0]  PB1_2, PA1_2, PB2_2, PA2_2;
    // per-multiplier operand registers (one per DSP, absorbed as input registers)
    reg signed [26:0]  mA1_0, mB1_1, mA1_1, mA2_1, mB1_2, mA1_2, mA2_2;
    reg signed [26:0]  sh_e, sh_o0, sh_o1;

    // 44-bit sign-extended operands for the shift-only products
    wire signed [43:0] e44 = {{17{sh_e[26]}},  sh_e};
    wire signed [43:0] o0_44 = {{17{sh_o0[26]}}, sh_o0};
    wire signed [43:0] o1_44 = {{17{sh_o1[26]}}, sh_o1};

    // ---- S2: quantizer ----
    wire signed [30:0] yr = yr_r + 31'sd2097152;
    wire signed [31:0] kf = yr >>> 22;
    wire signed [7:0]  kc = (kf > 32'sd63)  ? 8'sd63 :
                            (kf < -32'sd63) ? -8'sd63 : kf[7:0];

    // ---- S3: error and section inputs ----
    wire signed [29:0]  v_r  = {k_r, 22'b0};
    wire signed [26:0]  e_c = em[26:0];
    wire signed [26:0]  s1_0_se = {{2{s1_0[24]}}, s1_0};
    wire signed [26:0]  s1_1_se = {{2{s1_1[24]}}, s1_1};
    wire signed [26:0]  s1_2_se = {{2{s1_2[24]}}, s1_2};
    wire signed [26:0]  o0_c = e_c + s1_0_se;
    wire signed [26:0]  o1_c = o0_c + s1_1_se;
    wire signed [26:0]  o2_c = o1_c + s1_2_se;

    // ---- S5: recombination ----
    wire signed [31:0] s2_0_se = {{7{s2_0[24]}}, s2_0};
    wire signed [31:0] s2_1_se = {{7{s2_1[24]}}, s2_1};
    wire signed [31:0] s2_2_se = {{7{s2_2[24]}}, s2_2};

    reg  signed [29:0] T_B1_0, T_A1_0, T_B1_1, T_A1_1, T_B2_1, T_A2_1, T_B1_2, T_A1_2, T_B2_2, T_A2_2;
    wire signed [29:0] T_B1_0_n = (PB1_0 + 44'sd8192) >>> 14;
    wire signed [29:0] T_A1_0_n = (PA1_0 + 44'sd8192) >>> 14;
    wire signed [29:0] T_B1_1_n = (PB1_1 + 44'sd8192) >>> 14;
    wire signed [29:0] T_A1_1_n = (PA1_1 + 44'sd8192) >>> 14;
    wire signed [29:0] T_B2_1_n = (PB2_1 + 44'sd8192) >>> 14;
    wire signed [29:0] T_A2_1_n = (PA2_1 + 44'sd8192) >>> 14;
    wire signed [29:0] T_B1_2_n = (PB1_2 + 44'sd8192) >>> 14;
    wire signed [29:0] T_A1_2_n = (PA1_2 + 44'sd8192) >>> 14;
    wire signed [29:0] T_B2_2_n = (PB2_2 + 44'sd8192) >>> 14;
    wire signed [29:0] T_A2_2_n = (PA2_2 + 44'sd8192) >>> 14;

    // ---- S6/S12/S13: the state update is split over three clocks (rev H7e) ----
    // T_B1 - T_A1 + s2 + sat() + the overload compare used to be one 32-bit
    // subtract + 32-bit add + 32-bit compares in a single cycle (T_B1 -> ovl was
    // 1.49 ns in the H7e build). Arithmetic is unchanged: d = T_B1 - T_A1,
    // raw = d + s2, then sat() on the registered raw value.
    reg signed [31:0] d1_0, d1_1, d1_2, d2_1, d2_2;
    reg signed [31:0] raw1_0, raw1_1, raw1_2, raw2_1, raw2_2;
    // overload detection: a state outside [-2^23, +2^23] is what sat() clamps. Every
    // legal value has top byte 0x00 (0..8388607) or 0xFF (-8388608..-1), so an 8-bit
    // compare per state is enough and no wide comparator enters the state path.
    wire [4:0] sat_hit = {
        (raw1_0[31:24] != 8'h00) & (raw1_0[31:24] != 8'hFF),
        (raw1_1[31:24] != 8'h00) & (raw1_1[31:24] != 8'hFF),
        (raw1_2[31:24] != 8'h00) & (raw1_2[31:24] != 8'hFF),
        (raw2_1[31:24] != 8'h00) & (raw2_1[31:24] != 8'hFF),
        (raw2_2[31:24] != 8'h00) & (raw2_2[31:24] != 8'hFF)
    };

    function signed [24:0] sat;
        input signed [31:0] v;
        begin
            if (v > 32'sd8388608)       sat = CLAMP_S;
            else if (v < -32'sd8388608) sat = -CLAMP_S;
            else                        sat = v[24:0];
        end
    endfunction

    always @(posedge clk) begin
        if (rst) begin
            s1_0 <= 25'sd0; s1_1 <= 25'sd0; s1_2 <= 25'sd0;
            s2_0 <= 25'sd0; s2_1 <= 25'sd0; s2_2 <= 25'sd0;
            st <= 4'd0;
            k_out <= 8'sd0;
            out_valid <= 1'b0;
        end else begin
            out_valid <= 1'b0;
            ovl       <= 1'b0;
            case (st)
            4'd0: if (in_valid) begin
                xr  <= x_in;
                f_r <= s1_0 + s1_1 + s1_2;
                st  <= 4'd1;
            end
            4'd1: begin
                y_r <= xr + f_r;
                st  <= 4'd2;
            end
            4'd2: begin
                yr_r <= y_r;
                st   <= 4'd7;
            end
            4'd7: begin
                k_r <= kc;
                st  <= 4'd3;
            end
            4'd3: begin
                em <= v_r - yr_r;
                st <= 4'd8;
            end
            4'd8: begin
                e_r  <= e_c;
                o0_r <= o0_c;
                o1_r <= o1_c;
                o2_r <= o2_c;
                st   <= 4'd9;
            end
            4'd9: begin                             // operand registers, one per multiplier
                mA1_0 <= o0_r; mB1_1 <= o0_r;
                mA1_1 <= o1_r; mA2_1 <= o1_r; mB1_2 <= o1_r;
                mA1_2 <= o2_r; mA2_2 <= o2_r;
                sh_e  <= e_r;  sh_o0 <= o0_r; sh_o1 <= o1_r;
                st    <= 4'd4;
            end
            4'd4: begin
                PB1_0 <= -( e44 <<< 14);                     // B1_0 = -16384
                PA1_0 <= $signed(A1_0) * $signed({{17{mA1_0[26]}}, mA1_0});
                PB1_1 <= $signed(B1_1) * $signed({{17{mB1_1[26]}}, mB1_1});
                PA1_1 <= $signed(A1_1) * $signed({{17{mA1_1[26]}}, mA1_1});
                PB2_1 <=   o0_44 <<< 14;                       // B2_1 = +16384
                PA2_1 <= $signed(A2_1) * $signed({{17{mA2_1[26]}}, mA2_1});
                PB1_2 <= $signed(B1_2) * $signed({{17{mB1_2[26]}}, mB1_2});
                PA1_2 <= $signed(A1_2) * $signed({{17{mA1_2[26]}}, mA1_2});
                PB2_2 <=   o1_44 <<< 14;                       // B2_2 = +16384
                PA2_2 <= $signed(A2_2) * $signed({{17{mA2_2[26]}}, mA2_2});
                st <= 4'd5;
            end
            4'd5: begin
                T_B1_0 <= T_B1_0_n; T_A1_0 <= T_A1_0_n;
                T_B1_1 <= T_B1_1_n; T_A1_1 <= T_A1_1_n;
                T_B2_1 <= T_B2_1_n; T_A2_1 <= T_A2_1_n;
                T_B1_2 <= T_B1_2_n; T_A1_2 <= T_A1_2_n;
                T_B2_2 <= T_B2_2_n; T_A2_2 <= T_A2_2_n;
                st <= 4'd6;
            end
            4'd6: begin                             // registered T difference
                d1_0 <= T_B1_0 - T_A1_0;
                d1_1 <= T_B1_1 - T_A1_1;
                d1_2 <= T_B1_2 - T_A1_2;
                d2_1 <= T_B2_1 - T_A2_1;
                d2_2 <= T_B2_2 - T_A2_2;
                st   <= 4'd12;
            end
            4'd12: begin                            // registered sum with s2
                raw1_0 <= d1_0 + s2_0_se;
                raw1_1 <= d1_1 + s2_1_se;
                raw1_2 <= d1_2 + s2_2_se;
                raw2_1 <= d2_1;
                raw2_2 <= d2_2;
                st     <= 4'd13;
            end
            4'd13: begin                            // saturate + output
                s1_0 <= sat(raw1_0);
                s1_1 <= sat(raw1_1);
                s1_2 <= sat(raw1_2);
                s2_0 <= 25'sd0;             // section 0 is first order: B2 = A2 = 0
                s2_1 <= sat(raw2_1);
                s2_2 <= sat(raw2_2);
                k_out <= k_r;
                out_valid <= 1'b1;
                ovl <= |sat_hit;
                st <= 4'd0;
            end
            default: st <= 4'd0;
            endcase
        end
    end

endmodule

`default_nettype wire
~~~

## `rtl/mbd_out.v`

~~~verilog
// ============================================================================
//  mbd_out — AK4499EX MBD serializer, FIXED DUAL-MONO (STME=0)
//
//  Two mono chips, one per channel:
//    bus A (L): BCK_A + L1..L7   -> J4.5..12
//    bus B (R): BCK_R + R1..R7   -> J6.5..12
//  Each bus carries one 7-bit code per BCK period; the code changes on the falling
//  BCK edge (PHASE=0) and is held for the whole period, so the DAC latches it on
//  the rising edge with ~88.6 ns setup. BCK = clk/(2*HALF) = 5.6448 MHz.
//
//  There is no stereo DDR mode and no mode strap: if only one DAC is populated
//  (mono build), it uses bus A (L) and the right chip's bus/CSN stay unused.
//  The SPI byte is always MONO 0x20/0x21 for both chips (see spi_init.v).
//
//  Codes arrive from the modulator as a tagged stream (k_valid/k_ch/k_code):
//  the two SDM cores emit L,R,L,R at 2 codes per BCK period. The pair is consumed
//  atomically (L at PHASE, R at PHASE+3 = 3-cycle registered FIFO read latency);
//  a short FIFO at startup shifts the pair start, never swaps the channels.
//
//  Note: a final IOB register on BCK+data (REQ-IO-4) is intentionally NOT here.
//  It is only useful on the target board (pin-to-pin skew / IOB packing) and costs
//  ~2.5 % Fmax on the dock build; when added, BCK must be delayed by the same
//  register or the PHASE <-> pin phase mapping must be recomputed.
// ============================================================================
`default_nettype none

module mbd_out #(
    parameter integer HALF     = 10,
    parameter integer LRCK_BCK = 128,
    parameter integer PHASE    = 0
) (
    input  wire              clk,
    input  wire              rst,
    input  wire              k_valid,
    input  wire              k_ch,
    input  wire signed [7:0] k_code,
    output wire              k_ready,
    output reg               bck,
    output wire              bck_b,          // same waveform, separate pin for bus B
    output reg               lrck,
    output reg signed [6:0]  mbd,            // bus A: L
    output reg signed [6:0]  mbd_b,          // bus B: R
    output reg               ovf            // a code was refused (FIFO full) - sticky
);
    localparam integer FW   = 9;                       // 512 entries
    localparam integer PH_R2 = PHASE + 3;              // R after the 3-cycle read latency

    reg [7:0]  fifo [0:(1 << FW) - 1];
    reg [FW:0] wp, rp;
    wire       full  = ((wp - rp) == (1 << FW));
    assign k_ready = !full;
    wire [FW:0] cnt = wp - rp;

    reg [15:0] ph;
    wire       slot_end = (ph == (2 * HALF - 1));
    // free-running registered read of the FIFO tail: the RAM->output path
    // becomes RAM -> nx -> mbd (two registered hops); rp is stable inside a slot
    reg [FW-1:0] raddr;
    reg [7:0]    nx;
    reg          l_ok;                         // L was popped this period
    wire         pop_l = (ph == PHASE) && (cnt >= 2);
    wire         pop_r = (ph == PH_R2) && l_ok && (cnt >= 1);
    wire         pop   = pop_l | pop_r;
    reg [6:0]  bitc;

    always @(posedge clk) begin
        if (rst) begin
            wp <= {(FW + 1){1'b0}};
            rp <= {(FW + 1){1'b0}};
            raddr <= {FW{1'b0}};
            nx <= 8'd0;
            l_ok <= 1'b0;
            ovf <= 1'b0;
        end else begin
            if (k_valid) begin
                if (!full) begin
                    fifo[wp[FW - 1:0]] <= {k_ch, k_code[6:0]};
                    wp <= wp + 1'b1;
                end else begin
                    ovf <= 1'b1;              // the producer outran the serializer
                end
            end
            raddr <= rp[FW - 1:0];
            nx    <= fifo[raddr];
            if (ph == PHASE) l_ok <= pop_l;
            if (pop) rp <= rp + 1'b1;
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            ph <= 16'd0; bitc <= 7'd0; bck <= 1'b0; lrck <= 1'b0;
            mbd <= 7'sd0; mbd_b <= 7'sd0;
        end else begin
            ph  <= slot_end ? 16'd0 : ph + 16'd1;
            bck <= (ph >= HALF);
            if (pop_l) mbd   <= nx[6:0];       // bus A: L
            if (pop_r) mbd_b <= nx[6:0];       // bus B: R
            if (slot_end) begin
                if (bitc == (LRCK_BCK / 2 - 1)) begin
                    bitc <= 7'd0;
                    lrck <= ~lrck;
                end else begin
                    bitc <= bitc + 7'd1;
                end
            end
        end
    end

    assign bck_b = bck;                        // bus B clock: same register

endmodule

`default_nettype wire
~~~

## `rtl/spi_init.v`

~~~verilog
// ============================================================================
//  spi_init — AK4499EX 3-wire control master + power-up sequencer, FIXED DUAL-MONO
//
//  Two AK4499EX chips (STME=0, mono), one per channel, share PDN/CCLK/CDTI:
//    chip L (bus A, J4): CSN_A = J3.18 (E1)
//    chip R (bus B, J6): CSN_B = J5.5 (L5)
//  If only one DAC is populated, its CSN is used and the other frame set is
//  harmless (no chip on that CSN); there is no mode strap and no stereo mode.
//
//  Sequence per chip (AK4499EX datasheet, Register Map):
//    PDN low >=600 ns -> high, wait 10 ms        (shared, before both)
//    02H = 0x40  (DSEL[3:0]="0100")
//    01H = 0x00  (SC=0, measurement mode)
//    00H = 0x20  (OSR128, MONO: STME=0, VTSEL=0 = low MCLK threshold, MUTEN=0)
//    wait 100 us
//    00H = 0x21  (MUTEN=1)
//  Then the same 4 frames for the second chip. done after all 8.
//  (rev G: VTSEL may only change with STBY=1 + MCLK stopped + mute, DS note 19
//   -> kept 0; the +6 dB AK4191 volume is not in this path.)
//  Wire: CSN low for 16 bits (addr MSB first, then data), data set while CCLK
//  is low and latched by the DAC on the rising edge. CCLK = clk/(2*HP).
//
//  rev B (verifier, 2026-11-18), checked against AK4499EX datasheet (3-wire mode):
//   * st widened to 3 bits: rev A wrote 2'd4 -> 0 and re-ran the whole sequence
//     (PDN pulse + 4 writes) every ~2.3 ms forever;
//   * PDN low = PDN_LO clk (default 1129 = 10 us @112.896 MHz; datasheet tAPD >= 600 ns,
//     rev A gave 25 clk = 221 ns);
//   * CSN is held low HP clk after the last CCLK fall (tCSH >= 50 ns; rev A: 0 ns);
//   * ph widened to 8 bits (rev A: 4 bits, so HP > 8 hung in the first bit);
//   * CCLK must stay <= 5 MHz (tCCK >= 200 ns): use HP >= 12 at 112.896 MHz (HP=14 -> 4.03 MHz).
// ============================================================================
`default_nettype none

module spi_init #(
    parameter integer HP     = 14,           // CCLK half-period in clk cycles (14 -> 4.03 MHz @112.896)
    parameter integer PDN_LO = 1129,         // PDN low time, clk cycles (>= 600 ns)
    parameter integer PDN_HI = 250000        // wait after PDN high, clk cycles (2.2 ms @112.896)
) (
    input  wire clk,
    input  wire rst,
    output reg  pd_n,
    output reg  cs_n,                        // chip L (J3.18)
    output reg  cs_n_b,                      // chip R (J5.5)
    output reg  sclk,
    output reg  mosi,
    output reg  done
);
    function [15:0] cmdv;
        input [2:0] i;
        begin
            case (i)
                3'd0: cmdv = 16'h0240;       // 02H = 0x40
                3'd1: cmdv = 16'h0100;       // 01H = 0x00
                3'd2: cmdv = 16'h0020;       // 00H: OSR128, MONO (STME=0), VTSEL=0
                3'd3: cmdv = 16'h0021;       // 00H MUTEN=1
                default: cmdv = 16'h0000;
            endcase
        end
    endfunction

    localparam integer GAP     = 2*16*HP;     // gap between frames = one 2-byte frame time
    localparam integer GAP_MUTE = 11290;      // 100 us mute pause before the MUTEN write

    reg [2:0]  ci;
    reg [4:0]  bitc;
    reg [7:0]  ph;                           // rev B: was 4 bits -> wrapped for HP > 8 (HP=14 never finished a bit)
    reg [31:0] cnt;
    reg [2:0]  st;                           // rev B: 3 bits (state 4 = done)
    reg [15:0] sh;
    wire [2:0]  nidx   = (ci[1:0] == 2'd3) ? 3'd0 : ({1'b0, ci[1:0]} + 3'd1);
    wire [15:0] fcmd   = cmdv(3'd0);
    wire [15:0] nxcmd  = cmdv(nidx);
    wire        cs_sel = ci[2];              // A for ci 0..3, B for ci 4..7
    wire        ncs_sel = (ci >= 3'd3);      // next frame's chip (ci+1 == 4)
    wire        last   = (ci == 3'd7);

    always @(posedge clk) begin
        if (rst) begin
            st <= 3'd0; ci <= 3'd0; bitc <= 5'd0; ph <= 8'd0; cnt <= 32'd0;
            pd_n <= 1'b0; cs_n <= 1'b1; cs_n_b <= 1'b1; sclk <= 1'b0; mosi <= 1'b0;
            done <= 1'b0;
            sh <= 16'd0;
        end else begin
            case (st)
            3'd0: begin                                  // PDN low pulse
                pd_n <= 1'b0; cs_n <= 1'b1; cs_n_b <= 1'b1; sclk <= 1'b0;
                if (cnt == PDN_LO - 1) begin cnt <= 32'd0; pd_n <= 1'b1; st <= 3'd1; end
                else cnt <= cnt + 32'd1;
            end
            3'd1: begin                                  // PDN high, wait PDN_HI
                if (cnt == PDN_HI - 1) begin
                    cnt <= 32'd0; ci <= 3'd0; bitc <= 5'd0; ph <= 8'd0;
                    sh <= fcmd; cs_n <= 1'b0; cs_n_b <= 1'b1; mosi <= fcmd[15];
                    st <= 3'd2;
                end else cnt <= cnt + 32'd1;
            end
            3'd2: begin                                  // 16 bits, CSN of the selected chip low
                cs_n <= cs_sel; cs_n_b <= ~cs_sel;
                if (ph < HP - 1) begin
                    ph <= ph + 8'd1;
                    sclk <= 1'b0;
                end else if (ph == HP - 1) begin
                    ph <= ph + 8'd1;
                    sclk <= 1'b1;                        // DAC latches MSB.. on this edge
                end else if (ph < 2 * HP - 1) begin
                    ph <= ph + 8'd1;
                    sclk <= 1'b1;
                end else begin
                    ph <= 8'd0;
                    sclk <= 1'b0;
                    sh   <= {sh[14:0], 1'b0};
                    mosi <= sh[14];
                    if (bitc == 5'd15) begin
                        bitc <= 5'd0;                    // CSN stays low here (tCSH), raised in state 3
                        cnt  <= 32'd0;
                        st   <= 3'd3;
                    end else begin
                        bitc <= bitc + 5'd1;
                    end
                end
            end
            3'd3: begin                                  // CSN hold HP clk, then inter-command gap
                cs_n   <= (!cs_sel && (cnt < HP - 1)) ? 1'b0 : 1'b1;
                cs_n_b <= ( cs_sel && (cnt < HP - 1)) ? 1'b0 : 1'b1;
                sclk <= 1'b0;
                if (cnt == (((ci[1:0] == 2'd2) ? GAP_MUTE : GAP) - 1)) begin
                    cnt <= 32'd0;
                    if (last) begin
                        st <= 3'd4; done <= 1'b1;
                    end else begin
                        ci <= ci + 3'd1;
                        bitc <= 5'd0; ph <= 8'd0;
                        sh   <= nxcmd;
                        cs_n   <= ncs_sel;               // next chip's CSN (A low / B low)
                        cs_n_b <= ~ncs_sel;
                        mosi <= nxcmd[15];
                        st <= 3'd2;
                    end
                end else cnt <= cnt + 32'd1;
            end
            default: begin                               // done: idle high
                cs_n <= 1'b1; cs_n_b <= 1'b1; sclk <= 1'b0; pd_n <= 1'b1; done <= 1'b1;
            end
            endcase
        end
    end

endmodule

`default_nettype wire
~~~

## `rtl/fade_muten.v`

~~~verilog
// ============================================================================
//  fade_muten — output fade + AK4499EX MUTEN sequencer (rev H)
//
//  Both ramps are raised-cosine (fade_lut, 128 entries) instead of linear: the
//  envelope's first spectral sidelobe drops from ~-27 dB to ~-45 dB at the same
//  duration, which is what makes a loss/re-acquire click-free.
//
//  Asymmetric durations, because the two directions have different budgets:
//    OUT_TICKS = 88  (2.0 ms) - the fade must finish before the ~2.5 ms of valid
//                              audio still inside the pipeline runs out; longer
//                              would mean holding a frozen sample for too long.
//    IN_TICKS  = 441 (10 ms)  - nothing bounds the attack except time-to-sound;
//                              2 ms on loud material is itself a click.
//
//  MUTEN policy (rev G, kept): the pin is only released after gain has reached 0
//  AND FLUSH_TICKS have passed, so the zeros are already on the DAC pins. The pin
//  stays high while the fade runs, and a stream that returns during FLUSH goes
//  straight back to FADEIN without toggling MUTEN.
//
//  The caller (dac_top) must HOLD the last valid sample pair while stream_ok is
//  low. Otherwise the ramp would multiply zeros and this block would only act as
//  a timer; the audio would stop with a step at the interpolator input.
//
//  Timings are in fs ticks (one per output sample), not clocks, so they are
//  independent of the ratio of clk25 to fs_out.
// ============================================================================
`default_nettype none

module fade_muten #(
    parameter [17:0] GAIN_NOM       = 18'd105513,  // 0.805 in Q1.17 (AK4499EX 0 dBr, Note 8)
    parameter integer OUT_TICKS     = 88,          // 2.0 ms at 44.1 kHz
    parameter integer IN_TICKS      = 441,         // 10 ms
    parameter integer FLUSH_TICKS   = 128,         // 2.9 ms: zeros reach the pins
    parameter integer MUTE_MIN_TICKS = 8           // 181 us (DS p.35 needs >= 100 us)
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        tick,          // 1 clk pulse per output sample
    input  wire        stream_ok,     // input path healthy (asrc_feeder)
    input  wire        spi_done,      // AK4499EX init finished
    input  wire        kill,          // critical fault (fault_agg): mute NOW, no fade
    output reg  [17:0] gain,          // Q1.17, registered
    output reg         muten,         // 1 = DAC output enabled
    output wire [2:0]  state          // debug: FSM state
);
    // ceil(65536 / N) so the phase can always reach 65535
    localparam integer STEP_OUT = (65536 + OUT_TICKS - 1) / OUT_TICKS;
    localparam integer STEP_IN  = (65536 + IN_TICKS  - 1) / IN_TICKS;

    localparam [2:0] M_MUTED = 3'd0, M_UNMUTE = 3'd1, M_FADEIN = 3'd2,
                     M_IDLE  = 3'd3, M_FADEOUT = 3'd4, M_FLUSH = 3'd5;

    reg  [15:0] gph;                  // 0 = silent, 65535 = nominal
    reg  [2:0]  mst;
    reg  [15:0] hold_cnt;
    reg         up_req, dn_req;

    wire [6:0]  gidx  = gph[15:9];
    wire [17:0] lut_g;

    fade_lut lut (.i(gidx), .g(lut_g));

    wire gain_zero = (gph == 16'd0);
    wire gain_nom  = (gph == 16'd65535);

    // gain is registered: the LUT mux tree stays out of dt_chain's multiplier path
    always @(posedge clk) begin
        if (rst)       gain <= 18'd0;
        else if (kill) gain <= 18'd0;        // immediate: the data is already invalid
        else           gain <= lut_g;
    end

    always @(posedge clk) begin
        if (rst || kill) begin
            mst      <= M_MUTED;
            hold_cnt <= 16'd0;
            muten    <= 1'b0;
            up_req   <= 1'b0;
            dn_req   <= 1'b0;
        end else begin
            up_req <= 1'b0;
            dn_req <= 1'b0;
            case (mst)
            M_MUTED: begin
                muten <= 1'b0;
                if (spi_done && stream_ok && hold_cnt >= MUTE_MIN_TICKS[15:0]) begin
                    hold_cnt <= 16'd0;
                    mst      <= M_UNMUTE;
                end else if (tick && hold_cnt != 16'hFFFF) begin
                    hold_cnt <= hold_cnt + 16'd1;
                end
            end
            M_UNMUTE: begin
                muten <= 1'b1;
                if (tick) begin
                    if (hold_cnt >= 16'd8) begin
                        hold_cnt <= 16'd0;
                        mst      <= M_FADEIN;
                    end else begin
                        hold_cnt <= hold_cnt + 16'd1;
                    end
                end
            end
            M_FADEIN: begin
                muten  <= 1'b1;
                up_req <= 1'b1;
                if (!stream_ok)   mst <= M_FADEOUT;
                else if (gain_nom) mst <= M_IDLE;
            end
            M_IDLE: begin
                muten <= 1'b1;
                if (!stream_ok) mst <= M_FADEOUT;
            end
            M_FADEOUT: begin
                muten  <= 1'b1;                 // stay open while the fade runs
                dn_req <= 1'b1;
                if (stream_ok) begin
                    mst <= M_FADEIN;            // came back mid-fade: ramp up again
                end else if (gain_zero) begin
                    hold_cnt <= 16'd0;
                    mst      <= M_FLUSH;
                end
            end
            M_FLUSH: begin                      // gain = 0, MUTEN still high, pipeline drains
                muten <= 1'b1;
                if (stream_ok) begin
                    mst <= M_FADEIN;            // data is already zero: no MUTEN toggle
                end else if (tick) begin
                    if (hold_cnt >= FLUSH_TICKS[15:0]) begin
                        muten    <= 1'b0;
                        hold_cnt <= 16'd0;
                        mst      <= M_MUTED;
                    end else begin
                        hold_cnt <= hold_cnt + 16'd1;
                    end
                end
            end
            default: mst <= M_MUTED;
            endcase
        end
    end

    // ramp integrator: exactly one step per output tick
    always @(posedge clk) begin
        if (rst || kill) begin
            gph <= 16'd0;
        end else if (tick) begin
            if (up_req) begin
                gph <= (gph > 16'd65535 - STEP_IN[15:0]) ? 16'd65535 : gph + STEP_IN[15:0];
            end else if (dn_req) begin
                gph <= (gph < STEP_OUT[15:0]) ? 16'd0 : gph - STEP_OUT[15:0];
            end
        end
    end

    assign state = mst;

endmodule

`default_nettype wire
~~~

## `rtl/fade_lut.v`

~~~verilog
// generated by gen_fade_lut.py - do not edit by hand
// raised cosine s(u) = (1-cos(pi*u))/2 in Q1.17, 128 entries, end value = GAIN_NOM
`default_nettype none

module fade_lut (input wire [6:0] i, output reg [17:0] g);
    always @(*) begin
        case (i)
            7'd0: g = 18'd0;
            7'd1: g = 18'd16;
            7'd2: g = 18'd65;
            7'd3: g = 18'd145;
            7'd4: g = 18'd258;
            7'd5: g = 18'd403;
            7'd6: g = 18'd580;
            7'd7: g = 18'd789;
            7'd8: g = 18'd1030;
            7'd9: g = 18'd1302;
            7'd10: g = 18'd1606;
            7'd11: g = 18'd1941;
            7'd12: g = 18'd2307;
            7'd13: g = 18'd2704;
            7'd14: g = 18'd3132;
            7'd15: g = 18'd3590;
            7'd16: g = 18'd4079;
            7'd17: g = 18'd4596;
            7'd18: g = 18'd5144;
            7'd19: g = 18'd5721;
            7'd20: g = 18'd6326;
            7'd21: g = 18'd6960;
            7'd22: g = 18'd7621;
            7'd23: g = 18'd8311;
            7'd24: g = 18'd9027;
            7'd25: g = 18'd9771;
            7'd26: g = 18'd10541;
            7'd27: g = 18'd11336;
            7'd28: g = 18'd12157;
            7'd29: g = 18'd13003;
            7'd30: g = 18'd13873;
            7'd31: g = 18'd14766;
            7'd32: g = 18'd15683;
            7'd33: g = 18'd16623;
            7'd34: g = 18'd17585;
            7'd35: g = 18'd18568;
            7'd36: g = 18'd19573;
            7'd37: g = 18'd20597;
            7'd38: g = 18'd21642;
            7'd39: g = 18'd22705;
            7'd40: g = 18'd23787;
            7'd41: g = 18'd24886;
            7'd42: g = 18'd26002;
            7'd43: g = 18'd27135;
            7'd44: g = 18'd28284;
            7'd45: g = 18'd29447;
            7'd46: g = 18'd30625;
            7'd47: g = 18'd31816;
            7'd48: g = 18'd33020;
            7'd49: g = 18'd34237;
            7'd50: g = 18'd35464;
            7'd51: g = 18'd36702;
            7'd52: g = 18'd37950;
            7'd53: g = 18'd39207;
            7'd54: g = 18'd40472;
            7'd55: g = 18'd41745;
            7'd56: g = 18'd43025;
            7'd57: g = 18'd44310;
            7'd58: g = 18'd45601;
            7'd59: g = 18'd46896;
            7'd60: g = 18'd48195;
            7'd61: g = 18'd49496;
            7'd62: g = 18'd50799;
            7'd63: g = 18'd52104;
            7'd64: g = 18'd53409;
            7'd65: g = 18'd54714;
            7'd66: g = 18'd56017;
            7'd67: g = 18'd57318;
            7'd68: g = 18'd58617;
            7'd69: g = 18'd59912;
            7'd70: g = 18'd61203;
            7'd71: g = 18'd62488;
            7'd72: g = 18'd63768;
            7'd73: g = 18'd65041;
            7'd74: g = 18'd66306;
            7'd75: g = 18'd67563;
            7'd76: g = 18'd68811;
            7'd77: g = 18'd70049;
            7'd78: g = 18'd71276;
            7'd79: g = 18'd72493;
            7'd80: g = 18'd73697;
            7'd81: g = 18'd74888;
            7'd82: g = 18'd76066;
            7'd83: g = 18'd77229;
            7'd84: g = 18'd78378;
            7'd85: g = 18'd79511;
            7'd86: g = 18'd80627;
            7'd87: g = 18'd81726;
            7'd88: g = 18'd82808;
            7'd89: g = 18'd83871;
            7'd90: g = 18'd84916;
            7'd91: g = 18'd85940;
            7'd92: g = 18'd86945;
            7'd93: g = 18'd87928;
            7'd94: g = 18'd88890;
            7'd95: g = 18'd89830;
            7'd96: g = 18'd90747;
            7'd97: g = 18'd91640;
            7'd98: g = 18'd92510;
            7'd99: g = 18'd93356;
            7'd100: g = 18'd94177;
            7'd101: g = 18'd94972;
            7'd102: g = 18'd95742;
            7'd103: g = 18'd96486;
            7'd104: g = 18'd97202;
            7'd105: g = 18'd97892;
            7'd106: g = 18'd98553;
            7'd107: g = 18'd99187;
            7'd108: g = 18'd99792;
            7'd109: g = 18'd100369;
            7'd110: g = 18'd100917;
            7'd111: g = 18'd101434;
            7'd112: g = 18'd101923;
            7'd113: g = 18'd102381;
            7'd114: g = 18'd102809;
            7'd115: g = 18'd103206;
            7'd116: g = 18'd103572;
            7'd117: g = 18'd103907;
            7'd118: g = 18'd104211;
            7'd119: g = 18'd104483;
            7'd120: g = 18'd104724;
            7'd121: g = 18'd104933;
            7'd122: g = 18'd105110;
            7'd123: g = 18'd105255;
            7'd124: g = 18'd105368;
            7'd125: g = 18'd105448;
            7'd126: g = 18'd105497;
            7'd127: g = 18'd105513;
            default: g = 18'd105513;
        endcase
    end
endmodule

`default_nettype wire
~~~

## `rtl/fault_agg.v`

~~~verilog
// ============================================================================
//  fault_agg — one place that decides what a fault MEANS (rev H)
//
//  Until now each block flagged its own error and only the input side was aggregated
//  (asrc_feeder.ok_raw). Internal faults had no path to the mute at all: the MBD FIFO
//  could drop codes silently (k_ready was never connected), the interpolator FIFO
//  could refuse a write, and modulator overload was invisible. This block closes that
//  and splits faults into two policies:
//
//    CRITICAL -> kill: mute NOW, no fade. The damaged data is already downstream of the
//      detection point (ring overwrite, dropped MBD code, clamped modulator state), so
//      a 2 ms fade would play it out. A short click is the lesser evil; the DAC is
//      re-armed through the normal M_MUTED -> UNMUTE -> FADEIN path.
//      Sources: core_ovf (dense ring overwritten), dt_ovf (interp FIFO overflow),
//      mbd_ovf (serializer FIFO overflow), sdm_sat (leaky bucket over SAT_LIMIT).
//
//    WARN -> level only, audio keeps playing. Transient events that are legal during
//      re-acquisition: core_udf (window not legal -> that tick is 0), core_late (a tick
//      arrived while a window was still being computed), rx_ovf (one input word lost),
//      slot_err (short I2S slot). Muting on these is what caused the old "sticky flag"
//      failure, so they are recorded, not acted upon. (rev T33: mon_err went away with
//      the PCM5102A monitor branch - the release is MBD-only.)
//
//  src[] is sticky and cleared on a new acquisition (rising edge of servo run), i.e. it
//  answers "what went wrong since the last lock". kill itself is held KILL_HOLD ticks
//  after the last critical event so a burst cannot chatter the DAC.
// ============================================================================
`default_nettype none

module fault_agg #(
    parameter integer KILL_HOLD = 4410,   // 100 ms at 44.1 kHz
    parameter integer WARN_HOLD = 4410,   // 100 ms: level stays at 1 after a warn event
    parameter [7:0]   SAT_LIMIT = 8'd8,   // clamps accumulated in the leaky bucket
    parameter integer SAT_DECAY = 1024    // one bucket step drained per N ticks (~23 ms)
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        tick,          // fs tick
    input  wire        run,           // servo run (rising edge = new acquisition)
    // input-side status (from asrc_feeder via dbg_status)
    input  wire        core_udf,
    input  wire        core_ovf,
    input  wire        core_late,
    input  wire        rx_ovf,
    input  wire        slot_err,
    // output-side / datapath status
    input  wire        dt_ovf,        // interp FIFO write refused
    input  wire        mbd_ovf,       // MBD serializer FIFO write refused
    input  wire        sdm_sat,       // 1-clk pulse per clamped modulator state
    output reg         kill,          // 1 = mute now
    output reg  [1:0]  level,         // 0 ok, 1 warning, 2 critical
    output reg  [7:0]  src            // sticky: {sdm_sat,mbd_ovf,dt_ovf,slot_err,
                                      //          rx_ovf,core_late,core_ovf,core_udf}
);
    reg        run_q;
    reg [15:0] hold;
    reg [11:0] warn_hold;
    reg [7:0]  sat_cnt;
    reg [9:0]  decay;
    wire [7:0] flags = {sdm_sat, mbd_ovf, dt_ovf, slot_err,
                        rx_ovf, core_late, core_ovf, core_udf};
    wire       sat_over = (sat_cnt >= SAT_LIMIT);
    wire       warn     = core_udf | core_late | rx_ovf | slot_err;

    always @(posedge clk) begin
        if (rst) begin
            run_q   <= 1'b0;
            hold    <= 16'd0;
            warn_hold <= 12'd0;
            sat_cnt <= 8'd0;
            decay   <= 10'd0;
            kill    <= 1'b0;
            level   <= 2'd0;
            src     <= 8'd0;
        end else begin
            run_q <= run;

            // leaky bucket: clamping events accumulate, drain slowly
            if (sdm_sat) begin
                sat_cnt <= (sat_cnt == 8'hFF) ? sat_cnt : sat_cnt + 8'd1;
            end else if (tick) begin
                if (decay == SAT_DECAY[9:0] - 10'd1) begin
                    decay   <= 10'd0;
                    sat_cnt <= (sat_cnt == 8'd0) ? 8'd0 : sat_cnt - 8'd1;
                end else begin
                    decay <= decay + 10'd1;
                end
            end

            // hold the mute for KILL_HOLD ticks after the last critical event
            if (core_ovf | dt_ovf | mbd_ovf | sat_over) hold <= KILL_HOLD[15:0];
            else if (tick && hold != 16'd0)             hold <= hold - 16'd1;

            kill  <= core_ovf | dt_ovf | mbd_ovf | sat_over | (hold != 16'd0);
            level <= (core_ovf | dt_ovf | mbd_ovf | sat_over | (hold != 16'd0)) ? 2'd2 :
                     (warn | (warn_hold != 12'd0)) ? 2'd1 : 2'd0;

            // a warning is visible for WARN_HOLD ticks, so a 1-clock event is not missed
            // by a slow monitor (the LA taps sample at 10..100 MHz, 1 clk = 8.9 ns)
            if (warn)                        warn_hold <= WARN_HOLD[11:0];
            else if (tick && warn_hold != 12'd0) warn_hold <= warn_hold - 12'd1;

            // history since the last acquisition
            if (run && !run_q) src <= 8'd0;
            else               src <= src | flags;
        end
    end

endmodule

`default_nettype wire
~~~

## `rtl/asrc/asrc_feeder.v`

~~~verilog
// ============================================================================
//  asrc_feeder — final stereo path input stage                 rev B (verifier)
//
//  External I2S -> asrc_rx_i2s (rev B) -> asrc_core_t (tick mode) + asrc_servo (rev B)
//  -> one L/R pair per fs tick.
//
//  stream_ok (REGISTERED, it feeds the fade logic and the data mux in dac_top):
//    ok_raw = run & locked & (geared | !USE_GEARED) & !timeout & rate_ok & fs_ok
//             & !udf & !ovf & !late & !rx_ovf & !slot_err
//    falls on the clock after ok_raw falls; rises only after ok_raw has been 1 for UP_TICKS
//    fs ticks (hysteresis).
//  fs_ok : DPC (16/P*2^40) within [DPC_MIN, DPC_MAX]  -> fs_in 32.8..200 kHz (rev 3 core
//          has no pre-decimation; 96 kHz must stay muted).
//  rx_ovf: a received word arrived while the cascade was not ready (word lost) - sticky,
//          cleared on the next servo preset (rising edge of run).
//
//  rev B vs rev A: stream_ok was combinational (DPC -> R0 -> rate_ok -> stream_ok ->
//  dac_top mux -> dt_chain DSP, 13 levels, Fmax 75.9 MHz); no fs range, no lost-word
//  detection, no late/slot_err, no hysteresis.
// ============================================================================
`default_nettype none

module asrc_feeder #(
    parameter integer USE_GEARED = 0,            // open at lock; gear switch runs in the background
    parameter integer UP_TICKS   = 441,          // 10 ms of continuous ok before opening
    parameter [35:0]  DPC_MIN    = 36'd4900000000,   // ~32.8 kHz
    parameter [35:0]  DPC_MAX    = 36'd32000000000,  // ~200 kHz (covers 176.4/192)
    // servo parameters (hardware defaults; a tb may shorten them)
    parameter integer LOCK_N     = 2205,
    parameter integer GEAR_N     = 88200,
    parameter integer ACQ_LOG2   = 9,
    parameter integer AA         = 0             // 1 = anti-aliasing: two windows + HB255 88.2->44.1
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               tick,             // fs tick (1 clk pulse)
    input  wire               bck_i,            // I2S input pins
    input  wire               lrck_i,
    input  wire               din_i,
    output wire signed [25:0] out_l,
    output wire signed [25:0] out_r,
    output wire               out_valid,
    output reg                stream_ok,
    output wire               dbg_locked,
    output wire               dbg_timeout,
    output wire               dbg_frame,
    output wire               dbg_slow,          // diagnostic: measured fs < ~46 kHz
    output wire        [15:0] dbg_status         // {ok_raw,run,locked,geared,timeout,rate_ok,
                                                 //  fs_ok,udf,ovf,late,rx_ovf,slot_err,4'b0}
);
    wire               drst;       // local datapath reset on a mode change
    reg                wdt;        // 1-clk watchdog reset pulse
    // ---------------- receiver ----------------
    wire signed [25:0] smp;
    wire               sv, sch, frame, slot_err;
    wire [39:0]        ts;
    asrc_rx_i2s rx(.clk(clk), .rst(drst), .bck_i(bck_i), .lrck_i(lrck_i), .din_i(din_i),
        .sample(smp), .sample_valid(sv), .sample_ch(sch), .frame(frame), .ts(ts),
        .slot_err(slot_err));

    wire               in_ready;   // chain readiness (declared early for the handshake)
    // ---------------- 2:1 decimating front-end for fs > ~125 kHz ----------------
    wire               d2b_valid, d2b_ch;
    wire signed [25:0] d2b_data;
    asrc_dec2 dec2(.clk(clk), .rst(drst), .in_valid(sv), .in_data(smp), .in_ch(sch),
        .out_valid(d2b_valid), .out_data(d2b_data), .out_ch(d2b_ch), .out_ready(in_ready));

    // rev H7f: a 16-bit modular interval is enough (frame period < 65536 clk at any
    // supported fs: 2560 clk at 44.1k, ~588 at 192k). The 40-bit subtract+compare was
    // the second worst path (rx/ts -> fhi/flo CE, 7.95 ns).
    reg  [15:0] ts_prev16;
    reg  [5:0]  fhi, flo;
    reg         dmode;          // 1 = decimate by 4 (176.4/192k family)
    reg         frame2;
    always @(posedge clk) begin
        if (rst) begin
            ts_prev16 <= 16'd0; fhi <= 6'd0; flo <= 6'd0; dmode <= 1'b0;
        end else begin
            if (frame) begin
                ts_prev16 <= ts[15:0];
                if ((ts[15:0] - ts_prev16) < 16'd900) begin
                    if (fhi != 6'd63) fhi <= fhi + 6'd1; flo <= 6'd0;
                end else if ((ts[15:0] - ts_prev16) > 16'd1000) begin
                    if (flo != 6'd63) flo <= flo + 6'd1; fhi <= 6'd0;
                end else begin fhi <= 6'd0; flo <= 6'd0; end
                if (fhi == 6'd63) dmode <= 1'b1;
                if (flo == 6'd63) dmode <= 1'b0;
            end
        end
    end
    wire               mx_valid = dmode ? d2b_valid : sv;
    wire signed [25:0] mx_data  = dmode ? d2b_data  : smp;
    wire               mx_ch    = dmode ? d2b_ch    : sch;
    wire               mx_frame = dmode ? frame2    : frame;

    // the decimated frame must be aligned to the data actually entering the core:
    // count accepted dec2 words, pulse on every completed L/R pair
    reg         tr_half;
    always @(posedge clk) begin
        frame2 <= 1'b0;
        if (rst) begin
            tr_half <= 1'b0;
        end else if (d2b_valid && in_ready) begin
            tr_half <= ~tr_half;
            if (tr_half) frame2 <= 1'b1;
        end
    end

    // a mode change invalidates the servo phase/rate estimate AND the ring write
    // counter origin: restart the datapath locally so both start aligned
    reg         dmode_q;
    reg  [2:0]  mrq;
    always @(posedge clk) begin
        if (rst) begin
            dmode_q <= 1'b0; mrq <= 3'd0;
        end else begin
            dmode_q <= dmode;
            if (dmode != dmode_q) mrq <= 3'd7;
            else if (mrq != 3'd0) mrq <= mrq - 3'd1;
        end
    end
    assign drst = rst | (mrq != 3'd0) | wdt;
    wire               mx_frame_s = mx_frame;

    // ---------------- servo ----------------
    wire        win_go, run, locked, geared, rate_ok, timeout;
    wire [15:0] n_s;
    wire [23:0] mu_s;
    wire [15:0] n2_s;
    wire [23:0] mu2_s;
    wire [35:0] dpc;
    wire signed [55:0] e_s, R_s;
    asrc_servo #(.LOCK_N(LOCK_N), .GEAR_N(GEAR_N), .ACQ_LOG2(ACQ_LOG2)) servo(
        .clk(clk), .rst(drst), .frame(mx_frame_s), .tick(tick),
        .win_go(win_go), .n_o(n_s), .mu_o(mu_s), .n2_o(n2_s), .mu2_o(mu2_s), .run(run), .locked(locked),
        .geared(geared), .rate_ok(rate_ok), .timeout(timeout), .e_o(e_s), .R_o(R_s),
        .dpc_o(dpc));

    // ---------------- core ----------------
    wire signed [25:0] yl_c, yr_c, yl2_c, yr2_c;
    wire               yv_c, yv2_c, udf, ovf, late;
    wire signed [15:0] slack_l;
    wire [7:0]         udf_n, ovf_n;
    wire               dbg_dense;
    asrc_core_t #(.TWO_WIN(AA)) core(.clk(clk), .rst(drst),
        .in_valid(mx_valid), .in_data(mx_data), .in_ch(mx_ch), .in_ready(in_ready),
        .tick(tick), .win_go(win_go), .n_i(n_s), .mu_i(mu_s), .n2_i(n2_s), .mu2_i(mu2_s),
        .err_clr(1'b0), .en(run),
        .out_l(yl_c), .out_r(yr_c), .out_valid(yv_c),
        .out_l2(yl2_c), .out_r2(yr2_c), .out_valid2(yv2_c),
        .udf(udf), .ovf(ovf), .late(late),
        .slack_l(slack_l), .udf_n(udf_n), .ovf_n(ovf_n), .dbg_dense(dbg_dense));

    // ---------------- AA: 88.2 kHz stream -> HB255 -> 44.1 kHz pairs ----------------
    // Per tick the core presents two pairs (window1 on out_l/out_r, window2 on
    // out_l2/out_r2). They are fed to the halfband in the per-channel order w1, w2
    // (4 clocks), so every 2nd sample of a channel triggers one job: one 44.1 kHz
    // result per channel per tick. The L/R results are paired and presented at the
    // next tick (alignment with the tick latch in dac_top is preserved).
    wire signed [25:0] hb_in_data;
    wire               hb_in_valid, hb_in_ch;
    wire signed [25:0] hb_out_data;
    wire               hb_out_valid, hb_out_ch, hb_err;
    reg  signed [25:0] q0, q1, q2, q3;
    reg  [1:0]         ph;
    reg                feed;
    reg  signed [25:0] pair_l, pair_r;
    reg                pair_v;
    reg  signed [25:0] hold_l, hold_r;
    reg                hold_ok;

    generate if (AA) begin : g_aa
        asrc_hb255 hb(.clk(clk), .rst(drst),
            .in_valid(hb_in_valid), .in_ch(hb_in_ch), .in_data(hb_in_data),
            .out_valid(hb_out_valid), .out_ch(hb_out_ch), .out_data(hb_out_data), .err(hb_err));
    end else begin : g_noaa
        assign hb_out_valid = 1'b0;
        assign hb_out_ch    = 1'b0;
        assign hb_out_data  = 26'sd0;
        assign hb_err       = 1'b0;
    end endgenerate

    assign hb_in_valid = feed;
    assign hb_in_ch    = (ph >= 2'd2);
    assign hb_in_data  = (ph == 2'd0) ? q0 : (ph == 2'd1) ? q1 : (ph == 2'd2) ? q2 : q3;

    always @(posedge clk) begin
        if (drst) begin
            ph <= 2'd0; feed <= 1'b0; pair_v <= 1'b0; hold_ok <= 1'b0;
            q0 <= 26'sd0; q1 <= 26'sd0; q2 <= 26'sd0; q3 <= 26'sd0;
            pair_l <= 26'sd0; pair_r <= 26'sd0; hold_l <= 26'sd0; hold_r <= 26'sd0;
        end else begin
            // rev P4a: the core updates out_l/out_l2/out_valid ON the tick edge, so a
            // consumer sampling at that same edge still sees the PREVIOUS window and a
            // 'tick && yv_c' condition can never be true (out_valid is a 1-clk pulse one
            // clock AFTER the tick). Capture on yv_c alone: out_valid and the four data
            // registers change together, so this is the window the core just presented.
            if (yv_c) begin                          // two pairs of the completed window
                q0 <= yl_c; q1 <= yl2_c; q2 <= yr_c; q3 <= yr2_c;
                ph <= 2'd0; feed <= 1'b1;
            end else if (feed) begin
                if (ph == 2'd3) feed <= 1'b0;
                else ph <= ph + 2'd1;
            end
            if (hb_out_valid) begin
                if (!hb_out_ch) pair_l <= hb_out_data;
                else begin pair_r <= hb_out_data; pair_v <= 1'b1; end
            end
            if (tick) begin                          // present the pair from the previous tick
                hold_l <= pair_l; hold_r <= pair_r; hold_ok <= pair_v;
                pair_v <= 1'b0;
            end
        end
    end

    assign out_l      = AA ? hold_l : yl_c;
    assign out_r      = AA ? hold_r : yr_c;
    assign out_valid  = AA ? hold_ok : yv_c;

    // ---------------- supervision (all registered) ----------------
    reg        fs_ok, rx_ovf, run_q, ok_raw;
    reg [15:0] upcnt;
    reg [24:0] badc;
    // a single sticky fault would mute forever: self-reset after 200 ms of
    // ok_raw=0 while the servo runs on a live stream
    always @(posedge clk) begin
        if (rst) begin
            badc <= 25'd0; wdt <= 1'b0;
        end else if (!ok_raw && run && !timeout) begin
            if (badc >= 25'd22579200) begin wdt <= 1'b1; badc <= 25'd0; end
            else begin wdt <= 1'b0; badc <= badc + 25'd1; end
        end else begin
            badc <= 25'd0; wdt <= 1'b0;
        end
    end
    always @(posedge clk) begin
        if (rst) begin
            fs_ok <= 1'b0; rx_ovf <= 1'b0; run_q <= 1'b0; ok_raw <= 1'b0;
            upcnt <= 16'd0; stream_ok <= 1'b0;
        end else begin
            run_q  <= run;
            fs_ok  <= (dpc >= DPC_MIN) && (dpc <= DPC_MAX);
            if (run && !run_q)       rx_ovf <= 1'b0;           // cleared on every preset
            else if (!dmode && sv && !in_ready) rx_ovf <= 1'b1;  // bypass word lost
            ok_raw <= run & locked & (geared | (USE_GEARED == 0)) & !timeout & rate_ok & fs_ok
                      & !udf & !ovf & !late & !rx_ovf & !slot_err;
            if (!ok_raw) begin
                stream_ok <= 1'b0; upcnt <= 16'd0;
            end else if (!stream_ok && tick) begin
                if (upcnt >= UP_TICKS[15:0] - 16'd1) stream_ok <= 1'b1;
                upcnt <= upcnt + 16'd1;
            end
        end
    end

    assign dbg_locked  = locked;
    assign dbg_timeout = timeout;
    assign dbg_frame   = frame;
    assign dbg_slow    = (dpc > 36'd7100000000);   // 44.1k: 6.87e9, 48k: 7.47e9
    assign dbg_status  = {ok_raw, run, locked, geared, timeout, rate_ok, fs_ok,
                          udf, ovf, late, rx_ovf, slot_err, {1'b0, 1'b0, 1'b0, dmode}};

endmodule

`default_nettype wire
~~~

## `rtl/asrc/asrc_rx_i2s.v`

~~~verilog
// ============================================================================
//  asrc_rx_i2s — I2S (Philips) slave receiver, oversampled in the 112.896 MHz domain
//                                                       rev B (verifier, 2026-11-19)
//
//  BCK, LRCK, DIN pass the SAME 3-stage synchroniser, so their relative timing is kept.
//  Stage [0] is the newest sample. BCK rising edge = bck_s[1] & ~bck_s[2] (newer 1,
//  older 0). On every BCK rise LRCK and DIN are taken from the same stage [1]:
//    lr != lr_prev (LRCK seen at the previous rise)  -> this rise is bit 0 of a new slot
//                                                        (Philips 1-bit delay: dummy bit)
//    bits 1..24                                       -> data MSB first
//    at bit 24                                        -> sample_valid, sample_ch = lr
//  The slot length does not matter (>= 25 BCK per slot: 32/24 both fine), so the
//  window is always aligned to the LRCK edge of the slot the data belongs to.
//
//  frame / ts: one pulse per stereo pair, on the cycle the R sample completes (the
//  pair is then complete and can be pushed into the cascade). ts = tcnt at that cycle.
//  A pair is reported only if its L slot was received completely after reset; the first
//  BCK rise after reset only learns LRCK (start mid-slot -> no false boundary).
//  slot_err (sticky): a slot ended before 25 BCK.
//  Requirements: BCK high/low >= 3 clk (real: ~18 clk at 3.07 MHz); DIN/LRCK change on
//  the BCK falling edge (I2S standard).
//
//  rev B vs Kilo WIP: the WIP "bck_rise = bck_s[3] & ~bck_s[2]" was the FALLING edge
//  (bit [3] is the oldest), the 32-rise counter was free-running between LRCK edges, and
//  the WIP tb drove BCK = clk/2 with DIN changing on the rising edge (not a valid regime
//  for an oversampling receiver).
// ============================================================================
`default_nettype none

module asrc_rx_i2s (
    input  wire               clk,
    input  wire               rst,
    input  wire               bck_i,
    input  wire               lrck_i,
    input  wire               din_i,
    output reg  signed [25:0] sample,
    output reg                sample_valid,
    output reg                sample_ch,      // 0 = L, 1 = R
    output reg                frame,          // pair complete (after R)
    output reg  [39:0]        ts,
    output reg                slot_err
);
    reg [2:0] bck_s, lrck_s, din_s;
    always @(posedge clk) begin
        if (rst) begin
            bck_s <= 3'd0; lrck_s <= 3'd0; din_s <= 3'd0;
        end else begin
            bck_s  <= {bck_s[1:0],  bck_i};
            lrck_s <= {lrck_s[1:0], lrck_i};
            din_s  <= {din_s[1:0],  din_i};
        end
    end
    wire rise = bck_s[1] & ~bck_s[2];
    wire lr   = lrck_s[1];
    wire dat  = din_s[1];

    reg [39:0] tcnt;
    reg [5:0]  bitc;
    reg        lr_prev, synced, got_l, seen;
    reg [23:0] sh;

    always @(posedge clk) begin
        if (rst) begin
            tcnt <= 40'd0; bitc <= 6'd63; lr_prev <= 1'b0; synced <= 1'b0; got_l <= 1'b0; seen <= 1'b0;
            sh <= 24'd0; sample <= 26'sd0; sample_valid <= 1'b0; sample_ch <= 1'b0;
            frame <= 1'b0; ts <= 40'd0; slot_err <= 1'b0;
        end else begin
            tcnt <= tcnt + 40'd1;
            sample_valid <= 1'b0;
            frame <= 1'b0;
            if (rise) begin
                lr_prev <= lr;
                seen    <= 1'b1;
                if (!seen) begin
                    // first rise after reset: only learn LRCK (we may be mid-slot)
                end else if (lr != lr_prev) begin                     // bit 0 (dummy) of a new slot
                    if (synced && bitc < 6'd15) slot_err <= 1'b1;   // < 15 data bits = error
                    // short slot (16..23 bit words, e.g. 16-bit I2S = 32 BCK/frame):
                    // the word was not emitted at bit 24 -> emit now, left-justified
                    if (synced && bitc >= 6'd15 && bitc < 6'd24) begin
                        case (bitc)
                            6'd15: sample <= {sh[14:0], 9'd0, 2'b00};
                            6'd16: sample <= {sh[15:0], 8'd0, 2'b00};
                            6'd17: sample <= {sh[16:0], 7'd0, 2'b00};
                            6'd18: sample <= {sh[17:0], 6'd0, 2'b00};
                            6'd19: sample <= {sh[18:0], 5'd0, 2'b00};
                            6'd20: sample <= {sh[19:0], 4'd0, 2'b00};
                            6'd21: sample <= {sh[20:0], 3'd0, 2'b00};
                            6'd22: sample <= {sh[21:0], 2'd0, 2'b00};
                            default: sample <= {sh[22:0], 1'b0, 2'b00};
                        endcase
                        sample_valid <= 1'b1;
                        sample_ch    <= ~lr;                    // slot that just ended
                        if (lr) got_l <= 1'b1;                  // ended L -> got L
                        else if (got_l) begin
                            frame <= 1'b1;
                            ts    <= tcnt;
                            got_l <= 1'b0;
                        end
                    end
                    synced <= 1'b1;
                    bitc   <= 6'd0;
                    if (!lr) got_l <= 1'b0;                  // new L slot: pair restarts
                end else if (bitc != 6'd63) begin
                    if (bitc <= 6'd23) sh <= {sh[22:0], dat};
                    bitc <= bitc + 6'd1;
                    if (bitc == 6'd23 && synced) begin       // 24th data bit just shifted in
                        sample       <= {sh[22:0], dat, 2'b00};
                        sample_valid <= 1'b1;
                        sample_ch    <= lr;
                        if (!lr) got_l <= 1'b1;
                        else if (got_l) begin
                            frame <= 1'b1;
                            ts    <= tcnt;
                            got_l <= 1'b0;
                        end
                    end
                end
            end
        end
    end

endmodule

`default_nettype wire
~~~

## `rtl/asrc/asrc_dec2.v`

~~~verilog
//  asrc_dec2 — stereo 2:1 halfband decimator, RAM-based (hb3s pattern) — rev D (§6.1)
//  43-tap halfband (11 folded pairs + centre), Kaiser A=150 dB, fc=fs/4:
//  alias band (fs/2-20 kHz .. fs/2) -142.8 dB at both 192k and 176.4k, passband
//  0..20 kHz flat to 1e-6 dB; DC gain exactly 1 (2*sum(c) + centre = 2^26, T11/T12).
//  Why the change (rev C was 63 taps / 18-bit coefficients): the limit was coefficient
//  resolution (~88 dB), not length. The multiplier is 27x18, so the coefficient is Q1.26
//  on the 27-bit side and the 26-bit sample is split on the 18-bit side exactly as in
//  asrc_hb3s (s = s[26:9]*512 + s[8:0]) - the product is then exact. 11 folded MACs at
//  2 issue clocks each instead of 16 at one.
//  History: 2 banks x 64 x 26 in one BSRAM (1 write port, 1 registered read port).
//  Folded sequential MAC: 12 coefficient steps (~8 clk each) -> ~100 clk per output.
//  Emits every 2nd input word per channel, with an out_ready valid/hold handshake.
`default_nettype none

module asrc_dec2 (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    input  wire signed [25:0] in_data,
    input  wire               in_ch,
    output reg                out_valid,
    output reg  signed [25:0] out_data,
    output reg                out_ch,
    input  wire               out_ready
);
    // pair coefficients c[j] = h[2j] = h[42-2j], j = 0..10; s = 21 is the centre (Q1.26)
    // (the ROM instance is below, after the declarations it needs)

    // ---------------- history RAM (SDPB) ----------------
    reg  signed [25:0] mem [0:127];
    reg  signed [25:0] rdq;
    reg         [6:0]  raddr;
    always @(posedge clk) rdq <= mem[raddr];

    reg  [5:0] wp0, wp1;
    reg        ph0, ph1;
    reg  [6:0] cnt0, cnt1;
    reg        pend0, pend1;
    reg  [5:0] base0, base1;

    // ---------------- folded MAC state / datapath (declared before use) ----------------
    localparam [3:0] S_IDLE = 4'd0, S_RA = 4'd1, S_RB = 4'd2, S_SUM = 4'd3,
                     S_ADD = 4'd4, S_P0 = 4'd5, S_P1 = 4'd6, S_DR = 4'd7,
                     S_RND = 4'd8, S_EMIT = 4'd9;

    reg  [3:0]  st;
    reg  [5:0]  s;
    reg         ch_m;
    reg  [5:0]  base_m;
    reg  signed [57:0] acc;
    reg  signed [26:0] a_r, s_r;         // sums of two 26-bit samples
    reg  signed [26:0] c_r;              // Q1.26 coefficient (27-bit side of the DSP)
    reg  signed [26:0] opa;
    reg  signed [17:0] opb;              // sample split (18-bit side)
    reg  signed [44:0] prod;
    reg         v1, h1, v2, h2;
    reg  [1:0]  dr;

    wire signed [17:0] s_lo = {9'b0, s_r[8:0]};
    wire signed [17:0] s_hi = s_r[26:9];
    wire signed [57:0] term = h2 ? {{4{prod[44]}}, prod, 9'b0} : {{13{prod[44]}}, prod};

    wire [5:0] addrA = base_m - s;              // x[base - s]      (s = 2j)
    wire [5:0] addrB = base_m + s + 6'd22;      // x[base - (42-s)] (mod 64: 64-42 = 22)
    wire signed [26:0] xs = a_r + rdq;

    // coefficient ROM (combinational case, registered into c_r before the multiply)
    wire signed [26:0] coef_v;
    dec2_coef rom (.s(s), .c(coef_v));

    wire signed [57:0] ysum = (acc + 58'sd33554432) >>> 26;
    wire signed [25:0] ysat = (ysum > 58'sd33554431) ? 26'sd33554431 :
                              (ysum < -58'sd33554432) ? -26'sd33554432 : ysum[25:0];

    wire take0 = (st == S_IDLE) && pend0;
    wire take1 = (st == S_IDLE) && !pend0 && pend1;


    always @(posedge clk) begin
        if (rst) begin
            wp0 <= 6'd0; wp1 <= 6'd0; ph0 <= 1'b0; ph1 <= 1'b0;
            cnt0 <= 7'd0; cnt1 <= 7'd0; pend0 <= 1'b0; pend1 <= 1'b0;
            base0 <= 6'd0; base1 <= 6'd0;
        end else begin
            if (in_valid) begin
                if (in_ch) begin
                    mem[{1'b1, wp1}] <= in_data;
                    wp1 <= wp1 + 6'd1;
                    if (ph1 && cnt1 >= 7'd43) begin pend1 <= 1'b1; base1 <= wp1; end
                    ph1 <= ~ph1;
                    if (cnt1 != 7'd64) cnt1 <= cnt1 + 7'd1;
                end else begin
                    mem[{1'b0, wp0}] <= in_data;
                    wp0 <= wp0 + 6'd1;
                    if (ph0 && cnt0 >= 7'd43) begin pend0 <= 1'b1; base0 <= wp0; end
                    ph0 <= ~ph0;
                    if (cnt0 != 7'd64) cnt0 <= cnt0 + 7'd1;
                end
            end
            if (take0) pend0 <= 1'b0;
            if (take1) pend1 <= 1'b0;
        end
    end

    // ---------------- MAC FSM ----------------
    always @(posedge clk) begin
        if (rst) begin
            st <= S_IDLE; s <= 6'd0; ch_m <= 1'b0; base_m <= 6'd0;
            acc <= 58'sd0; a_r <= 27'sd0; s_r <= 27'sd0; c_r <= 27'sd0;
            opa <= 27'sd0; opb <= 18'sd0; prod <= 45'sd0;
            v1 <= 1'b0; h1 <= 1'b0; v2 <= 1'b0; h2 <= 1'b0; dr <= 2'd0;
            raddr <= 7'd0;
            out_valid <= 1'b0; out_data <= 26'sd0; out_ch <= 1'b0;
        end else begin
            out_valid <= 1'b0;

            // MAC tail: issue -> product -> accumulate, one term per clock
            prod <= opa * opb;
            v2   <= v1;
            h2   <= h1;
            if (v2) acc <= acc + term;
            v1   <= 1'b0;

            case (st)
            S_IDLE: begin
                if (pend0) begin
                    ch_m <= 1'b0; base_m <= base0; acc <= 58'sd0; s <= 6'd0; st <= S_RA;
                end else if (pend1) begin
                    ch_m <= 1'b1; base_m <= base1; acc <= 58'sd0; s <= 6'd0; st <= S_RA;
                end
            end
            // rev C (verifier 2026-11-21): the RAM read is registered (rdq = mem[raddr of
            // the previous clock]), so mem[A] is valid in S_SUM, not in S_RB.
            S_RA: begin raddr <= {ch_m, addrA}; st <= S_RB; end
            S_RB: begin                             // A in flight; issue B (not for centre)
                if (s != 6'd21) raddr <= {ch_m, addrB};
                st <= S_SUM;
            end
            S_SUM: begin                            // rdq = mem[A] = x[base - s]
                a_r <= rdq;
                c_r <= coef_v;
                st  <= S_ADD;
            end
            S_ADD: begin                            // rdq = mem[B] = x[base - 42 + s]
                if (s == 6'd21) s_r <= a_r;          // centre tap
                else            s_r <= xs;           // x[base-s] + x[base-42+s]
                st <= S_P0;
            end
            S_P0: begin opa <= c_r; opb <= s_lo; v1 <= 1'b1; h1 <= 1'b0; st <= S_P1; end
            S_P1: begin
                opa <= c_r; opb <= s_hi; v1 <= 1'b1; h1 <= 1'b1;
                if (s == 6'd21) begin dr <= 2'd0; st <= S_DR; end        // centre done
                else if (s == 6'd20) begin s <= 6'd21; st <= S_RA; end   // -> centre tap
                else begin s <= s + 6'd2; st <= S_RA; end                // 0,2,..,20
            end
            S_DR: begin
                if (dr == 2'd1) st <= S_RND;
                dr <= dr + 2'd1;
            end
            S_RND: begin
                out_data <= ysat; out_ch <= ch_m; st <= S_EMIT;
            end
            S_EMIT: begin
                if (out_ready) begin
                    out_valid <= 1'b1;              // 1-clk transfer pulse
                    st <= S_IDLE;
                end
            end
            default: st <= S_IDLE;
            endcase
        end
    end
endmodule

`default_nettype wire
~~~

## `rtl/asrc/dec2_coef.v`

~~~verilog
// generated by gen_dec2_coef.py - do not edit by hand
// 43-tap 2:1 halfband, Kaiser A=150 dB, Q1.26 (27-bit multiplier side).
// stored pairs c[j] = h[2j] = h[L-1-2j], j = 0..10; centre (index 21) is
// chosen so that 2*sum(c) + centre = 2^26 (DC gain exactly 1, T11/T12).
// alias band: 192k -142.8 dB, 176.4k -142.8 dB
`default_nettype none

module dec2_coef (
    input  wire [5:0]         s,
    output reg  signed [26:0] c
);
    always @(*) begin
        case (s)
            6'd0: c = 27'sd2;   // pair 0
            6'd2: c = -27'sd229;   // pair 1
            6'd4: c = 27'sd2662;   // pair 2
            6'd6: c = -27'sd15956;   // pair 3
            6'd8: c = 27'sd65711;   // pair 4
            6'd10: c = -27'sd209773;   // pair 5
            6'd12: c = 27'sd556280;   // pair 6
            6'd14: c = -27'sd1290603;   // pair 7
            6'd16: c = 27'sd2770955;   // pair 8
            6'd18: c = -27'sd6101341;   // pair 9
            6'd20: c = 27'sd20999509;   // pair 10
            6'd21: c = 27'sd33554430;   // centre 0.5, DC forced
            default: c = 27'sd0;
        endcase
    end
endmodule

`default_nettype wire
~~~

## `rtl/asrc/asrc_servo.v`

~~~verilog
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
~~~

## `rtl/asrc/asrc_core_t.v`

~~~verilog
// ============================================================================
//  asrc_core_t — stereo ASRC core, tick mode (verifier, 2026-11-19)
//
//  x16 cascade (4 x asrc_hb3s, L/R interleaved) -> dense ring 2 x 128 in ONE RAM
//  (1 write port, 1 synchronous read port) -> window d[n-2..n+3] read in 6 clk per
//  channel -> ONE shared asrc_lag (L then R) -> result held -> presented at the NEXT tick.
//
//  win_go/n_i/mu_i come from asrc_servo (window of the current tick).
//  legal_c = (W_c - 1) - (n + 3) >= 0, 16-bit modular (W_c, n wrap freely).
//  udf (sticky): a window was requested while not legal (output 0 for that tick).
//  ovf (sticky): a dense write would overwrite d[n-2] of the current window (128 deep).
//  late (sticky): a tick arrived before the previous window was finished.
//  udf/ovf/late clear on err_clr and on the rising edge of en (every servo preset);
//  the ovf check is active only while en (during re-acquisition no window is read).
//  DSP: 4 (cascade stages) + 1 (Lagrange) = 5.
// ============================================================================
`default_nettype none

module asrc_core_t #(
    parameter integer TWO_WIN = 0          // 1 = AA mode: also compute the window at n2/mu2
) (
    input  wire               clk,
    input  wire               rst,
    // input pairs (L then R) from the receiver
    input  wire               in_valid,
    input  wire signed [25:0] in_data,
    input  wire               in_ch,
    output wire               in_ready,
    // timing / phase
    input  wire               tick,
    input  wire               win_go,
    input  wire        [15:0] n_i,
    input  wire        [23:0] mu_i,
    input  wire        [15:0] n2_i,          // second window (AA), from the servo
    input  wire        [23:0] mu2_i,
    input  wire               err_clr,
    input  wire               en,            // servo 'run': windows valid; rising edge clears flags
    // output
    output reg  signed [25:0] out_l,
    output reg  signed [25:0] out_r,
    output reg                out_valid,
    output reg  signed [25:0] out_l2,        // second window (TWO_WIN=1): 88.2 kHz stream
    output reg  signed [25:0] out_r2,
    output reg                out_valid2,
    output reg                udf,
    output reg                ovf,
    output reg                late,
    output reg  signed [15:0] slack_l,       // telemetry: (W-1)-(n+3) at the last window
    output reg         [7:0]  udf_n,         // telemetry: saturating event counters (never cleared
    output reg         [7:0]  ovf_n,         //            except by rst)
    output wire               dbg_dense
);
    localparam integer DEPTH = 128;

    // ---------------- x16 cascade ----------------
    wire               v0, r0, v1, r1, v2, r2, v3, r3;
    wire signed [25:0] y0, y1, y2, y3;
    wire               c0, c1, c2, c3;
    wire [5:0] ca1; wire signed [26:0] cd1;
    wire [3:0] ca2; wire signed [26:0] cd2;
    wire [2:0] ca3; wire signed [26:0] cd3;
    wire [2:0] ca4; wire signed [26:0] cd4;
    asrc_coef_1 c1r(.addr(ca1), .data(cd1));
    asrc_coef_2 c2r(.addr(ca2), .data(cd2));
    asrc_coef_3 c3r(.addr(ca3), .data(cd3));
    asrc_coef_4 c4r(.addr(ca4), .data(cd4));
    asrc_hb3s #(.L(100), .AW(6)) s0(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data),
        .in_ch(in_ch), .in_ready(in_ready), .out_valid(v0), .out_ch(c0), .out_data(y0),
        .out_ready(r0), .caddr(ca1), .coef(cd1));
    asrc_hb3s #(.L(18), .AW(4))  s1(.clk(clk), .rst(rst), .in_valid(v0), .in_data(y0),
        .in_ch(c0), .in_ready(r0), .out_valid(v1), .out_ch(c1), .out_data(y1),
        .out_ready(r1), .caddr(ca2), .coef(cd2));
    asrc_hb3s #(.L(14), .AW(3))  s2(.clk(clk), .rst(rst), .in_valid(v1), .in_data(y1),
        .in_ch(c1), .in_ready(r1), .out_valid(v2), .out_ch(c2), .out_data(y2),
        .out_ready(r2), .caddr(ca3), .coef(cd3));
    asrc_hb3s #(.L(14), .AW(3))  s3(.clk(clk), .rst(rst), .in_valid(v2), .in_data(y2),
        .in_ch(c2), .in_ready(r2), .out_valid(v3), .out_ch(c3), .out_data(y3),
        .out_ready(r3), .caddr(ca4), .coef(cd4));
    assign r3 = 1'b1;
    assign dbg_dense = v3;

    // ---------------- dense ring: 2 x 128 x 26, 1W + 1R (sync) ----------------
    reg signed [25:0] ring [0:2*DEPTH-1];
    reg signed [25:0] rdq;
    reg        [7:0]  raddr;
    reg        [15:0] W0, W1;
    reg        [15:0] n_r;
    reg               have_n;
    always @(posedge clk) rdq <= ring[raddr];
    always @(posedge clk) if (v3) ring[{c3, (c3 ? W1[6:0] : W0[6:0])}] <= y3;

    // overwrite check: writing index W would clobber d[W-128]; needed: d[n-2] and newer
    wire [15:0] wc   = c3 ? W1 : W0;
    wire [15:0] ochk = wc - n_r - 16'd126;               // >= 0  <=>  W-128 >= n-2
    always @(posedge clk) begin
        if (rst) begin W0 <= 16'd0; W1 <= 16'd0; end
        else if (v3) begin if (c3) W1 <= W1 + 16'd1; else W0 <= W0 + 16'd1; end
    end

    // ---------------- window read + shared Lagrange ----------------
    localparam [3:0] S_IDLE = 4'd0, S_RD = 4'd1, S_STL = 4'd2, S_WL = 4'd3, S_STR = 4'd4,
                     S_WR = 4'd5, S_DONE = 4'd6,
                     S_RD2 = 4'd7, S_STL2 = 4'd8, S_WL2 = 4'd9, S_STR2 = 4'd10,
                     S_WR2 = 4'd11, S_DONE2 = 4'd12;
    reg  [3:0]        st;
    reg  [3:0]        ri;                 // read issue index 0..11 (6 L then 6 R)
    reg  [3:0]        wi, wi2;            // window index: issue -> raddr (+1) -> rdq (+2)
    reg               wv, wv2;
    reg  signed [25:0] wl [0:5];
    reg  signed [25:0] wr [0:5];
    reg  [23:0]       mu_r;
    reg  [15:0]       n2_r;               // AA second window
    reg  [23:0]       mu2_r;
    reg  signed [25:0] yl2_h, yr2_h;
    reg               res2_ok;
    reg               lst, lch;
    wire              ldone;
    wire signed [25:0] ly;
    reg  signed [25:0] yl_h, yr_h;
    reg               res_ok;             // result of the last window ready
    reg               legal_r;
    reg               en_q;

    wire [3:0]  ri_r = ri - 4'd6;                     // R-bank word index (ri 6..11 -> 0..5)
    wire [2:0]  widx = (ri >= 4'd6) ? ri_r[2:0] : ri[2:0];
    wire [6:0]  wadr = n_r[6:0] - 7'd2 + {4'd0, widx};
    wire [6:0]  wadr2 = n2_r[6:0] - 7'd2 + {4'd0, widx};
    wire [15:0] sl_n = W0 - n_i - 16'd4;
    wire [15:0] sr_n = W1 - n_i - 16'd4;
    wire [15:0] sl_n2 = W0 - n2_i - 16'd4;
    wire [15:0] sr_n2 = W1 - n2_i - 16'd4;

    asrc_lag lag(.clk(clk), .rst(rst), .start(lst),
        .d0(lch ? wr[0] : wl[0]), .d1(lch ? wr[1] : wl[1]), .d2(lch ? wr[2] : wl[2]),
        .d3(lch ? wr[3] : wl[3]), .d4(lch ? wr[4] : wl[4]), .d5(lch ? wr[5] : wl[5]),
        .mu(mu_r), .y(ly), .done(ldone));

    integer i;
    always @(posedge clk) begin
        if (rst) begin
            st <= S_IDLE; ri <= 4'd0; wi <= 4'd0; wv <= 1'b0; wi2 <= 4'd0; wv2 <= 1'b0; raddr <= 8'd0;
            mu_r <= 24'd0; lst <= 1'b0; lch <= 1'b0; n_r <= 16'd0; have_n <= 1'b0;
            yl_h <= 26'sd0; yr_h <= 26'sd0; res_ok <= 1'b0; legal_r <= 1'b0;
            yl2_h <= 26'sd0; yr2_h <= 26'sd0; res2_ok <= 1'b0; n2_r <= 16'd0; mu2_r <= 24'd0;
            out_l <= 26'sd0; out_r <= 26'sd0; out_valid <= 1'b0;
            out_l2 <= 26'sd0; out_r2 <= 26'sd0; out_valid2 <= 1'b0;
            udf <= 1'b0; ovf <= 1'b0; late <= 1'b0; slack_l <= 16'sd0;
            udf_n <= 8'd0; ovf_n <= 8'd0; en_q <= 1'b0;
            for (i = 0; i < 6; i = i + 1) begin wl[i] <= 26'sd0; wr[i] <= 26'sd0; end
        end else begin
            lst <= 1'b0;
            out_valid <= 1'b0;
            out_valid2 <= 1'b0;
            en_q <= en;
            if (err_clr || (en && !en_q)) begin udf <= 1'b0; ovf <= 1'b0; late <= 1'b0; end
            if (!en) have_n <= 1'b0;

            // present the previous window's result at the tick
            if (tick) begin
                if (res_ok) begin
                    out_l <= yl_h; out_r <= yr_h; out_valid <= 1'b1; res_ok <= 1'b0;
                end else if (st != S_IDLE)
                    late <= 1'b1;
                if (TWO_WIN) begin
                    if (res2_ok) begin
                        out_l2 <= yl2_h; out_r2 <= yr2_h; out_valid2 <= 1'b1; res2_ok <= 1'b0;
                    end else if (st != S_IDLE)
                        late <= 1'b1;
                end
            end

            if (v3 && en && have_n && !ochk[15]) begin
                ovf <= 1'b1; if (ovf_n != 8'hFF) ovf_n <= ovf_n + 8'd1;
            end

            // raddr is registered at issue (+1), rdq one clk later (+2): capture with wv2/wi2
            wv  <= 1'b0;
            wv2 <= wv; wi2 <= wi;
            if (wv2) begin
                if (wi2 < 4'd6) wl[wi2[2:0]] <= rdq; else wr[wi2 - 4'd6] <= rdq;
            end

            case (st)
            S_IDLE: if (win_go && en) begin
                n_r <= n_i; have_n <= 1'b1; mu_r <= mu_i;
                n2_r <= n2_i; mu2_r <= mu2_i;
                slack_l <= sl_n;
                if (sl_n[15] || sr_n[15] || (TWO_WIN && (sl_n2[15] || sr_n2[15]))) begin
                    udf <= 1'b1; yl_h <= 26'sd0; yr_h <= 26'sd0;
                    yl2_h <= 26'sd0; yr2_h <= 26'sd0; res_ok <= 1'b1; res2_ok <= 1'b1;
                    if (udf_n != 8'hFF) udf_n <= udf_n + 8'd1;
                end else begin
                    ri <= 4'd0; st <= S_RD;
                end
            end
            S_RD: begin                                       // 12 reads: L d[n-2..n+3], R same
                raddr <= {ri >= 4'd6, wadr};
                wi <= ri; wv <= 1'b1;
                if (ri == 4'd11) st <= S_STL;
                ri <= ri + 4'd1;
            end
            S_STL: if (!wv && !wv2) begin lch <= 1'b0; lst <= 1'b1; st <= S_WL; end   // last R word landed
            S_WL:  if (ldone) begin yl_h <= ly; lch <= 1'b1; st <= S_STR; end
            S_STR: begin lst <= 1'b1; st <= S_WR; end
            S_WR:  if (ldone) begin yr_h <= ly; st <= S_DONE; end
            S_DONE: begin
                res_ok <= 1'b1;
                if (TWO_WIN) begin mu_r <= mu2_r; ri <= 4'd0; st <= S_RD2; end
                else st <= S_IDLE;
            end
            S_RD2: begin                                      // AA: 12 reads at n2_r
                raddr <= {ri >= 4'd6, wadr2};
                wi <= ri; wv <= 1'b1;
                if (ri == 4'd11) st <= S_STL2;
                ri <= ri + 4'd1;
            end
            S_STL2: if (!wv && !wv2) begin lch <= 1'b0; lst <= 1'b1; st <= S_WL2; end
            S_WL2:  if (ldone) begin yl2_h <= ly; lch <= 1'b1; st <= S_STR2; end
            S_STR2: begin lst <= 1'b1; st <= S_WR2; end
            S_WR2:  if (ldone) begin yr2_h <= ly; st <= S_DONE2; end
            S_DONE2: begin res2_ok <= 1'b1; st <= S_IDLE; end
            default: st <= S_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire
~~~

## `rtl/asrc/asrc_hb3s.v`

~~~verilog
// ============================================================================
//  asrc_hb3 — ASRC halfband x2 stage rev 3a: history in RAM (circular), one MAC.
//
//  Same function and ports as asrc_hb rev B (tb_asrc_hb / golden apply unchanged):
//    hist[j] = mem[(wp-1-j) mod L], hist[L-1-j] = mem[(wp+j) mod L], wp = next write
//    even = (sum_j c[j]*(hist[j] + hist[L-1-j]) + 2^25) >>> 26     (gain 1.0)
//    odd  = hist[K-1] = mem[(wp-K) mod L],  K = L/2
//  MAC: c*s = c*{9'b0,s[8:0]} + (c*s[26:9] << 9), ONE 27x18 multiplier (operand mux),
//  4 clk / folded MAC -> 1 + 4K + 2 clk per input sample (+ L clk clear after rst).
//
//  RAM is a plain simple-dual-port: ONE write port (st 0 / clear), ONE synchronous
//  read port (raddr muxed by state, rdq registered) -> maps onto BSRAM (SDPB).
//
//  rev 3a (verifier, 2026-11-19), vs Kilo rev 3 WIP (FAIL ~50 %):
//   M1  c_r was 26 bit: the 27-bit coefficient (max 0.318*2^27 = 42.7e6 > 2^25) was
//       truncated -> every even output wrong (all ~1700 numeric errors were even);
//   M2  c_r * s[26:9]: a part-select is UNSIGNED in Verilog -> unsigned product; now
//       through a signed 18-bit wire s_hi;
//   M3  prod_hi was cut to [37:0] (a 27x18 product needs 45 bit);
//   M4  RAM not cleared: the first L outputs read X (sim) / stale data (hw); rev B and
//       the model start from a zero history -> clear sweep after rst (L clocks, normal
//       write port, no reset loop);
//   M5  odd output was a combinational read mem[addrO] -> prevents BSRAM inference;
//       now all reads through the single registered port;
//   M6  prod_lo / prod_hi were two multiplier expressions (2 DSP); now one, operand mux.
//
//  rev 3b (verifier, 2026-11-19) — timing (rev 3a core Fmax 80.3 MHz, all worst paths:
//  BSRAM DO -> s_n adder -> m_b mux -> DSP (combinational) -> acc_n -> satv -> ev_sat):
//   * every stage registered: s_r (pre-add) | opb (operand) | prod (DSP output reg) |
//     acc (accumulate) | rnd_r (round+shift) | ev_sat (saturate);
//   * per folded MAC 5 clk issue: RA, RB, SUM, P0 (low partial), P1 (high partial);
//     product/accumulate run in a 2-stage tail that overlaps the next MAC's reads;
//   * after the last MAC: DRAIN (2 clk) -> RND -> SAT -> EV/OD.
//   Per input: 1 + 5K + 5 clk (ST1: 256).  Bit-exact with rev 3a / rev B.
// ============================================================================
`default_nettype none

module asrc_hb3s #(
    parameter integer L  = 100,          // history length = 2*K
    parameter integer AW = 6             // coefficient ROM address width
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    input  wire signed [25:0] in_data,
    output wire               in_ready,
    output wire               out_valid,
    output wire signed [25:0] out_data,
    input  wire               out_ready,
    output wire [AW-1:0]      caddr,
    input  wire signed [26:0] coef,
    input  wire               in_ch,
    output wire               out_ch
);
    localparam integer K    = L / 2;
    localparam integer AWL  = (L > 64) ? 7 : (L > 32) ? 6 : (L > 16) ? 5 : 4;
    localparam signed [25:0] SMAX = 26'sd33554431;
    localparam signed [25:0] SMIN = -26'sd33554432;

    localparam [3:0] S_IDLE = 4'd0, S_RA = 4'd1, S_RB = 4'd2, S_SUM = 4'd3, S_P0 = 4'd4,
                     S_P1 = 4'd5, S_DR = 4'd6, S_RND = 4'd7, S_SAT = 4'd8, S_EV = 4'd9,
                     S_OD = 4'd10, S_CLR = 4'd11;

    reg signed [25:0] mem [0:(2<<AWL)-1];      // two banks, each 2^AWL deep
    reg               ch_r, clr_b;
    reg signed [25:0] rdq;               // registered read data (BSRAM output)
    reg [AWL-1:0]     wp0, wp1;          // per-channel next write position
    reg [AWL-1:0]     clr_wp;             // zero-fill counter
    wire [AWL-1:0]    wp = ch_r ? wp1 : wp0;
    reg [AWL-1:0]     j;                 // folded MAC index
    reg [3:0]         st;
    reg [1:0]         dr;                // drain counter
    reg signed [25:0] a_r;
    reg signed [26:0] c_r, s_r;
    reg signed [26:0] opa;               // DSP A (coef)
    reg signed [17:0] opb;               // DSP B (low / high part of s)
    reg               v1, h1, v2, h2;    // tail valid / high-part tags
    reg signed [44:0] prod;              // DSP output register
    reg signed [53:0] acc;               // |acc| <= ~1.3*FS*2^26 < 2^52
    reg signed [53:0] rnd_r;
    reg signed [25:0] ev_sat;

    // ---- circular addresses ----
    wire [AWL:0]   ia    = {1'b0, wp} - {1'b0, j} - 1'b1;          // wp-1-j
    wire [AWL:0]   ib    = {1'b0, wp} + {1'b0, j};                 // wp+j
    wire [AWL:0]   io    = {1'b0, wp} + (L - K);                   // wp-K = wp+K (mod L)
    wire [AWL-1:0] addrA = ia[AWL] ? (ia + L) : ia[AWL-1:0];
    wire [AWL-1:0] addrB = (ib >= L) ? (ib - L) : ib[AWL-1:0];
    wire [AWL-1:0] addrO = (io >= L) ? (io - L) : io[AWL-1:0];

    // ---- single read port ----
    wire [AWL-1:0] raddr = (st == S_RA) ? addrA : (st == S_RB) ? addrB : addrO;
    always @(posedge clk) rdq <= mem[{ch_r, raddr}];

    // ---- single write port ----
    wire           we    = ((st == S_IDLE) && in_valid) || (st == S_CLR);
    wire signed [25:0] wd = (st == S_CLR) ? 26'sd0 : in_data;
    always @(posedge clk) if (we) mem[{(st == S_CLR) ? clr_b : in_ch, (st == S_CLR) ? clr_wp : ((st == S_IDLE) ? (in_ch ? wp1 : wp0) : wp)}] <= wd;

    assign in_ready  = (st == S_IDLE);
    assign caddr     = j[AW-1:0];
    assign out_valid = (st == S_EV) || (st == S_OD);
    assign out_ch    = ch_r;
    assign out_data  = (st == S_EV) ? ev_sat : rdq;          // rdq = mem[addrO] after the MACs

    // ---- tail: product and accumulate (registered) ----
    wire signed [17:0] s_lo  = {9'b0, s_r[8:0]};
    wire signed [17:0] s_hi  = s_r[26:9];
    wire signed [53:0] acc_n = acc + (h2 ? ({{9{prod[44]}}, prod} <<< 9) : {{9{prod[44]}}, prod});

    always @(posedge clk) begin
        if (rst) begin
            st <= S_CLR; wp0 <= {AWL{1'b0}}; wp1 <= {AWL{1'b0}}; clr_wp <= {AWL{1'b0}}; j <= {AWL{1'b0}}; dr <= 2'd0;
            ch_r <= 1'b0; clr_b <= 1'b0;
            a_r <= 26'sd0; c_r <= 27'sd0; s_r <= 27'sd0; opa <= 27'sd0; opb <= 18'sd0;
            v1 <= 1'b0; h1 <= 1'b0; v2 <= 1'b0; h2 <= 1'b0; prod <= 45'sd0;
            acc <= 54'sd0; rnd_r <= 54'sd0; ev_sat <= 26'sd0;
        end else begin
            // tail (always running)
            v1   <= 1'b0;
            prod <= opa * opb;
            v2   <= v1; h2 <= h1;
            if (v2) acc <= acc_n;

            case (st)
            S_CLR: begin
                if (clr_wp == L - 1) begin
                    clr_wp <= {AWL{1'b0}};
                    if (clr_b) st <= S_IDLE; else clr_b <= 1'b1;
                end else clr_wp <= clr_wp + 1'b1;
            end
            S_IDLE: if (in_valid) begin
                ch_r <= in_ch;
                if (in_ch) wp1 <= (wp1 == L - 1) ? {AWL{1'b0}} : wp1 + 1'b1;
                else       wp0 <= (wp0 == L - 1) ? {AWL{1'b0}} : wp0 + 1'b1;
                j   <= {AWL{1'b0}};
                acc <= 54'sd0;
                st  <= S_RA;
            end
            S_RA:  st <= S_RB;                                   // raddr = A
            S_RB:  begin a_r <= rdq; c_r <= coef; st <= S_SUM; end   // raddr = B, rdq = A
            S_SUM: begin s_r <= a_r + rdq; st <= S_P0; end      // rdq = B
            S_P0:  begin opa <= c_r; opb <= s_lo; v1 <= 1'b1; h1 <= 1'b0; st <= S_P1; end
            S_P1:  begin
                opa <= c_r; opb <= s_hi; v1 <= 1'b1; h1 <= 1'b1;
                if (j == K - 1) begin dr <= 2'd0; st <= S_DR; end
                else begin j <= j + 1'b1; st <= S_RA; end
            end
            S_DR:  begin                                         // let the last partials reach acc
                if (dr == 2'd2) st <= S_RND;
                dr <= dr + 2'd1;
            end
            S_RND: begin rnd_r <= (acc + 54'sd33554432) >>> 26; st <= S_SAT; end
            S_SAT: begin
                ev_sat <= (rnd_r > 54'sd33554431)  ? SMAX :
                          (rnd_r < -54'sd33554432) ? SMIN : rnd_r[25:0];
                st <= S_EV;
            end
            S_EV: if (out_ready) st <= S_OD;
            S_OD: if (out_ready) st <= S_IDLE;
            default: st <= S_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire
~~~

## `rtl/asrc/asrc_lag.v`

~~~verilog
// ============================================================================
//  asrc_lag — 6-tap 5th-order Lagrange interpolator (Horner on mu)      rev C
//
//  Function identical to rev B (bit-exact with asrc_model.lagrange()):
//    F_m = (sum_k f[m][k]*d[k] + 2^21) >>> 22            (f: Q2.22 ROM, m,k = 0..5)
//    r = F_5;  for m = 4..0:  r = ((r*mu) >>> 24) + F_m;  y = sat26(r)
//
//  rev C (verifier, 2026-11-19) — resources/timing, vs rev B (3 x MULT27X36 +
//  MULT12X12 = 6.5 DSP, Fmax 58 MHz: ROM addr m*6+k -> ROM -> 26x26 -> adder -> r in ONE clk):
//   * ONE 27x18 multiplier (1 MULTALU27X18 / DSP), every product as two partials:
//       F phase : c * d = c*{10'b0,d[7:0]} + (c*d[25:8] << 8)      (A = coef, 24 bit used)
//       H phase : mu * r = mu*{6'b0,r[11:0]} + (mu*r[29:12] << 12) (A = {3'b0,mu})
//   * fully pipelined: issue -> operand regs -> product reg -> accumulate (3 stages),
//     F phase streams 72 partials back-to-back; ROM address is a counter (no m*6+k);
//   * r is 30 bit: |r| <= sum|F_m| <= 8.18*FS = 2^28.03 (rigorous, mu < 1) -> exact;
//     F_m stored 28 bit (|F_m| <= 2.67*FS).
//   Latency: start -> done = 72 + 3 (F) + 5 x 5 (H) + 2 ~ 103 clk.
//  rev C1 (verifier, 2026-11-19) — timing: two more register cuts, bit-exact with rev C:
//   * F: the row sum is registered (fsum_r) and rounded/written to Fm one clk later;
//   * H: mu*r is registered (hsum_r) and r = (hsum_r >>> 24) + F_m one clk later
//     (uses the spare Horner micro-step).  Latency 103 clk.
// ============================================================================
`default_nettype none

module asrc_lag (
    input  wire               clk,
    input  wire               rst,
    input  wire               start,
    input  wire signed [25:0] d0, d1, d2, d3, d4, d5,
    input  wire        [23:0] mu,
    output reg  signed [25:0] y,
    output reg                done
);
    localparam signed [29:0] YMAX = 30'sd33554431;
    localparam signed [29:0] YMIN = -30'sd33554432;

    // ---------------- control ----------------
    localparam [1:0] S_IDLE = 2'd0, S_F = 2'd1, S_H = 2'd2, S_END = 2'd3;
    reg [1:0]  st;
    reg [5:0]  ca;                 // ROM address = 6*m + k (counter)
    reg [2:0]  k;                  // tap index for the data mux
    reg        part;               // 0 = low partial, 1 = high partial
    reg        issue_f;            // F-phase issue active
    reg [2:0]  hm;                 // Horner m (4..0)
    reg [2:0]  hstep;              // Horner micro-step

    reg signed [25:0] dx0, dx1, dx2, dx3, dx4, dx5;   // 6 scalars, not dx[0:5]:
                                                      // a small array was mapped to BSRAM and
                                                      // DO -> mux -> DSP A became the worst
                                                      // path (-0.13 ns, 28/28 DSP build)
    reg        [23:0] mu_r;
    reg signed [27:0] Fm [0:5];
    reg signed [29:0] r;

    // ---------------- coefficient ROM ----------------
    wire signed [25:0] cd;
    asrc_lag_coef rom(.addr(ca), .data(cd));

    // ---------------- datapath: stage 1 (operands), stage 2 (product), stage 3 (acc) --
    // rev H7b (verifier F2): the synthesizer merged these with a foreign high-fanout register
    // (asrc_hb3s s0, fanout 54) and skipped the DSP input register: 3.7 ns of routing into
    // A/B and tSu = -3.1 ns. syn_preserve keeps them as real flip-flops next to the DSP.
    reg signed [26:0] opa /* synthesis syn_preserve = 1 */;
    reg signed [17:0] opb /* synthesis syn_preserve = 1 */;
    reg               v1, p1, l1; reg [2:0] m1;    // valid, part, last-of-row, row
    reg signed [44:0] prod /* synthesis syn_preserve = 1 */;
    reg               v2, p2, l2; reg [2:0] m2;
    reg signed [55:0] facc;        // F accumulator: |sum| <= 1.25*2^25*2^22*6 < 2^53
    reg               hv1, hp1, hv2, hp2;          // Horner partial tags
    reg signed [55:0] hacc;        // mu*r: < 2^24 * 2^29 = 2^53
    reg signed [55:0] fsum_r, hsum_r;
    reg               fpend; reg [2:0] fm_r;

    wire signed [25:0] dk     = (k == 3'd0) ? dx0 : (k == 3'd1) ? dx1 : (k == 3'd2) ? dx2 :
                                (k == 3'd3) ? dx3 : (k == 3'd4) ? dx4 : dx5;
    wire signed [17:0] d_lo   = {10'b0, dk[7:0]};
    wire signed [17:0] d_hi   = dk[25:8];
    wire signed [17:0] r_lo   = {6'b0, r[11:0]};
    wire signed [17:0] r_hi   = r[29:12];

    wire signed [55:0] prod_x = {{11{prod[44]}}, prod};
    wire signed [55:0] facc_n = facc + (p2 ? (prod_x <<< 8) : prod_x);
    wire signed [55:0] fround = (fsum_r + 56'sd2097152) >>> 22;
    wire signed [55:0] hacc_n = hacc + (hp2 ? (prod_x <<< 12) : prod_x);
    wire signed [29:0] r_next = (hsum_r >>> 24) + Fm[hm];

    integer i;
    always @(posedge clk) begin
        if (rst) begin
            st <= S_IDLE; done <= 1'b0; y <= 26'sd0;
            ca <= 6'd0; k <= 3'd0; part <= 1'b0; issue_f <= 1'b0; hm <= 3'd4; hstep <= 3'd0;
            mu_r <= 24'd0; r <= 30'sd0;
            // rev H7a tried dropping the reset on opa/opb/prod so the synthesizer could
            // absorb them as DSP registers: Fmax went from 113.35 to 108.38 MHz (4:1), so
            // the reset is not what blocks absorption. Restored.
            opa <= 27'sd0; opb <= 18'sd0; prod <= 45'sd0;
            v1 <= 1'b0; p1 <= 1'b0; l1 <= 1'b0; m1 <= 3'd0;
            v2 <= 1'b0; p2 <= 1'b0; l2 <= 1'b0; m2 <= 3'd0;
            hv1 <= 1'b0; hp1 <= 1'b0; hv2 <= 1'b0; hp2 <= 1'b0;
            facc <= 56'sd0; hacc <= 56'sd0; fsum_r <= 56'sd0; hsum_r <= 56'sd0; fpend <= 1'b0; fm_r <= 3'd0;
            for (i = 0; i < 6; i = i + 1) Fm[i] <= 28'sd0;
        end else begin
            done <= 1'b0;
            // default: no new operands
            v1 <= 1'b0; l1 <= 1'b0; hv1 <= 1'b0;

            // ---------- issue ----------
            case (st)
            S_IDLE: if (start) begin
                dx0 <= d0; dx1 <= d1; dx2 <= d2; dx3 <= d3; dx4 <= d4; dx5 <= d5;
                mu_r <= mu;
                ca <= 6'd0; k <= 3'd0; part <= 1'b0; issue_f <= 1'b1;
                facc <= 56'sd0;
                st <= S_F;
            end
            S_F: begin
                if (issue_f) begin
                    opa <= {cd[25], cd};                     // coef (Q2.22, 24 bit used)
                    opb <= part ? d_hi : d_lo;
                    v1  <= 1'b1; p1 <= part;
                    l1  <= part && (k == 3'd5);
                    m1  <= ca / 6;                           // constant divide of a counter value
                    if (part) begin
                        part <= 1'b0;
                        if (k == 3'd5) begin
                            k <= 3'd0;
                            if (ca == 6'd35) issue_f <= 1'b0;
                            else ca <= ca + 6'd1;
                        end else begin
                            k <= k + 3'd1; ca <= ca + 6'd1;
                        end
                    end else part <= 1'b1;
                end else if (!v1 && !v2 && !fpend) begin
                    // pipeline drained (last F_m written) -> Horner
                    r <= Fm[5][27] ? {{2{1'b1}}, Fm[5]} : {2'b00, Fm[5]};
                    hm <= 3'd4; hstep <= 3'd0; hacc <= 56'sd0;
                    st <= S_H;
                end
            end
            S_H: begin
                case (hstep)
                3'd0: begin opa <= {3'b0, mu_r}; opb <= r_lo; hv1 <= 1'b1; hp1 <= 1'b0; hstep <= 3'd1; end
                3'd1: begin opa <= {3'b0, mu_r}; opb <= r_hi; hv1 <= 1'b1; hp1 <= 1'b1; hstep <= 3'd2; end
                3'd2: hstep <= 3'd3;                         // products in flight
                3'd3: hstep <= 3'd4;
                default: begin                               // hstep 4: hsum_r valid -> r
                    r <= r_next;
                    hstep <= 3'd0; hacc <= 56'sd0;
                    if (hm == 3'd0) st <= S_END;
                    else hm <= hm - 3'd1;
                end
                endcase
            end
            S_END: begin
                y    <= (r > YMAX) ? YMAX[25:0] : (r < YMIN) ? YMIN[25:0] : r[25:0];
                done <= 1'b1;
                st   <= S_IDLE;
            end
            endcase

            // ---------- stage 2: product (one multiplier) ----------
            prod <= opa * opb;
            v2 <= v1; p2 <= p1; l2 <= l1; m2 <= m1;
            hv2 <= hv1; hp2 <= hp1;

            // ---------- stage 3: accumulate ----------
            fpend <= 1'b0;
            if (v2) begin
                if (l2) begin
                    fsum_r <= facc_n; fm_r <= m2; fpend <= 1'b1;   // row complete
                    facc   <= 56'sd0;
                end else
                    facc <= facc_n;
            end
            if (fpend) Fm[fm_r] <= fround[27:0];
            if (hv2) begin
                if (hp2) hsum_r <= hacc_n;                   // mu*r complete
                else     hacc   <= hacc_n;
            end
        end
    end

endmodule

`default_nettype wire
~~~

## `rtl/asrc/asrc_lag_coef.v`

~~~verilog
// generated by asrc_model.py - Lagrange 6-tap 5th order, Q2.22
`default_nettype none

module asrc_lag_coef (input wire [5:0] addr, output reg signed [25:0] data);
    always @(*) begin
        case (addr)
        6'd0: data = 26'sd0;   // F0 tap 0
        6'd1: data = 26'sd0;   // F0 tap 1
        6'd2: data = 26'sd4194304;   // F0 tap 2
        6'd3: data = 26'sd0;   // F0 tap 3
        6'd4: data = 26'sd0;   // F0 tap 4
        6'd5: data = 26'sd0;   // F0 tap 5
        6'd6: data = 26'sd209715;   // F1 tap 0
        6'd7: data = -26'sd2097152;   // F1 tap 1
        6'd8: data = -26'sd1398101;   // F1 tap 2
        6'd9: data = 26'sd4194304;   // F1 tap 3
        6'd10: data = -26'sd1048576;   // F1 tap 4
        6'd11: data = 26'sd139810;   // F1 tap 5
        6'd12: data = -26'sd174763;   // F2 tap 0
        6'd13: data = 26'sd2796203;   // F2 tap 1
        6'd14: data = -26'sd5242880;   // F2 tap 2
        6'd15: data = 26'sd2796203;   // F2 tap 3
        6'd16: data = -26'sd174763;   // F2 tap 4
        6'd17: data = 26'sd0;   // F2 tap 5
        6'd18: data = -26'sd174763;   // F3 tap 0
        6'd19: data = -26'sd174763;   // F3 tap 1
        6'd20: data = 26'sd1747627;   // F3 tap 2
        6'd21: data = -26'sd2446677;   // F3 tap 3
        6'd22: data = 26'sd1223339;   // F3 tap 4
        6'd23: data = -26'sd174763;   // F3 tap 5
        6'd24: data = 26'sd174763;   // F4 tap 0
        6'd25: data = -26'sd699051;   // F4 tap 1
        6'd26: data = 26'sd1048576;   // F4 tap 2
        6'd27: data = -26'sd699051;   // F4 tap 3
        6'd28: data = 26'sd174763;   // F4 tap 4
        6'd29: data = 26'sd0;   // F4 tap 5
        6'd30: data = -26'sd34953;   // F5 tap 0
        6'd31: data = 26'sd174763;   // F5 tap 1
        6'd32: data = -26'sd349525;   // F5 tap 2
        6'd33: data = 26'sd349525;   // F5 tap 3
        6'd34: data = -26'sd174763;   // F5 tap 4
        6'd35: data = 26'sd34953;   // F5 tap 5
        default: data = 26'sd0;
        endcase
    end
endmodule

`default_nettype wire
~~~

## `rtl/asrc/asrc_coef_1.v`

~~~verilog
// generated by gen_asrc_coeffs_revB.py - ASRC x16 stage 1
// equiripple halfband 199 taps, 50 ROM entries, 27-bit signed, scale 2^27
// centre tap 0.5 NOT stored (shift in RTL); RTL-view stopband 139.5 dB @ fs_in 44.1k
`default_nettype none

module asrc_coef_1 (input wire [5:0] addr, output reg signed [26:0] data);
    always @(*) begin
        case (addr)
        6'd0: data = -27'sd11;
        6'd1: data = 27'sd28;
        6'd2: data = -27'sd60;
        6'd3: data = 27'sd117;
        6'd4: data = -27'sd210;
        6'd5: data = 27'sd357;
        6'd6: data = -27'sd582;
        6'd7: data = 27'sd913;
        6'd8: data = -27'sd1391;
        6'd9: data = 27'sd2063;
        6'd10: data = -27'sd2993;
        6'd11: data = 27'sd4254;
        6'd12: data = -27'sd5939;
        6'd13: data = 27'sd8157;
        6'd14: data = -27'sd11040;
        6'd15: data = 27'sd14741;
        6'd16: data = -27'sd19439;
        6'd17: data = 27'sd25340;
        6'd18: data = -27'sd32680;
        6'd19: data = 27'sd41729;
        6'd20: data = -27'sd52787;
        6'd21: data = 27'sd66196;
        6'd22: data = -27'sd82334;
        6'd23: data = 27'sd101622;
        6'd24: data = -27'sd124526;
        6'd25: data = 27'sd151562;
        6'd26: data = -27'sd183301;
        6'd27: data = 27'sd220376;
        6'd28: data = -27'sd263492;
        6'd29: data = 27'sd313437;
        6'd30: data = -27'sd371104;
        6'd31: data = 27'sd437513;
        6'd32: data = -27'sd513852;
        6'd33: data = 27'sd601520;
        6'd34: data = -27'sd702208;
        6'd35: data = 27'sd818000;
        6'd36: data = -27'sd951526;
        6'd37: data = 27'sd1106196;
        6'd38: data = -27'sd1286550;
        6'd39: data = 27'sd1498817;
        6'd40: data = -27'sd1751829;
        6'd41: data = 27'sd2058576;
        6'd42: data = -27'sd2439010;
        6'd43: data = 27'sd2925444;
        6'd44: data = -27'sd3573824;
        6'd45: data = 27'sd4490048;
        6'd46: data = -27'sd5901380;
        6'd47: data = 27'sd8399257;
        6'd48: data = -27'sd14153311;
        6'd49: data = 27'sd42693544;
        default: data = 27'sd0;
        endcase
    end
endmodule

`default_nettype wire
~~~

## `rtl/asrc/asrc_coef_2.v`

~~~verilog
// generated by gen_asrc_coeffs_revB.py - ASRC x16 stage 2
// equiripple halfband 35 taps, 9 ROM entries, 27-bit signed, scale 2^27
// centre tap 0.5 NOT stored (shift in RTL); RTL-view stopband 150.2 dB @ fs_in 44.1k
`default_nettype none

module asrc_coef_2 (input wire [3:0] addr, output reg signed [26:0] data);
    always @(*) begin
        case (addr)
        4'd0: data = 27'sd918;
        4'd1: data = -27'sd10519;
        4'd2: data = 27'sd62615;
        4'd3: data = -27'sd256596;
        4'd4: data = 27'sd814321;
        4'd5: data = -27'sd2152070;
        4'd6: data = 27'sd5062851;
        4'd7: data = -27'sd11818089;
        4'd8: data = 27'sd41851002;
        default: data = 27'sd0;
        endcase
    end
endmodule

`default_nettype wire
~~~

## `rtl/asrc/asrc_coef_3.v`

~~~verilog
// generated by gen_asrc_coeffs_revB.py - ASRC x16 stage 3
// equiripple halfband 27 taps, 7 ROM entries, 27-bit signed, scale 2^27
// centre tap 0.5 NOT stored (shift in RTL); RTL-view stopband 166.8 dB @ fs_in 44.1k
`default_nettype none

module asrc_coef_3 (input wire [2:0] addr, output reg signed [26:0] data);
    always @(*) begin
        case (addr)
        3'd0: data = 27'sd2775;
        3'd1: data = -27'sd37937;
        3'd2: data = 27'sd252602;
        3'd3: data = -27'sd1102901;
        3'd4: data = 27'sd3645447;
        3'd5: data = -27'sd10528479;
        3'd6: data = 27'sd41322925;
        default: data = 27'sd0;
        endcase
    end
endmodule

`default_nettype wire
~~~

## `rtl/asrc/asrc_coef_4.v`

~~~verilog
// generated by gen_asrc_coeffs_revB.py - ASRC x16 stage 4
// equiripple halfband 27 taps, 7 ROM entries, 27-bit signed, scale 2^27
// centre tap 0.5 NOT stored (shift in RTL); RTL-view stopband 178.8 dB @ fs_in 44.1k
`default_nettype none

module asrc_coef_4 (input wire [2:0] addr, output reg signed [26:0] data);
    always @(*) begin
        case (addr)
        3'd0: data = 27'sd2775;
        3'd1: data = -27'sd37937;
        3'd2: data = 27'sd252602;
        3'd3: data = -27'sd1102901;
        3'd4: data = 27'sd3645447;
        3'd5: data = -27'sd10528479;
        3'd6: data = 27'sd41322925;
        default: data = 27'sd0;
        endcase
    end
endmodule

`default_nettype wire
~~~

## `rtl/asrc/asrc_hb255.v`

~~~verilog
// ============================================================================
//  asrc_hb255 — decimating halfband 88.2 kHz -> 44.1 kHz, L=255, 64 folded MACs.
//
//  Engine copied from pcm_mon (proven bit-exact): ONE 27x18 multiplier, the
//  coefficient Q1.27 on the 27-bit side, the 26-bit sample split on the 18-bit
//  side (s = s[26:9]*512 + s[8:0], both exact), two products per MAC (S_P0/S_P1),
//  the centre 0.5*x[n-127] added once per job as x_centre<<26.
//
//  y = (sum_k c[k]*(x[n-2k] + x[n-254+2k]) + 0.5*x[n-127] + 2^26) >>> 27
//  DC gain exactly 1 (tb_asrc_hb255.v checks it bit-exactly).
//
//  Job trigger: every 2nd accepted input of a channel; the job is anchored at the
//  address p of that newest sample, so a queued job still reads the right window.
//  The history is a 256-deep ring per channel (L=255 fits), channel = top bit.
//  Output: one 44.1 kHz strobe per channel (pairing into L/R is done by the user).
//
//  Per job: 64 MACs x 5 clk + drain/round/event ~= 330 clk; a job arrives every
//  2560 clk per channel (88.2 kHz), so one job at a time is enough.
// ============================================================================
`default_nettype none

module asrc_hb255 (
    input  wire               clk,
    input  wire               rst,           // synchronous, active high
    input  wire               in_valid,      // 88.2 kHz strobe
    input  wire               in_ch,         // 0 = L, 1 = R
    input  wire signed [25:0] in_data,
    output reg                out_valid,     // 44.1 kHz strobe
    output reg                out_ch,
    output reg  signed [25:0] out_data,
    output reg                err            // job queue overflow (should never happen)
);
    localparam integer K = 64;               // folded MACs, L = 255

    localparam [3:0] S_CLR = 4'd0, S_IDLE = 4'd1, S_RC = 4'd2, S_RA = 4'd3,
                     S_RB = 4'd4, S_SUM = 4'd5, S_P0 = 4'd6, S_P1 = 4'd7,
                     S_DR = 4'd8, S_RND = 4'd9, S_SAT = 4'd10, S_EV = 4'd11;

    localparam signed [59:0] YMAX = 60'sd33554431;     // 26-bit
    localparam signed [59:0] YMIN = -60'sd33554432;

    reg [3:0]  st;
    reg [8:0]  clr;
    reg        ch_r;
    reg [7:0]  p_r;
    reg [5:0]  j;
    reg        cnt_0, cnt_1;
    reg [1:0]  dr;

    // ---------------- history: 256 per bank, channel = top address bit ------
    reg signed [25:0] m [0:511];
    reg [7:0] wp_0, wp_1;
    wire [7:0] wp = in_ch ? wp_1 : wp_0;

    // ---------------- job queue: {ch, p} ------------------------------------
    reg [8:0] q_mem [0:7];
    reg [2:0] q_wr, q_rd;
    reg [3:0] q_cnt;

    reg signed [26:0] rdq;
    reg signed [26:0] a_r, xc_r, s_r, c_r;
    reg signed [26:0] opa;                   // DSP 27-bit side: coefficient
    reg signed [17:0] opb;                   // DSP 18-bit side: sample part
    reg signed [44:0] prod;
    reg signed [59:0] acc;
    reg signed [59:0] rnd_r;
    reg signed [25:0] y26_r;
    reg [1:0] t1, t2;                        // 0 none, 1 low, 2 high, 3 centre

    // ---------------- addresses (wrap by truncation: mod 256) ---------------
    wire [7:0] j2  = {j[5:0], 1'b0};
    wire [7:0] a   = p_r - j2;               // x[n-2j]
    wire [7:0] b   = p_r - 8'd254 + j2;      // x[n-254+2j]
    wire [7:0] c   = p_r - 8'd127;           // x[n-127] centre
    wire [7:0] ra  = (st == S_RC) ? c : (st == S_RB) ? b : a;

    // ---------------- read port ---------------------------------------------
    always @(posedge clk) rdq <= m[{ch_r, ra}];

    // ---------------- coefficient ROM (combinational, 64 entries) -----------
    wire signed [26:0] coef_v;
    hb255_coef rom (.i(j), .c(coef_v));

    // ---------------- events -------------------------------------------------
    wire signed [25:0] x_in = in_data;
    wire in_acc = in_valid && (st != S_CLR);
    wire ev     = in_acc && (in_ch ? cnt_1 : cnt_0);
    wire pop    = (st == S_IDLE) && (q_cnt != 4'd0);

    // ---------------- history write -----------------------------------------
    always @(posedge clk) begin
        if (st == S_CLR) m[clr] <= 26'sd0;
        else if (in_acc) m[{in_ch, wp}] <= x_in;
    end

    // ---------------- MAC tail (always running) -----------------------------
    wire signed [17:0] s_lo = {9'b0, s_r[8:0]};
    wire signed [17:0] s_hi = s_r[26:9];
    wire signed [59:0] term = (t2 == 2'd2) ? {{6{prod[44]}}, prod, 9'b0} :
                              (t2 == 2'd3) ? ({{33{xc_r[26]}}, xc_r} <<< 26) :
                              (t2 == 2'd1) ? {{15{prod[44]}}, prod} : 60'sd0;
    wire signed [59:0] rnd_w = (acc + 60'sd67108864) >>> 27;
    wire signed [25:0] y26_w = (rnd_w > YMAX) ? 26'sd33554431 :
                               (rnd_w < YMIN) ? -26'sd33554432 : rnd_w[25:0];

    always @(posedge clk) begin
        if (rst) begin
            st <= S_CLR; clr <= 9'd0; j <= 6'd0; dr <= 2'd0;
            q_wr <= 3'd0; q_rd <= 3'd0; q_cnt <= 4'd0; err <= 1'b0;
            ch_r <= 1'b0; p_r <= 8'd0;
            wp_0 <= 8'd0; wp_1 <= 8'd0;
            cnt_0 <= 1'b0; cnt_1 <= 1'b0;
            a_r <= 27'sd0; xc_r <= 27'sd0; s_r <= 27'sd0; c_r <= 27'sd0;
            opa <= 27'sd0; opb <= 18'sd0; prod <= 45'sd0; acc <= 60'sd0;
            rnd_r <= 60'sd0; y26_r <= 26'sd0; t1 <= 2'd0; t2 <= 2'd0;
            out_valid <= 1'b0; out_ch <= 1'b0; out_data <= 26'sd0;
        end else begin
            prod <= opa * opb;
            t2   <= t1;
            if (t2 != 2'd0) acc <= acc + term;

            out_valid <= 1'b0;
            t1        <= 2'd0;

            if (ev) q_mem[q_wr] <= {in_ch, wp};
            if (pop) q_rd <= q_rd + 3'd1;
            q_wr  <= q_wr + {2'b0, ev};
            q_cnt <= q_cnt + {3'b0, ev} - {3'b0, pop};
            if ((q_cnt == 4'd8) && ev) err <= 1'b1;
            if (in_acc) begin
                if (in_ch) begin wp_1 <= wp_1 + 8'd1; cnt_1 <= ~cnt_1; end
                else       begin wp_0 <= wp_0 + 8'd1; cnt_0 <= ~cnt_0; end
            end

            case (st)
            S_CLR: begin
                clr <= clr + 9'd1;
                if (clr == 9'd511) st <= S_IDLE;
            end
            S_IDLE: if (pop) begin
                ch_r <= q_mem[q_rd][8];
                p_r  <= q_mem[q_rd][7:0];
                j    <= 6'd0;
                acc  <= 60'sd0;
                st   <= S_RC;
            end
            S_RC:  st <= S_RA;                               // centre address out
            S_RA:  begin                                     // j==0 only: centre term
                if (j == 6'd0) begin xc_r <= rdq; t1 <= 2'd3; end
                st <= S_RB;
            end
            S_RB:  begin a_r <= rdq; c_r <= coef_v; st <= S_SUM; end
            S_SUM: begin s_r <= a_r + rdq; st <= S_P0; end
            S_P0:  begin opa <= c_r; opb <= s_lo; t1 <= 2'd1; st <= S_P1; end
            S_P1:  begin
                opa <= c_r; opb <= s_hi; t1 <= 2'd2;
                if (j == K - 1) begin dr <= 2'd0; st <= S_DR; end
                else begin j <= j + 6'd1; st <= S_RA; end
            end
            S_DR:  begin
                if (dr == 2'd2) st <= S_RND;
                dr <= dr + 2'd1;
            end
            S_RND: begin rnd_r <= rnd_w; st <= S_SAT; end
            S_SAT: begin y26_r <= y26_w; st <= S_EV; end
            S_EV:  begin
                out_data  <= y26_r;
                out_ch    <= ch_r;
                out_valid <= 1'b1;
                st <= S_IDLE;
            end
            default: st <= S_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire
~~~

## `rtl/asrc/hb255_coef.v`

~~~verilog
// generated by gen_hb255.py - do not edit by hand
// output halfband 88.2 kHz -> 44.1 kHz, L=255, minimax (equiripple), Q1.27
// measured passband 0..20 kHz ripple 0.000001 dB, stopband >= 24.1 kHz 142.7 dB
// 64 stored taps (h[2k] == h[254-2k]); centre h[127] = 0.5 is applied as a shift
`default_nettype none

module hb255_coef (
    input  wire [5:0]         i,
    output reg  signed [26:0] c
);
    always @(*) begin
        case (i)
        6'd0: c = -27'sd1;
        6'd1: c = 27'sd0;
        6'd2: c = -27'sd1;
        6'd3: c = 27'sd2;
        6'd4: c = -27'sd4;
        6'd5: c = 27'sd7;
        6'd6: c = -27'sd13;
        6'd7: c = 27'sd24;
        6'd8: c = -27'sd40;
        6'd9: c = 27'sd67;
        6'd10: c = -27'sd106;
        6'd11: c = 27'sd165;
        6'd12: c = -27'sd250;
        6'd13: c = 27'sd371;
        6'd14: c = -27'sd540;
        6'd15: c = 27'sd773;
        6'd16: c = -27'sd1091;
        6'd17: c = 27'sd1517;
        6'd18: c = -27'sd2081;
        6'd19: c = 27'sd2820;
        6'd20: c = -27'sd3779;
        6'd21: c = 27'sd5009;
        6'd22: c = -27'sd6574;
        6'd23: c = 27'sd8545;
        6'd24: c = -27'sd11008;
        6'd25: c = 27'sd14062;
        6'd26: c = -27'sd17819;
        6'd27: c = 27'sd22407;
        6'd28: c = -27'sd27973;
        6'd29: c = 27'sd34681;
        6'd30: c = -27'sd42713;
        6'd31: c = 27'sd52276;
        6'd32: c = -27'sd63596;
        6'd33: c = 27'sd76925;
        6'd34: c = -27'sd92538;
        6'd35: c = 27'sd110742;
        6'd36: c = -27'sd131868;
        6'd37: c = 27'sd156285;
        6'd38: c = -27'sd184395;
        6'd39: c = 27'sd216641;
        6'd40: c = -27'sd253514;
        6'd41: c = 27'sd295560;
        6'd42: c = -27'sd343390;
        6'd43: c = 27'sd397699;
        6'd44: c = -27'sd459280;
        6'd45: c = 27'sd529057;
        6'd46: c = -27'sd608123;
        6'd47: c = 27'sd697789;
        6'd48: c = -27'sd799663;
        6'd49: c = 27'sd915756;
        6'd50: c = -27'sd1048640;
        6'd51: c = 27'sd1201677;
        6'd52: c = -27'sd1379378;
        6'd53: c = 27'sd1587958;
        6'd54: c = -27'sd1836254;
        6'd55: c = 27'sd2137279;
        6'd56: c = -27'sd2511029;
        6'd57: c = 27'sd2989876;
        6'd58: c = -27'sd3629847;
        6'd59: c = 27'sd4536934;
        6'd60: c = -27'sd5938512;
        6'd61: c = 27'sd8426142;
        6'd62: c = -27'sd14169589;
        6'd63: c = 27'sd42698995;
        default: c = 27'sd0;
        endcase
    end
endmodule

`default_nettype wire
~~~

## `rtl/tb_aa_sys.v`

~~~verilog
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
    dt_chain #(.MS(10)) chain (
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
~~~

## `rtl/tb_asrc_hb255.v`

~~~verilog
// SMOKE TEST: asrc_hb255 DC gain must be exactly 1 (bit-exact), no queue error.
// 88.2 kHz per channel: one sample every 640 clk at 112.896 MHz, channels alternate.
`timescale 1ns/1ps
`default_nettype none

module tb_asrc_hb255;
    reg clk = 1'b0;
    always #4.429 clk = ~clk;

    reg rst = 1'b1;
    reg in_valid = 1'b0;
    reg in_ch = 1'b0;
    reg signed [25:0] in_data = 26'sd0;

    wire out_valid, out_ch, err;
    wire signed [25:0] out_data;

    asrc_hb255 dut (
        .clk(clk), .rst(rst), .in_valid(in_valid), .in_ch(in_ch), .in_data(in_data),
        .out_valid(out_valid), .out_ch(out_ch), .out_data(out_data), .err(err)
    );

    localparam signed [25:0] DC = 26'sd1048576;   // 2^20

    integer i, nout = 0, bad = 0, bad_ch = 0;
    reg ch = 1'b0;

    always @(posedge clk) begin
        if (out_valid) begin
            nout = nout + 1;
            if (nout > 300) begin
                if (out_data !== DC) bad = bad + 1;
                // out_ch is the queued job's channel (order depends on the input phase)
            end
        end
    end

    initial begin
        repeat (3) @(posedge clk);
        rst <= 1'b0;
        repeat (600) @(posedge clk);              // S_CLR = 512 clk

        for (i = 0; i < 900; i = i + 1) begin      // ~450 samples per channel
            @(negedge clk);
            in_valid <= 1'b1; in_ch <= ch; in_data <= DC;
            @(negedge clk);
            in_valid <= 1'b0;
            ch = ~ch;
            repeat (638) @(negedge clk);
        end

        repeat (4000) @(negedge clk);

        $display("RESULT: outputs=%0d checked=%0d bad_dc=%0d bad_ch=%0d err=%0d",
                 nout, (nout > 300) ? nout - 300 : 0, bad, bad_ch, err);
        if (nocase_check(0)) $display("RESULT: PASS");
        else                $display("RESULT: FAIL");
        $finish;
    end

    function nocase_check(input integer dummy);
        begin
            nocase_check = (bad == 0) && (bad_ch == 0) && (err == 0) && (nout > 350);
        end
    endfunction

endmodule

`default_nettype wire
~~~

## `rtl/tb_asrc_hb255_vec.v`

~~~verilog
// T29: asrc_hb255 vs the exact model. Plays hb255_in.txt at the 88.2 kHz cadence
// and compares every output (channel + 26-bit code) with hb255_exp.txt.
`timescale 1ns/1ps
`default_nettype none

module tb_asrc_hb255_vec;
    reg clk = 1'b0;
    always #4.429 clk = ~clk;

    reg rst = 1'b1, in_valid = 1'b0, in_ch = 1'b0;
    reg signed [25:0] in_data = 26'sd0;
    wire out_valid, out_ch, err;
    wire signed [25:0] out_data;

    asrc_hb255 dut (
        .clk(clk), .rst(rst), .in_valid(in_valid), .in_ch(in_ch), .in_data(in_data),
        .out_valid(out_valid), .out_ch(out_ch), .out_data(out_data), .err(err)
    );

    integer fi, fe, rc, ch, dat, ech, edat;
    integer n_in = 0, n_out = 0, bad = 0, miss = 0;

    always @(posedge clk) begin
        if (out_valid) begin
            n_out = n_out + 1;
            rc = $fscanf(fe, "%d %d\n", ech, edat);
            if (rc != 2) miss = miss + 1;
            else if ((out_ch !== ech[0]) || (out_data !== edat)) bad = bad + 1;
        end
    end

    initial begin
        fi = $fopen("hb255_in.txt", "r");
        fe = $fopen("hb255_exp.txt", "r");
        if (fi == 0 || fe == 0) begin
            $display("RESULT: FAIL (vector files missing)"); $finish;
        end
        repeat (3) @(posedge clk);
        rst <= 1'b0;
        repeat (600) @(posedge clk);

        while (!$feof(fi)) begin
            rc = $fscanf(fi, "%d %d\n", ch, dat);
            if (rc == 2) begin
                n_in = n_in + 1;
                @(negedge clk);
                in_valid <= 1'b1; in_ch <= ch[0]; in_data <= dat;
                @(negedge clk);
                in_valid <= 1'b0;
                repeat (638) @(negedge clk);
            end
        end
        repeat (8000) @(negedge clk);          // drain the last queued jobs

        rc = $fscanf(fe, "%d %d\n", ech, edat);   // must be EOF now
        if (rc == 2) miss = miss + 1;

        $display("RESULT: in=%0d out=%0d bad=%0d miss=%0d err=%0d", n_in, n_out, bad, miss, err);
        if ((bad == 0) && (miss == 0) && (err == 0) && (n_out > 0)) $display("RESULT: PASS");
        else                                                          $display("RESULT: FAIL");
        $finish;
    end
endmodule

`default_nettype wire
~~~

## `rtl/tb_cic_dc.v`

~~~verilog
`timescale 1ns/1ps
// T21: cic128 scale invariance: constant code k -> pcm = k << OS for R = 32 and 128 (N=4, OS=16),
// plus impulse: sum of the decimated impulse response = R^N / 2^(GROW-OS) * ... = 2^OS (k=1 over R outputs).
module tb;
  reg clk=0, rst=1; always #4.43 clk=~clk;
  reg signed [6:0] k=0; reg stb=0;
  wire signed [23:0] p32, p128; wire s32, s128;
  cic128 #(.N(4),.R(32),.OS(16))  c32 (.clk(clk),.rst(rst),.k(k),.k_stb(stb),.pcm(p32),.pcm_stb(s32));
  cic128 #(.N(4),.R(128),.OS(16)) c128(.clk(clk),.rst(rst),.k(k),.k_stb(stb),.pcm(p128),.pcm_stb(s128));
  integer i, n32=0, n128=0, bad=0, ph; integer sum32=0, sum128=0;
  always @(posedge clk) begin
    if (s32)  begin n32=n32+1;  if (ph==0 && n32>8  && p32  !== 24'sd1310720) bad=bad+1; if (ph==1) sum32=sum32+p32; end
    if (s128) begin n128=n128+1; if (ph==0 && n128>8 && p128 !== 24'sd1310720) bad=bad+1; if (ph==1) sum128=sum128+p128; end
  end
  initial begin
    ph=0; repeat(5) @(posedge clk); rst=0;
    for (i=0;i<128*16;i=i+1) begin @(posedge clk); k<=20; stb<=1; @(posedge clk); stb<=0; repeat(18) @(posedge clk); end
    // impulse: reset, one code of 63, then zeros
    rst=1; repeat(3) @(posedge clk); rst=0; ph=1; n32=0; n128=0;
    for (i=0;i<128*8;i=i+1) begin @(posedge clk); k<=(i==3)?63:0; stb<=1; @(posedge clk); stb<=0; repeat(18) @(posedge clk); end
    $display("DC wrong %0d | impulse sum R32 %0d R128 %0d (expect 129024 / 32256 +-4: rounding per output)", bad, sum32, sum128);
    if (bad==0 && (sum32-129024<=4) && (129024-sum32<=4) && (sum128-32256<=4) && (32256-sum128<=4)) $display("RESULT: PASS"); else $display("RESULT: FAIL");
    $finish;
  end
endmodule
~~~

## `rtl/tb_core_two_win.v`

~~~verilog
// T31: asrc_core_t with TWO_WIN=1. The ring is filled directly (cascade idle), two
// windows are requested (n/mu and n2/mu2); the four results must equal a reference
// asrc_lag run on the same six samples per window and channel.
`timescale 1ns/1ps
`default_nettype none

module tb_core_two_win;
    reg clk = 1'b0;
    always #4.429 clk = ~clk;
    reg rst = 1'b1;

    reg in_valid = 1'b0, in_ch = 1'b0, tick = 1'b0, win_go = 1'b0, en = 1'b1;
    reg signed [25:0] in_data = 26'sd0;
    reg [15:0] n_i = 16'd100, n2_i = 16'd108;
    reg [23:0] mu_i = 24'h800000, mu2_i = 24'h400000;
    wire in_ready;
    wire signed [25:0] out_l, out_r, out_l2, out_r2;
    wire out_valid, out_valid2, udf, ovf, late;
    wire signed [15:0] slack_l;
    wire [7:0] udf_n, ovf_n;
    wire dbg_dense;

    asrc_core_t #(.TWO_WIN(1)) dut (
        .clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data), .in_ch(in_ch),
        .in_ready(in_ready), .tick(tick), .win_go(win_go), .n_i(n_i), .mu_i(mu_i),
        .n2_i(n2_i), .mu2_i(mu2_i), .err_clr(1'b0), .en(en),
        .out_l(out_l), .out_r(out_r), .out_valid(out_valid),
        .out_l2(out_l2), .out_r2(out_r2), .out_valid2(out_valid2),
        .udf(udf), .ovf(ovf), .late(late), .slack_l(slack_l),
        .udf_n(udf_n), .ovf_n(ovf_n), .dbg_dense(dbg_dense)
    );

    // reference Lagrange (trusted module, same arithmetic)
    reg  ref_start = 1'b0;
    reg  signed [25:0] rd0, rd1, rd2, rd3, rd4, rd5;
    reg  [23:0] rmu;
    wire signed [25:0] ry;
    wire rdone;
    asrc_lag ref (.clk(clk), .rst(rst), .start(ref_start),
        .d0(rd0), .d1(rd1), .d2(rd2), .d3(rd3), .d4(rd4), .d5(rd5),
        .mu(rmu), .y(ry), .done(rdone));

    integer i, j, bad, phase;
    reg signed [25:0] exp [0:3];
    reg seen1 = 1'b0, seen2 = 1'b0;
    always @(posedge clk) begin
        if (out_valid)  seen1 <= 1'b1;
        if (out_valid2) seen2 <= 1'b1;
    end

    function [6:0] adr(input [15:0] nn, input integer ii);
        adr = nn[6:0] - 7'd2 + ii[6:0];
    endfunction

    task run_ref(input [1:0] sel);   // sel[0] = channel, sel[1] = window2
        begin
            rd0 = dut.ring[{sel[0], adr(sel[1] ? n2_i : n_i, 0)}];
            rd1 = dut.ring[{sel[0], adr(sel[1] ? n2_i : n_i, 1)}];
            rd2 = dut.ring[{sel[0], adr(sel[1] ? n2_i : n_i, 2)}];
            rd3 = dut.ring[{sel[0], adr(sel[1] ? n2_i : n_i, 3)}];
            rd4 = dut.ring[{sel[0], adr(sel[1] ? n2_i : n_i, 4)}];
            rd5 = dut.ring[{sel[0], adr(sel[1] ? n2_i : n_i, 5)}];
            rmu = sel[1] ? mu2_i : mu_i;
            @(negedge clk); ref_start = 1'b1;
            @(negedge clk); ref_start = 1'b0;
            while (!rdone) @(negedge clk);
            @(negedge clk);
            exp[sel] = ry;
        end
    endtask

    initial begin
        bad = 0;
        repeat (3) @(posedge clk);
        rst <= 1'b0;
        repeat (5) @(posedge clk);

        // fill the ring: 2 banks x 128, a deterministic pattern with sign and wrap
        for (i = 0; i < 256; i = i + 1)
            dut.ring[i] = (i * 7919 - 128 * 1000) - ((i & 1) ? 3000 : 0);
        dut.W0 = 16'd256; dut.W1 = 16'd256;

        // request both windows and run the four references
        @(negedge clk); win_go = 1'b1;
        @(negedge clk); win_go = 1'b0;
        run_ref(0); run_ref(1); run_ref(2); run_ref(3);

        // present at the next tick (the core computes during this gap)
        repeat (2400) @(negedge clk);
        @(negedge clk); tick = 1'b1;
        @(negedge clk); tick = 1'b0;
        repeat (20) @(negedge clk);

        if (out_l !== exp[0]) begin bad = bad + 1; $display("L1 %0d != %0d", out_l, exp[0]); end
        if (out_r !== exp[1]) begin bad = bad + 1; $display("R1 %0d != %0d", out_r, exp[1]); end
        if (out_l2 !== exp[2]) begin bad = bad + 1; $display("L2 %0d != %0d", out_l2, exp[2]); end
        if (out_r2 !== exp[3]) begin bad = bad + 1; $display("R2 %0d != %0d", out_r2, exp[3]); end
        if (!seen1 || !seen2) begin bad = bad + 1; $display("valid seen %0d %0d", seen1, seen2); end

        $display("RESULT: bad=%0d udf=%0d ovf=%0d late=%0d seen=%0d/%0d", bad, udf, ovf, late, seen1, seen2);
        if (bad == 0) $display("RESULT: PASS");
        else          $display("RESULT: FAIL");
        $finish;
    end
endmodule

`default_nettype wire
~~~

## `rtl/tb_dbg2.v`

~~~verilog
`timescale 1ns/1ps
module tb_dbg2;
  reg clk=0; always #5 clk=~clk;
  reg rst=1, in_valid=0; reg signed [25:0] in_data=0;
  wire in_ready, out_valid; wire signed [25:0] out_data;
  interp_cascade dut(.clk(clk),.rst(rst),.in_valid(in_valid),.in_ch(1'b0),.in_data(in_data),
    .in_ready(in_ready),.out_valid(out_valid),.out_ch(),.out_data(out_data),.out_ready(1'b1));
  integer i, n=0, nx=0;
  initial begin
    repeat(4) @(posedge clk); @(negedge clk); rst=0;
    for (i=0;i<40;i=i+1) begin
      while(!in_ready) @(negedge clk);
      in_valid=1; in_data=26'sd1000; @(negedge clk); in_valid=0;
    end
    repeat(8000) @(negedge clk);
    $display("done n=%0d xcount=%0d", n, nx);
    $finish;
  end
  always @(negedge clk) if(!rst && out_valid) begin
    n=n+1;
    if (^out_data === 1'bx) begin
      nx=nx+1;
      if (nx<6) $display("X out #%0d ch=%b st0=%0d st6=%0d", n-1, dut.c[7], dut.s0.st, dut.s6.st);
    end
    if (n>600) $finish;
  end
endmodule
~~~

## `rtl/tb_dt_chain.v`

~~~verilog
// Self-checking testbench: dt_chain (PCM -> gain -> interp x128 -> SDM) vs dt_model.py
`timescale 1ns/1ps

module tb_dt_chain;
    reg clk = 0;
    always #5 clk = ~clk;

    reg                rst = 1;
    reg                pcm_valid = 0;
    reg signed [23:0]  pcm = 0;
    wire               pcm_ready;
    wire signed [7:0]  k_out;
    wire               k_valid;

    dt_chain dut (
        .clk(clk), .rst(rst), .pcm_valid(pcm_valid), .pcm(pcm),
        .pcm_ready(pcm_ready), .k_out(k_out), .k_valid(k_valid)
    );

    integer fi, fo, r;
    integer xi, yi;
    integer n_in = 0, n_out = 0, errors = 0;
    reg in_done = 0;

    initial begin
        fi = $fopen("pcm_in.txt", "r");
        fo = $fopen("k_out_exp.txt", "r");
        if (fi == 0 || fo == 0) begin
            $display("ERROR: cannot open pcm_in.txt / k_out_exp.txt");
            $finish;
        end
        rst = 1;
        repeat (4) @(posedge clk);
        @(negedge clk);
        rst = 0;

        while (!$feof(fi)) begin
            r = $fscanf(fi, "%d\n", xi);
            if (r == 1) begin
                while (!pcm_ready) @(negedge clk);
                pcm_valid = 1'b1;
                pcm       = xi[23:0];
                @(negedge clk);
                pcm_valid = 1'b0;
                n_in = n_in + 1;
            end
        end
        in_done = 1;
    end

    always @(negedge clk) begin
        if (!rst && k_valid) begin
            r = $fscanf(fo, "%d\n", yi);
            if (r != 1) begin
                $display("extra k #%0d", n_out);
                errors = errors + 1;
            end else if (k_out !== yi[7:0]) begin
                errors = errors + 1;
                if (errors <= 10)
                    $display("MISMATCH k #%0d: got %0d exp %0d", n_out, k_out, yi);
            end
            n_out = n_out + 1;
        end
    end

    initial begin
        wait (in_done);
        wait (n_out >= 32768);
        #100;
        $display("pcm=%0d  k=%0d  mismatches=%0d", n_in, n_out, errors);
        if (errors == 0 && n_in == 256 && n_out == 32768)
            $display("RESULT: PASS (bit-exact PCM->gain->interp->SDM chain)");
        else
            $display("RESULT: FAIL");
        $finish;
    end

    initial begin
        #30000000;
        $display("TIMEOUT: pcm=%0d k=%0d errors=%0d", n_in, n_out, errors);
        $finish;
    end
endmodule
~~~

## `rtl/tb_dt_chain_mono.v`

~~~verilog
// Mono stimulus through the stereo chain: only channel 0 is fed, so the result
// must equal the single-channel golden model (k_l_exp.txt, 32768 codes).
`timescale 1ns/1ps

module tb_dt_chain_mono;
    reg clk = 0;
    always #5 clk = ~clk;

    reg               rst = 1;
    reg               pcm_valid = 0;
    reg signed [23:0] pcm = 0;
    wire              pcm_ready;
    wire signed [7:0] k_out;
    wire              k_valid, k_ch;
    wire              dbg_iv, dbg_ich, dbg_v0, dbg_v1;
    wire signed [28:0] dbg_xint;

    dt_chain #(.MS(12)) dut (
        .clk(clk), .rst(rst), .pcm_valid(pcm_valid), .pcm_ch(1'b0), .pcm(pcm), .gain(18'd87556),
        .pcm_ready(pcm_ready), .k_out(k_out), .k_valid(k_valid), .k_ch(k_ch),
        .dbg_iv(dbg_iv), .dbg_ich(dbg_ich), .dbg_xint(dbg_xint), .dbg_v0(dbg_v0), .dbg_v1(dbg_v1)
    );

    reg signed [7:0] exp_k [0:40000];
    integer fi, fo, r, i, xi, yi;
    integer n_in = 0, n_out = 0, err = 0;

    initial begin
        fi = $fopen("pcm_l.txt", "r");
        fo = $fopen("k_l_exp.txt", "r");
        if (fi == 0 || fo == 0) begin
            $display("ERROR: cannot open pcm_l.txt / k_l_exp.txt");
            $finish;
        end
        for (i = 0; i < 32768; i = i + 1) begin
            r = $fscanf(fo, "%d\n", yi);
            exp_k[i] = yi[7:0];
        end
        $fclose(fo);

        rst = 1;
        repeat (4) @(posedge clk);
        @(negedge clk);
        rst = 0;

        while (!$feof(fi)) begin
            r = $fscanf(fi, "%d\n", xi);
            if (r == 1) begin
                while (!pcm_ready) @(negedge clk);
                pcm_valid = 1'b1; pcm = xi[23:0];
                @(negedge clk);
                pcm_valid = 1'b0;
                n_in = n_in + 1;
            end
        end
    end

    always @(negedge clk) begin
        if (!rst && k_valid) begin
            if (k_ch !== 1'b0) begin
                err = err + 1;
                if (err <= 5) $display("unexpected R-channel k at #%0d", n_out);
            end
            if (k_out !== exp_k[n_out]) begin
                err = err + 1;
                if (err <= 10) $display("MISMATCH k #%0d got %0d exp %0d", n_out, k_out, exp_k[n_out]);
            end
            n_out = n_out + 1;
        end
    end

    initial begin
        #30000000;
        $display("pcm=%0d k=%0d errors=%0d", n_in, n_out, err);
        if (err == 0 && n_in == 256 && n_out == 32768)
            $display("RESULT: PASS (mono through stereo chain, bit-exact)");
        else
            $display("RESULT: FAIL");
        $finish;
    end
endmodule
~~~

## `rtl/tb_dt_chain_st.v`

~~~verilog
// Stereo testbench: dt_chain vs dt_model_st.py (L and R channel-tagged streams)
`timescale 1ns/1ps

module tb_dt_st;
    reg clk = 0;
    always #5 clk = ~clk;

    reg               rst = 1;
    reg               pcm_valid = 0;
    reg               pcm_ch = 0;
    reg signed [23:0] pcm = 0;
    wire              pcm_ready;
    wire signed [7:0] k_out;
    wire              k_valid, k_ch;

    dt_chain #(.MS(12)) dut (
        .clk(clk), .rst(rst), .pcm_valid(pcm_valid), .pcm_ch(pcm_ch), .pcm(pcm), .gain(18'd87556),
        .pcm_ready(pcm_ready), .k_out(k_out), .k_valid(k_valid), .k_ch(k_ch)
    );

    reg signed [7:0] exp_l [0:40000];
    reg signed [7:0] exp_r [0:40000];
    integer fl, fr, fo_l, fo_r, r, i;
    integer xl, xr;
    integer nl = 0, nr = 0, err = 0;

    initial begin
        fl = $fopen("pcm_l.txt", "r");
        fr = $fopen("pcm_r.txt", "r");
        fo_l = $fopen("k_l_exp.txt", "r");
        fo_r = $fopen("k_r_exp.txt", "r");
        if (fl == 0 || fr == 0 || fo_l == 0 || fo_r == 0) begin
            $display("ERROR: cannot open vector files");
            $finish;
        end
        for (i = 0; i < 32768; i = i + 1) begin
            r = $fscanf(fo_l, "%d\n", xl); exp_l[i] = xl[7:0];
            r = $fscanf(fo_r, "%d\n", xr); exp_r[i] = xr[7:0];
        end
        $fclose(fo_l); $fclose(fo_r);

        rst = 1;
        repeat (4) @(posedge clk);
        @(negedge clk);
        rst = 0;

        // interleave: L sample, then R sample
        for (i = 0; i < 256; i = i + 1) begin
            r = $fscanf(fl, "%d\n", xl);
            while (!pcm_ready) @(negedge clk);
            pcm_ch = 1'b0; pcm = (r == 1) ? xl[23:0] : 24'sd0; pcm_valid = 1'b1;
            @(negedge clk); pcm_valid = 1'b0;

            r = $fscanf(fr, "%d\n", xr);
            while (!pcm_ready) @(negedge clk);
            pcm_ch = 1'b1; pcm = (r == 1) ? xr[23:0] : 24'sd0; pcm_valid = 1'b1;
            @(negedge clk); pcm_valid = 1'b0;
        end
    end

    always @(negedge clk) begin
        if (!rst && k_valid) begin
            if (k_ch) begin
                if (k_out !== exp_r[nr]) begin
                    err = err + 1;
                    if (err <= 10) $display("R MISMATCH #%0d got %0d exp %0d", nr, k_out, exp_r[nr]);
                end
                nr = nr + 1;
            end else begin
                if (k_out !== exp_l[nl]) begin
                    err = err + 1;
                    if (err <= 10) $display("L MISMATCH #%0d got %0d exp %0d", nl, k_out, exp_l[nl]);
                end
                nl = nl + 1;
            end
        end
    end

    initial begin
        #20000000;
        $display("L=%0d R=%0d errors=%0d", nl, nr, err);
        if (err == 0 && nl == 32768 && nr == 32768)
            $display("RESULT: PASS (stereo chain bit-exact)");
        else
            $display("RESULT: FAIL");
        $finish;
    end
endmodule
~~~

## `rtl/tb_fade_muten.v`

~~~verilog
// ============================================================================
//  tb_fade_muten — standalone check of the rev H fade / MUTEN sequencer
//
//  Checks, in order:
//   1. reset: gain = 0, MUTEN = 0
//   2. fade-in is raised-cosine: at 10 % of the ramp the gain must be < 5 % of
//      nominal (a linear ramp would already be at 10 %)
//   3. fade-in duration  ~ IN_TICKS   (441)
//   4. fade-out duration ~ OUT_TICKS  (88) and MUTEN stays high throughout
//   5. MUTEN drops only after FLUSH_TICKS of zero data (128)
//   6. a stream that returns during FLUSH goes back to FADEIN without MUTEN
//      toggling at all
// ============================================================================
`timescale 1ns/1ps

module tb_fade_muten;
    localparam integer GN    = 87556;
    localparam integer IN_T  = 441;
    localparam integer OUT_T = 88;
    localparam integer FLUSH = 128;

    reg clk = 0;
    always #4.429 clk = ~clk;

    reg  rst = 1;
    reg  stream_ok = 0;
    reg  spi_done  = 0;
    reg  kill      = 0;

    wire [17:0] gain;
    wire        muten;
    wire [2:0]  state;

    reg  [2:0] tk = 3'd0;
    wire       tick = (tk == 3'd3);
    integer    ticks = 0;

    always @(posedge clk) begin
        tk <= (tk == 3'd3) ? 3'd0 : tk + 3'd1;
        if (tk == 3'd3) ticks <= ticks + 1;
    end

    fade_muten dut (
        .clk(clk), .rst(rst), .tick(tick),
        .stream_ok(stream_ok), .spi_done(spi_done),
        .gain(gain), .muten(muten), .state(state), .kill(kill)
    );

    localparam [2:0] M_MUTED = 3'd0, M_UNMUTE = 3'd1, M_FADEIN = 3'd2,
                     M_IDLE = 3'd3, M_FADEOUT = 3'd4, M_FLUSH = 3'd5;

    integer errors = 0;
    integer t0, dur, n;
    integer muten_falls = 0;
    reg     armed = 0;
    reg     muten_d = 0;

    always @(posedge clk) begin
        muten_d <= muten;
        if (armed && muten_d && !muten) muten_falls <= muten_falls + 1;
    end

    task fail(input [255:0] m);
        begin
            errors = errors + 1;
            $display("FAIL: %0s", m);
        end
    endtask

    task wait_state(input [2:0] s, input integer limit);
        integer c;
        begin
            c = 0;
            while ((state !== s) && (c < limit)) begin
                @(posedge clk);
                c = c + 1;
            end
            if (state !== s) fail("state timeout");
        end
    endtask

    task wait_gain(input [17:0] g, input integer limit);
        integer c;
        begin
            c = 0;
            while ((gain !== g) && (c < limit)) begin
                @(posedge clk);
                c = c + 1;
            end
            if (gain !== g) fail("gain target timeout");
        end
    endtask

    initial begin
        repeat (5) @(posedge clk);
        @(negedge clk); rst = 0;

        if (gain !== 18'd0)  fail("reset: gain not 0");
        if (muten !== 1'b0)  fail("reset: MUTEN not low");

        // ---- 1. unmute + fade-in ----
        @(negedge clk); spi_done = 1; stream_ok = 1;
        wait_state(M_FADEIN, 200);
        t0  = ticks;
        n   = 0;
        while ((ticks < t0 + 44) && (n < 400)) begin
            @(posedge clk);
            n = n + 1;
        end
        // raised cosine at u ~ 0.10 is 2.45 % of nominal; a linear ramp would be ~10 %
        if (gain > (GN / 20)) begin
            $display("FAIL: fade-in not cosine-shaped: gain=%0d at 10%% of ramp (need < %0d)",
                     gain, GN / 20);
            errors = errors + 1;
        end
        wait_gain(GN[17:0], 4000);
        wait_state(M_IDLE, 50);          // FSM criterion: phase reached 65535
        dur = ticks - t0;
        if (dur < IN_T - 3 || dur > IN_T + 3) begin
            $display("FAIL: fade-in %0d ticks, expected %0d", dur, IN_T);
            errors = errors + 1;
        end
        wait_state(M_IDLE, 50);

        // ---- 2. loss: fade-out duration, MUTEN must stay high ----
        @(negedge clk); stream_ok = 0;
        wait_state(M_FADEOUT, 100);
        t0 = ticks;
        wait_gain(18'd0, 2000);
        dur = ticks - t0;
        if (dur < OUT_T - 2 || dur > OUT_T + 2) begin
            $display("FAIL: fade-out %0d ticks, expected %0d", dur, OUT_T);
            errors = errors + 1;
        end
        if (muten !== 1'b1) fail("MUTEN dropped during fade-out");

        // ---- 3. flush, then MUTEN low ----
        wait_state(M_FLUSH, 50);
        t0 = ticks;
        while ((muten !== 1'b0) && ((ticks - t0) < 400)) @(posedge clk);
        dur = ticks - t0;
        if (muten !== 1'b0) fail("MUTEN never dropped after flush");
        if (dur < FLUSH - 3 || dur > FLUSH + 3) begin
            $display("FAIL: flush %0d ticks, expected %0d", dur, FLUSH);
            errors = errors + 1;
        end
        if (gain !== 18'd0) fail("MUTEN dropped with gain != 0");

        // ---- 4. re-acquire after a full mute ----
        @(negedge clk); stream_ok = 1;
        wait_state(M_FADEIN, 300);
        wait_gain(GN[17:0], 4000);
        if (muten !== 1'b1) fail("MUTEN did not return on re-acquire");

        // ---- 5. return DURING flush: no MUTEN toggle at all ----
        @(negedge clk); stream_ok = 0;
        wait_state(M_FLUSH, 2000);
        armed = 1;                      // watch for any MUTEN falling edge
        @(negedge clk); stream_ok = 1;
        wait_state(M_FADEIN, 300);
        wait_gain(GN[17:0], 4000);
        if (muten_falls != 0) begin
            $display("FAIL: MUTEN toggled %0d time(s) on a return during FLUSH", muten_falls);
            errors = errors + 1;
        end
        if (muten !== 1'b1) fail("MUTEN low after return during FLUSH");

        // ---- 6. kill: mute immediately, then restart through M_MUTED ----
        armed = 0;
        @(negedge clk); kill = 1;
        @(negedge clk);
        if (gain !== 18'd0) fail("kill did not force gain to 0");
        if (muten !== 1'b0) fail("kill did not force MUTEN low");
        if (state !== M_MUTED) fail("kill did not return the FSM to M_MUTED");
        kill = 0;
        wait_state(M_FADEIN, 400);
        wait_gain(GN[17:0], 4000);
        if (muten !== 1'b1) fail("MUTEN did not return after kill was released");

        // ---- summary ----
        if (errors == 0) begin
            $display("RESULT: PASS (cosine shape, out=%0d ticks, in=%0d ticks, flush=%0d)",
                     OUT_T, IN_T, FLUSH);
        end else begin
            $display("RESULT: FAIL (%0d errors)", errors);
        end
        $finish;
    end

    initial begin
        #2000000;
        $display("RESULT: FAIL (timeout, state=%0d)", state);
        $finish;
    end
endmodule
~~~

## `rtl/tb_fault_agg.v`

~~~verilog
// ============================================================================
//  tb_fault_agg — policy check for the fault aggregator
//
//   1. reset: no fault
//   2. a WARN source (core_late) raises level=1 and NOT kill, but is recorded in src
//   3. a CRITICAL source (dt_ovf) raises kill within 2 clocks and level=2
//   4. kill is held KILL_HOLD ticks after the last critical event, then released
//   5. modulator clamp pulses fill the leaky bucket: SAT_LIMIT pulses -> critical
//   6. a new acquisition (run rising) clears the sticky src history
// ============================================================================
`timescale 1ns/1ps

module tb_fault_agg;
    reg clk = 0;
    always #4.429 clk = ~clk;

    reg rst = 1;
    reg tick = 0;
    reg run = 0;
    reg core_udf = 0, core_ovf = 0, core_late = 0, rx_ovf = 0, slot_err = 0;
    reg dt_ovf = 0, mbd_ovf = 0, sdm_sat = 0;

    wire       kill;
    wire [1:0] level;
    wire [7:0] src;

    localparam integer HOLD  = 20;
    localparam [7:0]   SLIM  = 8'd3;

    fault_agg #(.KILL_HOLD(HOLD), .SAT_LIMIT(SLIM), .SAT_DECAY(8)) dut (
        .clk(clk), .rst(rst), .tick(tick), .run(run),
        .core_udf(core_udf), .core_ovf(core_ovf), .core_late(core_late),
        .rx_ovf(rx_ovf), .slot_err(slot_err),
        .dt_ovf(dt_ovf), .mbd_ovf(mbd_ovf), .sdm_sat(sdm_sat),
        .kill(kill), .level(level), .src(src)
    );

    reg [2:0] tk = 3'd0;
    integer ticks = 0;
    always @(posedge clk) begin
        tk <= (tk == 3'd3) ? 3'd0 : tk + 3'd1;
        tick <= (tk == 3'd3);
        if (tk == 3'd3) ticks <= ticks + 1;
    end

    integer errors = 0;
    integer t0, n;

    task fail(input [255:0] m);
        begin
            errors = errors + 1;
            $display("FAIL: %0s", m);
        end
    endtask

    task wait_ticks(input integer k);
        integer c;
        begin
            c = ticks + k;
            while (ticks < c) @(posedge clk);
        end
    endtask

    initial begin
        repeat (5) @(posedge clk);
        @(negedge clk); rst = 0;
        wait_ticks(2);

        if (kill !== 1'b0 || level !== 2'd0 || src !== 8'd0) fail("reset state not clean");

        // ---- warn source: level 1, no kill, recorded ----
        @(negedge clk); core_late = 1;
        @(negedge clk); core_late = 0;
        wait_ticks(2);
        if (kill !== 1'b0)                fail("warn source raised kill");
        if (level !== 2'd1)               fail("warn source did not raise level=1");
        if (src[2] !== 1'b1)              fail("warn source not recorded in src[2]");

        // ---- critical source: kill now ----
        @(negedge clk); dt_ovf = 1;
        @(negedge clk); dt_ovf = 0;
        wait_ticks(1);
        if (kill !== 1'b1)                fail("critical source did not raise kill");
        if (level !== 2'd2)               fail("critical source did not raise level=2");
        if (src[5] !== 1'b1)              fail("critical source not recorded in src[5]");

        // ---- kill is held, then released ----
        t0 = ticks;
        n  = 0;
        while ((kill === 1'b1) && (n < 400)) begin
            @(posedge clk);
            n = n + 1;
        end
        if (kill !== 1'b0) fail("kill never released");
        if ((ticks - t0) < HOLD - 2) begin
            $display("FAIL: kill released after %0d ticks, expected >= %0d", ticks - t0, HOLD - 2);
            errors = errors + 1;
        end
        wait_ticks(2);
        if (level !== 2'd1) fail("level did not fall back to warn after kill");

        // ---- leaky bucket: SLIM clamps -> critical ----
        for (n = 0; n < SLIM; n = n + 1) begin
            @(negedge clk); sdm_sat = 1;
            @(negedge clk); sdm_sat = 0;
            @(negedge clk);
        end
        wait_ticks(1);
        if (kill !== 1'b1) fail("SAT_LIMIT clamps did not raise kill");
        if (src[7] !== 1'b1) fail("sdm_sat not recorded in src[7]");

        // ---- new acquisition clears history ----
        @(negedge clk); run = 1;
        @(negedge clk); run = 0;
        wait_ticks(2);
        if (src !== 8'd0) begin
            $display("FAIL: src not cleared on run rising edge (src=%02x)", src);
            errors = errors + 1;
        end

        if (errors == 0)
            $display("RESULT: PASS (warn/critical split, kill hold, leaky bucket, src clear)");
        else
            $display("RESULT: FAIL (%0d errors)", errors);
        $finish;
    end

    initial begin
        #5000000;
        $display("RESULT: FAIL (timeout)");
        $finish;
    end
endmodule
~~~

## `rtl/tb_hb0.v`

~~~verilog
`timescale 1ns/1ps
module tb_hb0;
  reg clk=0; always #5 clk=~clk;
  reg rst=1, in_valid=0; reg signed [25:0] in_data=0;
  wire in_ready, out_valid; wire signed [25:0] out_data;
  wire [5:0] ca; wire signed [17:0] cd;
  hb_stage #(.L(100), .AW(6)) dut(.clk(clk), .rst(rst), .in_valid(in_valid), .in_ch(1'b0),
    .in_data(in_data), .in_ready(in_ready), .out_valid(out_valid), .out_ch(), .out_data(out_data),
    .out_ready(1'b1), .caddr(ca), .coef(cd));
  coef_rom_0 rom(.addr(ca), .data(cd));
  integer f, i, n=0;
  initial f = $fopen("hb0_got.txt", "w");
  initial begin
    repeat(4) @(posedge clk); @(negedge clk); rst=0;
    for (i=0;i<40;i=i+1) begin
      while (!in_ready) @(negedge clk);
      in_data = 26'sd1000000 + i*26'sd37;
      in_valid = 1; @(negedge clk); in_valid = 0;
    end
    repeat(2000) @(negedge clk);
    $fclose(f); $display("done outputs=%0d", n); $finish;
  end
  always @(negedge clk) if (!rst && out_valid) begin
    $fwrite(f, "%0d\n", out_data); n = n + 1;
  end
endmodule
~~~

## `rtl/tb_hb6.v`

~~~verilog
`timescale 1ns/1ps
module tb_hb6;
  reg clk=0; always #5 clk=~clk;
  reg rst=1, in_valid=0; reg signed [25:0] in_data=0;
  wire in_ready, out_valid; wire signed [25:0] out_data;
  wire [2:0] ca; wire signed [17:0] cd;

  hb_stage #(.L(12), .AW(3)) dut(.clk(clk), .rst(rst), .in_valid(in_valid), .in_ch(1'b0),
    .in_data(in_data), .in_ready(in_ready), .out_valid(out_valid), .out_ch(), .out_data(out_data),
    .out_ready(1'b1), .caddr(ca), .coef(cd));
  coef_rom_6 rom(.addr(ca), .data(cd));

  integer f, i, n=0;
  initial f = $fopen("hb6_got.txt", "w");
  initial begin
    repeat(4) @(posedge clk); @(negedge clk); rst=0;
    for (i=0;i<20;i=i+1) begin
      while (!in_ready) @(negedge clk);
      in_data = 26'sd1000000 + i*26'sd37;
      in_valid = 1;
      @(negedge clk);
      in_valid = 0;
    end
    repeat(400) @(negedge clk);
    $fclose(f);
    $display("done outputs=%0d", n);
    $finish;
  end
  always @(posedge clk) if (!rst && (dut.st==5 || dut.st==6)) $display("FIN/SAT st=%0d acc=%0d p_r=%0d acc_f=%0d ev=%0d j=%0d", dut.st, dut.acc, dut.p_r, dut.acc_f, dut.ev_sat, dut.j);
  always @(posedge clk) if (!rst && (dut.st==2 || dut.st==4)) $display("st=%0d j=%0d wpw=%0d addrA=%0d addrB=%0d doa=%0d dob=%0d s_r=%0d c_r=%0d", dut.st, dut.j, dut.wpw, dut.addrA, dut.addrB, dut.doa, dut.dob, dut.s_r, dut.c_r);
  always @(negedge clk) if (!rst && out_valid) begin
    $fwrite(f, "%0d\n", out_data);
    n = n + 1;
  end
endmodule
~~~

## `rtl/tb_i2s_tx.v`

~~~verilog
`timescale 1ns/1ps
// i2s_tx vs reference receivers. Sends x[n] = round(A*sin(2*pi*n/16)) once per frame (fs = 25e6/(64*DIV)).
//  RX_I2S : Philips I2S (= PCM5102A with FMT=Low, = sigrok i2s decoder): bit sampled on the rising BCK
//           at which WS is first seen changed is the LSB of the previous word; MSB follows on the next rising edge.
//  RX_LJ  : left-justified (PCM5102A with FMT=High): MSB is the bit sampled at the rising edge where WS is first seen changed.
module tb;
reg clk=0; always #20 clk=~clk;           // 25 MHz
reg rst=1;
localparam integer DIV = `DIV;
localparam integer FR  = 64*DIV;          // clk per frame
reg signed [23:0] x; reg stb=0;
wire bck, lrck, sd;
i2s_tx #(.DIV(DIV)) dut(.clk(clk),.rst(rst),.pcm_l(x),.pcm_r(-x),.pcm_stb(stb),.bck(bck),.lrck(lrck),.sdout(sd));
// stimulus: new sample every frame, L = x, R = -x (to see channel mapping)
integer n=0; reg signed [23:0] tab [0:15];
initial begin tab[0]=24'sd0; tab[1]=24'sd1028653; tab[2]=24'sd1900703; tab[3]=24'sd2483388; tab[4]=24'sd2688000; tab[5]=24'sd2483388; tab[6]=24'sd1900703; tab[7]=24'sd1028653; tab[8]=24'sd0; tab[9]=-24'sd1028653; tab[10]=-24'sd1900703; tab[11]=-24'sd2483388; tab[12]=-24'sd2688000; tab[13]=-24'sd2483388; tab[14]=-24'sd1900703; tab[15]=-24'sd1028653; end
initial begin x=0; repeat(5) @(posedge clk); rst=0;
  forever begin repeat(FR-1) @(negedge clk); x = tab[n%16]; stb=1; @(negedge clk); stb=0; n=n+1; end
end
// --- receivers ---
reg [31:0] wI=0, wL=0; reg owsI=1, owsL=1; integer cI=0, cL=0;
integer nfr=0; reg signed [31:0] lastI_L, lastI_R, lastL_L, lastL_R;
always @(posedge bck) begin
  // Philips
  wI = {wI[30:0], sd};
  if (lrck != owsI) begin if (owsI==0) lastI_L = wI; else lastI_R = wI; wI = 0; end
  owsI = lrck;
  // LJ
  if (lrck != owsL) begin if (owsL==0) lastL_L = wL; else lastL_R = wL; wL = {31'b0, sd}; end
  else wL = {wL[30:0], sd};
  owsL = lrck;
end
// print 16 frames, then self-check: received L must equal the sent table (cyclic), R must equal -table
integer k, sh, i, ok, okL, okR; reg signed [23:0] rl [0:31]; reg signed [23:0] rr [0:31];
initial begin
  #(FR*40*6);
  $display("  frame | sigrok/I2S word L | DAC(FMT=I2S) L | DAC(FMT=LJ) L");
  for (k=0;k<32;k=k+1) begin
    @(negedge lrck); #1;
    rl[k] = $signed(lastI_L)>>>8; rr[k] = $signed(lastI_R)>>>8;
    if (k<16) $display("  %5d | %08h          | %10d     | %10d", k, lastI_L, $signed(lastI_L)>>>8, $signed(lastL_L)>>>8);
  end
  okL=0; okR=0;
  for (sh=0; sh<16; sh=sh+1) begin
    ok=1; for (i=0;i<32;i=i+1) if (rl[i] !== tab[(i+sh)%16]) ok=0; if (ok) okL=1;
    ok=1; for (i=0;i<32;i=i+1) if (rr[i] !== -tab[(i+sh)%16]) ok=0; if (ok) okR=1;
  end
  $display("RESULT DIV=%0d: L %s, R %s (Philips-I2S receiver = PCM5102A FMT=Low = sigrok)", DIV, okL?"PASS":"FAIL", okR?"PASS":"FAIL");
  $finish;
end
endmodule
~~~

## `rtl/tb_interp.v`

~~~verilog
// Self-checking testbench: interp_cascade vs interp_in.txt / interp_out.txt (Q1.27)
`timescale 1ns/1ps

module tb_interp;
    reg clk = 0;
    always #5 clk = ~clk;

    reg                rst = 1;
    reg                in_valid = 0;
    reg signed [25:0]  in_data = 0;
    wire               in_ready;
    wire               out_valid;
    wire signed [25:0] out_data;
    wire               out_ready = 1'b1;

    interp_cascade #(.SCALE0(0)) dut (
        .clk(clk), .rst(rst), .in_valid(in_valid), .in_ch(1'b0), .in_data(in_data),
    .gain(18'd87556), .in_ready(in_ready),
        .out_valid(out_valid), .out_ch(), .out_data(out_data), .out_ready(out_ready)
    );

    integer fi, fo, r;
    integer xi, yi;
    integer n_in = 0, n_out = 0, errors = 0;
    reg in_done = 0;

    initial begin
        fi = $fopen("interp_in.txt", "r");
        fo = $fopen("interp_out.txt", "r");
        if (fi == 0 || fo == 0) begin
            $display("ERROR: cannot open interp_in.txt / interp_out.txt");
            $finish;
        end
        rst = 1;
        repeat (4) @(posedge clk);
        @(negedge clk);
        rst = 0;

        while (!$feof(fi)) begin
            r = $fscanf(fi, "%d\n", xi);
            if (r == 1) begin
                while (!in_ready) @(negedge clk);
                in_valid = 1'b1;
                in_data  = xi[25:0];
                @(negedge clk);
                in_valid = 1'b0;
                n_in = n_in + 1;
            end
        end
        in_done = 1;
    end

    integer fg;
    initial fg = $fopen("got.txt", "w");
    always @(negedge clk) begin
        if (!rst && out_valid) begin
            $fwrite(fg, "%0d\n", out_data);
            r = $fscanf(fo, "%d\n", yi);
            if (r != 1) begin
                $display("MISMATCH: extra output #%0d (%0d)", n_out, out_data);
                errors = errors + 1;
            end else if (out_data !== yi[25:0]) begin
                errors = errors + 1;
                if (errors <= 10)
                    $display("MISMATCH out #%0d par=%0d: got %0d exp %0d", n_out, n_out % 2, out_data, yi);
            end
            n_out = n_out + 1;
        end
    end

    initial begin
        wait (in_done);
        wait (n_out >= 32768);
        #100;
        $display("inputs=%0d outputs=%0d mismatches=%0d", n_in, n_out, errors);
        if (errors == 0 && n_in == 256 && n_out == 32768)
            $display("RESULT: PASS (bit-exact x128 cascade)");
        else
            $display("RESULT: FAIL");
        $finish;
    end

    initial begin
        #20000000;
        $display("TIMEOUT: inputs=%0d outputs=%0d errors=%0d", n_in, n_out, errors); $display("states: %0d %0d %0d %0d %0d %0d %0d", dut.s0.st, dut.s1.st, dut.s2.st, dut.s3.st, dut.s4.st, dut.s5.st, dut.s6.st);
        $finish;
    end
endmodule
~~~

## `rtl/tb_interp_rate.v`

~~~verilog
// T33 — interp_cascade sustained throughput: how many PCM samples per fs tick
// (2560 clk at 112.896 MHz) can the x128 cascade accept? The real dac_top offers
// two (L and R) per tick; if the answer is < 2 the dt_chain starves.
`timescale 1ns/1ps
`default_nettype none

module tb_interp_rate;
    reg clk = 1'b0;
    always #4.429 clk = ~clk;
    reg rst = 1'b1;

    reg in_valid = 1'b0, in_ch = 1'b0;
    reg signed [25:0] in_data = 26'sd0;
    wire in_ready, out_valid, out_ch;
    wire signed [25:0] out_data;

    interp_cascade #(.SCALE0(1)) dut (
        .clk(clk), .rst(rst), .in_valid(in_valid), .in_ch(in_ch), .in_data(in_data),
        .gain(18'd105513), .in_ready(in_ready),
        .out_valid(out_valid), .out_ch(out_ch), .out_data(out_data), .out_ready(1'b1));

    integer nwin = 0, nin = 0, nout = 0, nout_l = 0, nout_r = 0, cyc = 0, first_in = -1;
    integer CYC = 200000;

    always @(posedge clk) if (!rst) begin
        cyc <= cyc + 1;
        if (in_valid && in_ready) begin
            nin <= nin + 1;
            if (first_in < 0) first_in <= cyc;
        end
        if (out_valid) begin
            nout <= nout + 1;
            if (out_ch) nout_r <= nout_r + 1; else nout_l <= nout_l + 1;
        end
        // one 2560-clk window of streaming
        if (cyc % 2560 == 0) nwin <= nwin + 1;
    end

    always @(negedge clk) begin
        in_valid <= !rst && (cyc > 200);
        in_ch    <= nin[0];
        in_data  <= $signed({5'd0, nin[20:0]}) + 26'sd1000000;
    end

    initial begin
        repeat (5) @(posedge clk);
        rst <= 1'b0;
        repeat (CYC) @(posedge clk);
        $display("RESULT: %0d cycles, inputs %0d = %0d/1000 per 2560-clk tick, outputs %0d (L %0d R %0d)",
                 cyc, nin, (1000 * 2560 * nin) / cyc, nout, nout_l, nout_r);
        $display("RESULT: %s", ((1000 * 2560 * nin) / cyc >= 1999) ? "PASS" : "FAIL (cascade cannot take 2 PCM/tick)");
        $finish;
    end
endmodule

`default_nettype wire
~~~

## `rtl/tb_mbd_out.v`

~~~verilog
// MBD serializer protocol test: FIXED DUAL-MONO.
//   bus A (L) and bus B (R), one 7-bit code per BCK period each; both codes are
//   held for the whole period and latched by the DAC on the rising edge.
// The producer feeds exactly one L and one R per BCK period (2 codes / 2*HALF clk):
// this is the rate the real chain produces (128 codes per PCM on the MS=10 grid).
// The first period after reset can precede the first popped pair, so the Python
// checker (T9) searches a small alignment offset and then requires the whole
// 32768-code stream to match on both buses.
`timescale 1ns/1ps

module tb_mbd_out;
    localparam integer HALF = 4;         // product is 10; 4 is the minimum for the 3-cycle FIFO read latency
    localparam integer LRCK_BCK = 128;

    reg clk = 0;
    always #5 clk = ~clk;

    reg        rst = 1;
    reg        k_valid = 0;
    reg        k_ch = 0;
    reg signed [7:0] k_code = 0;
    wire       k_ready;
    wire       bck, bck_b, lrck;
    wire signed [6:0] mbd_a, mbd_b;
    wire       ovf;

    mbd_out #(.HALF(HALF), .LRCK_BCK(LRCK_BCK)) dut (
        .clk(clk), .rst(rst),
        .k_valid(k_valid), .k_ch(k_ch), .k_code(k_code),
        .k_ready(k_ready), .bck(bck), .bck_b(bck_b), .lrck(lrck),
        .mbd(mbd_a), .mbd_b(mbd_b), .ovf(ovf)
    );

    reg signed [7:0] kl [0:32767];
    reg signed [7:0] kr [0:32767];
    integer i, r, yi, gl, gr;
    integer na = 0, nb = 0;
    integer fa, fb;

    initial begin
        gl = $fopen("k_l_exp.txt", "r");
        for (i = 0; i < 32768; i = i + 1) begin r = $fscanf(gl, "%d\n", yi); kl[i] = yi[7:0]; end
        $fclose(gl);
        gr = $fopen("k_r_exp.txt", "r");
        for (i = 0; i < 32768; i = i + 1) begin r = $fscanf(gr, "%d\n", yi); kr[i] = yi[7:0]; end
        $fclose(gr);

        fa = $fopen("mbd_rx_a.txt", "w");
        fb = $fopen("mbd_rx_b.txt", "w");

        repeat (4) @(posedge clk);
        @(negedge clk);
        rst = 0;

        for (i = 0; i < 32768; i = i + 1) begin
            while (!k_ready) @(negedge clk);
            k_ch    = 1'b0;                     // L -> bus A
            k_code  = kl[i];
            k_valid = 1'b1;
            @(negedge clk);
            k_valid = 1'b0;
            repeat (HALF - 1) @(negedge clk);
            k_ch    = 1'b1;                     // R -> bus B
            k_code  = kr[i];
            k_valid = 1'b1;
            @(negedge clk);
            k_valid = 1'b0;
            repeat (HALF - 1) @(negedge clk);
        end
        k_valid = 0;
        repeat (10) @(negedge clk);              // let the last slots drain
        $fclose(fa); $fclose(fb);
        $display("fed=%0d busA=%0d busB=%0d ovf=%0d", i, na, nb, ovf);
        $finish;
    end

    reg prev = 1'b1;
    always @(negedge clk) if (!rst) begin
        prev <= bck;
        if (bck && !prev) begin
            $fdisplay(fa, "%0d", mbd_a);         // bus A = L
            $fdisplay(fb, "%0d", mbd_b);         // bus B = R
            na = na + 1;
            nb = nb + 1;
        end
    end

    initial begin
        #30000000;
        $display("TIMEOUT busA=%0d busB=%0d", na, nb);
        $finish;
    end
endmodule
~~~

## `rtl/tb_sdm_core.v`

~~~verilog
// Self-checking testbench: sdm_core.v vs golden_vectors_clean.txt
// rev C: the core is a 10-clock pipeline and ignores in_valid while busy, so the
// bench drives one vector, waits for the core's own out_valid, compares, and only
// then applies the next one. (The old bench drove a vector every clock and sampled
// the output one clock later - valid for the 1-cycle prototype, wrong since rev C.)
`timescale 1ns/1ps

module tb_sdm_core;

    reg                 clk = 0;
    reg                 rst = 1;
    reg                 in_valid = 0;
    reg  signed [28:0]  x_in = 0;

    wire signed [7:0]   k_out;
    wire                out_valid;

    sdm_core dut (
        .clk(clk), .rst(rst), .in_valid(in_valid), .x_in(x_in),
        .k_out(k_out), .out_valid(out_valid)
    );

    always #5 clk = ~clk;

    integer fd, r;
    reg [1023:0] vecname;
    integer n = 0, errors = 0, nz = 0, guard;
    integer xi, ki;
    reg signed [7:0] exp_k;

    initial begin
        if (!$value$plusargs("vec=%s", vecname))
            vecname = "golden_vectors_clean.txt";
        fd = $fopen(vecname, "r");
        if (fd == 0) begin
            $display("ERROR: cannot open %0s", vecname);
            $finish;
        end

        rst = 1;
        repeat (4) @(posedge clk);
        @(negedge clk);
        rst = 0;

        while (!$feof(fd)) begin
            r = $fscanf(fd, "%d %d\n", xi, ki);
            if (r == 2) begin
                @(negedge clk);
                x_in     = xi[28:0];
                in_valid = 1'b1;
                @(posedge clk);          // core latches in_valid on this edge
                @(negedge clk);
                in_valid = 1'b0;         // deassert away from the sampling edge

                // pipeline handshake: wait for this vector's out_valid
                guard = 0;
                while (!out_valid && guard < 64) begin
                    @(posedge clk);
                    #1;
                    guard = guard + 1;
                end
                if (guard >= 64) begin
                    $display("ERROR: no out_valid for vector %0d (core stuck)", n);
                    errors = errors + 1;
                    $finish;
                end

                exp_k = ki[7:0];
                if (k_out !== exp_k) begin
                    errors = errors + 1;
                    if (errors <= 10)
                        $display("MISMATCH n=%0d x=%0d got=%0d exp=%0d t=%0t",
                                 n, xi, k_out, exp_k, $time);
                end
                if (k_out != 0) nz = nz + 1;
                n = n + 1;
            end
        end

        @(negedge clk);
        in_valid = 1'b0;
        @(posedge clk);
        #1;

        $display("vectors=%0d  mismatches=%0d  nonzero_k=%0d", n, errors, nz);
        if (errors == 0) $display("RESULT: PASS (bit-exact, %0d vectors, file %0s)", n, vecname);
        else             $display("RESULT: FAIL");
        $finish;
    end

endmodule
~~~

## `rtl/tb_servo_win.v`

~~~verilog
// P3 step 1: the servo's second-window outputs n2_o/mu2_o must be the slices of
// phi + R/2 (preset: W_est + R0/2), i.e. the same encoding as n_o/mu_o one half
// step later. Checks every win_go after lock; the phase is captured hierarchically.
`timescale 1ns/1ps
`default_nettype none

module tb_servo_win;
    reg clk = 1'b0;
    always #4.429 clk = ~clk;

    reg rst = 1'b1, frame = 1'b0, tick = 1'b0;
    wire win_go, run, locked, geared, rate_ok, timeout;
    wire [15:0] n_o, n2_o;
    wire [23:0] mu_o, mu2_o;
    wire signed [55:0] e_o, R_o;
    wire [35:0] dpc_o;

    asrc_servo #(.ACQ_LOG2(9)) dut (
        .clk(clk), .rst(rst), .frame(frame), .tick(tick),
        .win_go(win_go), .n_o(n_o), .mu_o(mu_o), .n2_o(n2_o), .mu2_o(mu2_o),
        .run(run), .locked(locked), .geared(geared), .rate_ok(rate_ok), .timeout(timeout),
        .e_o(e_o), .R_o(R_o), .dpc_o(dpc_o)
    );

    reg signed [55:0] phi_c, R_c, R0_c, wk_c;
    reg pre_c, win_q, win_qq;
    wire signed [55:0] w2x = (pre_c ? wk_c : phi_c) + ((pre_c ? R0_c : R_c) >>> 1);
    integer checks = 0, bad = 0;

    always @(posedge clk) begin
        win_q  <= win_go;
        win_qq <= win_q;
        if (win_go) begin
            phi_c <= $signed(dut.phi);
            R_c   <= dut.R;
            R0_c  <= $signed(dut.R0);
            wk_c  <= $signed(dut.wk_r);
            pre_c <= dut.preset_tick;
        end
        if (win_q) begin
            if ((n2_o !== w2x[55:40]) || (mu2_o !== w2x[39:16])) begin
                bad = bad + 1;
                if (bad < 6)
                    $display("MISMATCH n2=%0d mu2=%0d phi=%h R=%h pre=%0d",
                             n2_o, mu2_o, phi_c, R_c, pre_c);
            end
            checks = checks + 1;
        end
    end

    integer i;
    initial begin
        repeat (3) @(posedge clk);
        rst <= 1'b0;
        repeat (20) @(posedge clk);
        for (i = 0; i < 700; i = i + 1) begin
            @(negedge clk);
            frame <= 1'b1; tick <= 1'b1;
            @(negedge clk);
            frame <= 1'b0; tick <= 1'b0;
            repeat (2558) @(negedge clk);
        end
        repeat (200) @(negedge clk);
        $display("RESULT: win_go_checks=%0d bad=%0d locked=%0d run=%0d", checks, bad, locked, run);
        if ((bad == 0) && (checks > 50)) $display("RESULT: PASS");
        else                                        $display("RESULT: FAIL");
        $finish;
    end
endmodule

`default_nettype wire
~~~

## `rtl/tb_spi_mode.v`

~~~verilog
// SPI init test: fixed dual-mono. The same 4-frame MONO sequence (02H/01H/00H/00H+MUTEN)
// must be written to chip A (CSN J3.18) and then to chip B (CSN J5.5).
// The bench decodes the 16-bit command frames (MSB first, latched on CCLK rise) per CSN.
// T26 in regression.py. HP/PDN shortened for simulation only; the command bytes are
// the product values.
`timescale 1ns/1ps

module tb_spi_mode;
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst = 1;

    wire pd, cs_a, cs_b, sclk, mosi, done;

    spi_init #(.HP(2), .PDN_LO(10), .PDN_HI(50)) dut (
        .clk(clk), .rst(rst),
        .pd_n(pd), .cs_n(cs_a), .cs_n_b(cs_b), .sclk(sclk), .mosi(mosi), .done(done)
    );

    reg [15:0] sh = 16'd0;
    reg [15:0] fa [0:3];
    reg [15:0] fb [0:3];
    integer na = 0, nb = 0;
    reg sta = 1'b0, stb = 1'b0;

    always @(negedge cs_a) begin sta <= 1'b1; sh <= 16'd0; end
    always @(negedge cs_b) begin stb <= 1'b1; sh <= 16'd0; end
    always @(posedge sclk) if (!cs_a || !cs_b) sh <= {sh[14:0], mosi};
    always @(posedge cs_a) if (sta) begin fa[na] <= sh; na <= na + 1; end
    always @(posedge cs_b) if (stb) begin fb[nb] <= sh; nb <= nb + 1; end

    reg oka, okb;

    initial begin
        repeat (4) @(posedge clk);
        @(negedge clk);
        rst = 0;
        while (!done) @(posedge clk);
        oka = (na == 4) && (fa[0] == 16'h0240) && (fa[1] == 16'h0100) &&
              (fa[2] == 16'h0020) && (fa[3] == 16'h0021);
        okb = (nb == 4) && (fb[0] == 16'h0240) && (fb[1] == 16'h0100) &&
              (fb[2] == 16'h0020) && (fb[3] == 16'h0021);
        $display("CHIP-L n=%0d frames %04h %04h %04h %04h  %s", na,
                 fa[0], fa[1], fa[2], fa[3], oka ? "PASS" : "FAIL");
        $display("CHIP-R n=%0d frames %04h %04h %04h %04h  %s", nb,
                 fb[0], fb[1], fb[2], fb[3], okb ? "PASS" : "FAIL");
        $display("RESULT: %s", (oka && okb) ? "PASS" : "FAIL");
        $finish;
    end

    initial begin
        #2000000;
        $display("TIMEOUT na=%0d nb=%0d done=%0d", na, nb, done);
        $display("RESULT: FAIL");
        $finish;
    end
endmodule
~~~

## `rtl/tb_test_gen.v`

~~~verilog
// TB for test_gen NCO — dumps j3_out (top byte) and phase top bits per clock.
// Compare in Python bit-exact vs sine_rom_body reference + accumulator model.

`timescale 1ns/1ps

module tb_test_gen;
reg clk = 0;
always #10 clk = ~clk;   // 50 MHz

wire [7:0] j3_out;
wire [9:0] dbg_addr;

test_gen dut (
    .clk(clk),
    .j3_out(j3_out)
);

assign dbg_addr = dut.phase[31:22];

integer f;
integer i;
initial begin
    f = $fopen("tb_out.txt", "w");
    // wait 3 clocks, then dump 2 full periods (1024 clocks)
    for (i = 0; i < 3; i = i + 1) @(posedge clk);
    for (i = 0; i < 1024; i = i + 1) begin
        @(posedge clk);
        $fwrite(f, "%0d %0d\n", dbg_addr, j3_out);
    end
    $fclose(f);
    $finish;
end
endmodule
~~~

## `rtl/tb_top_lr.v`

~~~verilog
`timescale 1ns/1ps
// T20: dac_top glue with the REAL feed handshake (pend_l/pend_r, feed_pcm switches to R one
// clock after L is accepted) -> dt_chain -> 2x cic128(R=32) -> pcm_mon. MODE 0: L = R
// (identical tone), MODE 1: R = -L. Checks: stage-0 history per channel (catches H7: L written
// with R), k-stream L == R at equal index (MODE 0), monitor L == R (MODE 0) / L + R ~ 0 (MODE 1),
// no CIC strobe coincidence, no pcm_mon queue error. MODE 2 (verifier H7b): R = -L and the
// gain changes EVERY tick (fade ramp through SCALE=1): stage-0 write must use the gain
// latched at the handshake of that sample.
module tb;
  reg clk=0, rst=1; always #4.43 clk=~clk;
  reg [11:0] tick=0; wire fs_tick=(tick==0);
  reg pend_l=0, pend_r=0; integer n=0;
  wire pcm_ready; wire feed_ch=~pend_l; wire feed_valid=(pend_l|pend_r)&pcm_ready;
  reg signed [23:0] sl=0, sr=0;
  reg [17:0] gain_w = 18'd87556;
  wire signed [23:0] feed_pcm = feed_ch ? sr : sl;
  wire signed [7:0] k_out; wire k_valid,k_ch,ovf,sat;
  dt_chain #(.MS(10)) chain(.clk(clk),.rst(rst),.pcm_valid(feed_valid),.pcm_ch(feed_ch),.pcm(feed_pcm),
    .gain(gain_w),.pcm_ready(pcm_ready),.k_out(k_out),.k_valid(k_valid),.k_ch(k_ch),
    .dbg_iv(),.dbg_ich(),.dbg_xint(),.dbg_v0(),.dbg_v1(),.ovf(ovf),.sdm_sat(sat));
  wire signed [23:0] cl, cr; wire csl, csr;
  cic128 #(.N(4),.R(32),.OS(16)) cicl(.clk(clk),.rst(rst),.k(k_out[6:0]),.k_stb(k_valid&~k_ch),.pcm(cl),.pcm_stb(csl));
  cic128 #(.N(4),.R(32),.OS(16)) cicr(.clk(clk),.rst(rst),.k(k_out[6:0]),.k_stb(k_valid&k_ch),.pcm(cr),.pcm_stb(csr));
  wire signed [23:0] ml, mr; wire mv, merr;
  pcm_mon mon(.clk(clk),.rst(rst),.in_valid(csl|csr),.in_ch(csr),.in_data(csr?cr:cl),.out_valid(mv),.out_l(ml),.out_r(mr),.err(merr));
  // reference: expected stage-0 sample = sat26((x26*gain + 65536) >>> 17)
  function signed [25:0] g26(input signed [23:0] x, input [17:0] g);
    reg signed [44:0] p; begin p = $signed({x,2'b00}) * $signed({1'b0,g}); g26 = (p + 45'sd65536) >>> 17; end
  endfunction
  reg [17:0] lat_gl, lat_gr; integer ndg = 0;
  reg signed [23:0] lat_l, lat_r; integer bad0=0, nw=0, coin=0, nmon=0, badm=0, maxd=0, d;
  // the sample a channel was fed with = feed_pcm at the handshake
  always @(posedge clk) if (feed_valid) begin if (feed_ch) begin lat_r <= feed_pcm; lat_gr <= gain_w; end else begin lat_l <= feed_pcm; lat_gl <= gain_w; end end
  // The gain product is registered at the S_10 edge, so gsatv is the CURRENT sample's
  // product during S_11 (checking at S_10 compared the previous sample's product - the
  // check was stale since the S_9..S_12 gain states were added).
  always @(posedge clk) if (chain.interp.s0.st==4'd11) begin
    nw = nw + 1;
    if (chain.interp.s0.wch_d && lat_gr != lat_gl) ndg = ndg + 1;
    if (chain.interp.s0.gsatv !== g26(chain.interp.s0.wch_d ? lat_r : lat_l, chain.interp.s0.wch_d ? lat_gr : lat_gl)) bad0 = bad0 + 1;
  end
  // k-stream: per-channel sequences
  reg signed [7:0] kl [0:200000]; reg signed [7:0] kr [0:200000]; integer nkl=0, nkr=0, i, kbad=0;
  always @(posedge clk) if (k_valid) begin if (k_ch) begin kr[nkr]=k_out; nkr=nkr+1; end else begin kl[nkl]=k_out; nkl=nkl+1; end end
  always @(posedge clk) begin
    if (csl & csr) coin = coin + 1;
    if (mv) begin
      nmon = nmon + 1;
      d = (`MODE == 0) ? (ml - mr) : (ml + mr); if (d < 0) d = -d;
      if (nmon > 20) begin if (d > maxd) maxd = d; if (d > `TOL) badm = badm + 1; end
    end
  end
  always @(posedge clk) if (!rst && `MODE==2 && tick==12'd50) gain_w <= gain_w ^ 18'd4096;  // between L and R of a tick
  always @(posedge clk) if (!rst) begin
    tick <= (tick==2559)?0:tick+1;
    pend_l <= fs_tick | (pend_l & ~(feed_valid & ~feed_ch));
    pend_r <= fs_tick | (pend_r & ~(feed_valid &  feed_ch));
    if (fs_tick) begin
      sl <= $rtoi(0.5*8388607.0*$sin(6.283185307179586*997.0*n/44100.0));
      if (`MODE==2) gain_w <= (gain_w >= 18'd120000) ? 18'd1000 : gain_w + 18'd997;   // ramp, stays < 2^17 (gain is signed Q1.17)
      sr <= (`MODE==0 ? 1 : -1) * $rtoi(0.5*8388607.0*$sin(6.283185307179586*997.0*n/44100.0));
      n <= n+1;
    end
  end
  initial begin
    repeat(5) @(posedge clk); rst=0;
    repeat(`NCYC) @(posedge clk);
    if (`MODE == 0) for (i = 200; i < ((nkl < nkr) ? nkl : nkr) - 10; i = i + 1) if (kl[i] !== kr[i]) kbad = kbad + 1;
    $display("MODE %0d: stage0 writes %0d (R with gain != L: %0d), wrong %0d | k L/R %0d/%0d, mismatches %0d | mon pairs %0d, bad %0d (max |d| %0d) | cic coincid %0d | merr %0d ovf %0d sat %0d",
      `MODE, nw, ndg, bad0, nkl, nkr, kbad, nmon, badm, maxd, coin, merr, ovf, sat);
    if (bad0==0 && nw>100 && (`MODE!=2 || ndg>100) && kbad==0 && badm==0 && nmon>100 && coin==0 && merr==0 && ovf==0 && sat==0)
      $display("RESULT: PASS"); else $display("RESULT: FAIL");
    $finish;
  end
endmodule
~~~

## `rtl/asrc/tb_asrc_fd.v`

~~~verilog
// ============================================================================
//  tb_asrc_fd — DC gain invariant for the ASRC v2 core
//
//  For a constant input y = DC * (sum of the phase's coefficients) / 2^17 and the
//  coefficients sum to 2^17, so every phase and every kernel must reproduce the
//  constant. This catches address arithmetic, phase interpolation and pipeline
//  timing - the failures that leave the core silent or noisy on hardware.
// ============================================================================
`timescale 1ns/1ps

module tb_asrc_fd;
    localparam signed [25:0] DC = 26'sd8388608;   // 0.25 of full scale in Q1.25

    reg clk = 0;
    always #4.429 clk = ~clk;

    reg                rst = 1;
    reg                wr_en = 0;
    reg                wr_ch = 0;
    reg signed [25:0]  wr_data = 0;
    reg                start = 0;
    reg                ch = 0;
    reg  [1:0]         ksel = 0;
    reg  [8:0]         n0 = 0;
    reg  [7:0]         mu_q = 0;

    wire signed [25:0] out_data;
    wire               out_valid, busy;

    asrc_fd dut (.clk(clk), .rst(rst), .wr_en(wr_en), .wr_ch(wr_ch), .wr_data(wr_data),
                 .start(start), .ch(ch), .ksel(ksel), .n0(n0), .mu_q(mu_q),
                 .out_data(out_data), .out_valid(out_valid), .busy(busy));

    integer errors = 0;
    integer k, p, f, i;

    reg signed [25:0] y;
    reg ok;

    task one_output(input [1:0] ks, input [7:0] mu, output signed [25:0] yy, output o);
        begin
            ksel  = ks;
            mu_q  = mu;
            n0    = 9'd0;
            ch    = 1'b0;
            @(negedge clk); start = 1'b1;
            @(negedge clk); start = 1'b0;
            i = 0;
            while ((out_valid !== 1'b1) && (i < 4000)) begin
                @(posedge clk);
                i = i + 1;
            end
            o  = (out_valid === 1'b1);
            yy = out_data;
            @(posedge clk);
        end
    endtask

    initial begin
        repeat (5) @(posedge clk);
        @(negedge clk); rst = 0;

        for (i = 0; i < 260; i = i + 1) begin
            wr_en = 1; wr_ch = 0; wr_data = DC;
            @(negedge clk);
            wr_en = 0;
            @(negedge clk);
        end
        wr_en = 0;
        repeat (4) @(posedge clk);

        for (k = 0; k < 3; k = k + 1) begin
            for (p = 0; p < 16; p = p + 1) begin
                for (f = 0; f < 16; f = f + 5) begin
                    one_output(k[1:0], {p[3:0], f[3:0]}, y, ok);
                    if (f == 0)
                        $display("dbg k=%0d p=%0d acc_a=%0d acc_b=%0d y=%0d",
                                 k, p, dut.acc_a, dut.acc_b, y);
                    if (!ok) begin
                        $display("FAIL: no out_valid (ksel=%0d phase=%0d frac=%0d)", k, p, f);
                        errors = errors + 1;
                    end else if (^y === 1'bx) begin
                        $display("FAIL: X on the output (ksel=%0d phase=%0d frac=%0d)", k, p, f);
                        errors = errors + 1;
                    end else if (y > DC + 1024 || y < DC - 1024) begin
                        $display("FAIL: ksel=%0d phase=%0d frac=%0d -> y=%0d (expect %0d)",
                                 k, p, f, y, DC);
                        errors = errors + 1;
                    end
                end
            end
        end

        if (errors == 0)
            $display("RESULT: PASS (DC gain 1.000 for 3 kernels x 16 phases x 4 fractions)");
        else
            $display("RESULT: FAIL (%0d errors)", errors);
        $finish;
    end

    initial begin
        #4000000;
        $display("RESULT: FAIL (timeout)");
        $finish;
    end
endmodule
~~~

## `rtl/asrc/tb_asrc_fd_b.v`

~~~verilog
`timescale 1ns/1ps
// asrc_fd rev B test (verifier): for each of 5 histories (3 ramps, random full scale, sine)
// write L = H[i], R = H[(i+2)%5] (256 each), then request outputs for 3 kernels x n0 x mu
// and compare bit-exactly with gen_fd_vectors.py (ROM + RTL formula). Ramps also checked
// against the ideal y = S*(n0 + k0 + mu) +- 3000 LSB.
module tb_asrc_fd_b;
  reg clk=0; always #4.429 clk=~clk;
  reg rst=1, wr_en=0, wr_ch=0, start=0, ch=0; reg signed [25:0] wr_data=0;
  reg [1:0] ksel=0; reg [8:0] n0=0; reg [7:0] mu_q=0;
  wire signed [25:0] y; wire yv, busy;
  asrc_fd dut(.clk(clk), .rst(rst), .wr_en(wr_en), .wr_ch(wr_ch), .wr_data(wr_data),
    .start(start), .ch(ch), .ksel(ksel), .n0(n0), .mu_q(mu_q), .out_data(y), .out_valid(yv), .busy(busy));
  integer Hf [0:1279]; integer tv;
  integer fh, fv, r, i, m, hi0, c, hi, ks, nn, mu, ey, ei, err=0, lerr=0, nv=0, cur=-1, maxd=0, d;
  initial begin
    fh=$fopen("fd_hist.txt","r");
    for (i=0;i<1280;i=i+1) begin r=$fscanf(fh,"%d",tv); Hf[i]=tv; end
    fv=$fopen("fd_vec.txt","r");
    repeat(5) @(posedge clk); @(negedge clk); rst=0;
    while (!$feof(fv)) begin
      r=$fscanf(fv,"%d %d %d %d %d %d %d %d\n",hi0,c,hi,ks,nn,mu,ey,ei);
      if (r==8) begin
        if (hi0 != cur) begin                       // load L = H[hi0], R = H[(hi0+2)%5]
          cur=hi0;
          for (m=0;m<256;m=m+1) begin
            @(negedge clk); wr_en=1; wr_ch=0; wr_data=Hf[hi0*256+m];
            @(negedge clk); wr_en=1; wr_ch=1; wr_data=Hf[((hi0+2)%5)*256+m];
          end
          @(negedge clk); wr_en=0;
        end
        @(negedge clk); ksel=ks; n0=nn; mu_q=mu; ch=c; start=1;
        @(negedge clk); start=0;
        i=0; while (!yv && i<5000) begin @(negedge clk); i=i+1; end
        if (y !== ey[25:0]) begin err=err+1; if (err<=6) $display("MISMATCH hist=%0d ch=%0d ks=%0d n0=%0d mu=%0d: got %0d exp %0d", hi, c, ks, nn, mu, y, ey); end
        if (hi < 3) begin d = y - ei; if (d<0) d=-d; if (d>maxd) maxd=d; if (d > 3000) lerr=lerr+1; end
        nv=nv+1;
      end
    end
    $display("asrc_fd: %0d outputs, bit-exact errors=%0d, ramp |y-ideal| max=%0d LSB (limit 3000), ramp fails=%0d", nv, err, maxd, lerr);
    $display("RESULT: %s", (err==0 && lerr==0 && nv>0) ? "PASS" : "FAIL");
    $finish;
  end
endmodule
~~~

## `rtl/asrc/tb_asrc_hb.v`

~~~verilog
`timescale 1ns/1ps
// asrc_hb rev B self-check: golden/hb<ST>_in.txt -> asrc_hb -> compare golden/hb<ST>_out.txt
`ifndef ST
`define ST 2
`endif
module tb_asrc_hb;
  localparam integer L  = (`ST==1) ? 100 : (`ST==2) ? 18 : 14;
  localparam integer AW = (`ST==1) ? 6   : (`ST==2) ? 4  : 3;
  reg clk = 0; always #5 clk = ~clk;
  reg rst = 1, in_valid = 0;
  reg signed [25:0] in_data = 0;
  wire in_ready, out_valid; wire signed [25:0] out_data;
  reg out_ready = 1;
  wire [AW-1:0] ca; wire signed [26:0] cd;
  asrc_hb #(.L(L), .AW(AW)) dut(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data),
    .in_ready(in_ready), .out_valid(out_valid), .out_data(out_data), .out_ready(out_ready),
    .caddr(ca), .coef(cd));
  generate if (`ST==1) begin : g1 asrc_coef_1 rom(.addr(ca), .data(cd)); end
  else if (`ST==2) begin : g2 asrc_coef_2 rom(.addr(ca), .data(cd)); end
  else begin : g3 asrc_coef_3 rom(.addr(ca), .data(cd)); end endgenerate
  integer fi, fo, r, n_out = 0, err = 0, xi, yi, nin = 0;
  initial begin
    fi = $fopen(`GIN, "r"); fo = $fopen(`GOUT, "r");
    if (fi == 0 || fo == 0) begin $display("ERROR: golden files missing"); $finish; end
    repeat (4) @(posedge clk); @(negedge clk); rst = 0;
    while (!$feof(fi)) begin
      r = $fscanf(fi, "%d\n", xi);
      if (r == 1) begin
        while (!in_ready) @(negedge clk);
        in_data = xi[25:0]; in_valid = 1; nin = nin + 1;
        @(negedge clk); in_valid = 0;
      end
    end
    while (n_out < 2*nin) @(negedge clk);
    $display("asrc_hb ST%0d (L=%0d): inputs=%0d outputs=%0d errors=%0d", `ST, L, nin, n_out, err);
    $display("RESULT: %s", (err == 0 && n_out == 2*nin) ? "PASS" : "FAIL");
    $finish;
  end
  always @(negedge clk) if (!rst && out_valid) begin
    r = $fscanf(fo, "%d\n", yi);
    if (out_data !== yi[25:0]) begin err = err + 1; if (err <= 5) $display("MISMATCH #%0d got %0d exp %0d", n_out, out_data, yi); end
    n_out = n_out + 1;
  end
endmodule
~~~

## `rtl/asrc/tb_asrc_hb_bp.v`

~~~verilog
`timescale 1ns/1ps
// asrc_hb rev B self-check: golden/hb<ST>_in.txt -> asrc_hb -> compare golden/hb<ST>_out.txt
`ifndef ST
`define ST 2
`endif
module tb_asrc_hb;
  localparam integer L  = (`ST==1) ? 100 : (`ST==2) ? 18 : 14;
  localparam integer AW = (`ST==1) ? 6   : (`ST==2) ? 4  : 3;
  reg clk = 0; always #5 clk = ~clk;
  reg rst = 1, in_valid = 0;
  reg signed [25:0] in_data = 0;
  wire in_ready, out_valid; wire signed [25:0] out_data;
  reg out_ready = 1;
`ifdef BP
  always @(posedge clk) out_ready <= ($random & 3) != 0;   // back-pressure 25 %
`endif
  wire [AW-1:0] ca; wire signed [26:0] cd;
  asrc_hb #(.L(L), .AW(AW)) dut(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data),
    .in_ready(in_ready), .out_valid(out_valid), .out_data(out_data), .out_ready(out_ready),
    .caddr(ca), .coef(cd));
  generate if (`ST==1) begin : g1 asrc_coef_1 rom(.addr(ca), .data(cd)); end
  else if (`ST==2) begin : g2 asrc_coef_2 rom(.addr(ca), .data(cd)); end
  else begin : g3 asrc_coef_3 rom(.addr(ca), .data(cd)); end endgenerate
  integer fi, fo, r, n_out = 0, err = 0, xi, yi, nin = 0;
  initial begin
    fi = $fopen(`GIN, "r"); fo = $fopen(`GOUT, "r");
    if (fi == 0 || fo == 0) begin $display("ERROR: golden files missing"); $finish; end
    repeat (4) @(posedge clk); @(negedge clk); rst = 0;
    while (!$feof(fi)) begin
      r = $fscanf(fi, "%d\n", xi);
      if (r == 1) begin
        while (!in_ready) @(negedge clk);
        in_data = xi[25:0]; in_valid = 1; nin = nin + 1;
        @(negedge clk); in_valid = 0;
      end
    end
    while (n_out < 2*nin) @(negedge clk);
    $display("asrc_hb ST%0d (L=%0d): inputs=%0d outputs=%0d errors=%0d", `ST, L, nin, n_out, err);
    $display("RESULT: %s", (err == 0 && n_out == 2*nin) ? "PASS" : "FAIL");
    $finish;
  end
  always @(negedge clk) if (!rst && out_valid && out_ready) begin
    r = $fscanf(fo, "%d\n", yi);
    if (out_data !== yi[25:0]) begin err = err + 1; if (err <= 5) $display("MISMATCH #%0d got %0d exp %0d", n_out, out_data, yi); end
    n_out = n_out + 1;
  end
endmodule
~~~

## `rtl/asrc/tb_asrc_lag.v`

~~~verilog
`timescale 1ns/1ps
// Lagrange (Farrow) self-check against golden/lag_*.txt from asrc_model.py
module tb_asrc_lag;
  reg clk = 0; always #5 clk = ~clk;
  reg rst = 1, start = 0;
  reg signed [25:0] d0=0,d1=0,d2=0,d3=0,d4=0,d5=0;
  reg [23:0] mu = 0;
  wire signed [25:0] y; wire done;
  asrc_lag dut(.clk(clk), .rst(rst), .start(start), .d0(d0), .d1(d1), .d2(d2), .d3(d3),
    .d4(d4), .d5(d5), .mu(mu), .y(y), .done(done));
  integer fi, fo, i, n = 0, err = 0;
  integer a,b,c,dd,e,f,mv, exp_y;
  initial begin
    fi = $fopen("golden/lag_in.txt", "r");
    fo = $fopen("golden/lag_out.txt", "r");
    repeat (3) @(posedge clk); @(negedge clk); rst = 0;
    for (i = 0; i < 300; i = i + 1) begin
      if ($fscanf(fi, "%d %d %d %d %d %d %d\n", a,b,c,dd,e,f,mv) != 7) begin
        $display("ERROR: lag_in EOF"); $finish; end
      d0 = a; d1 = b; d2 = c; d3 = dd; d4 = e; d5 = f; mu = mv;
      start = 1; @(negedge clk); start = 0;
      @(posedge done); @(negedge clk);
      if ($fscanf(fo, "%d\n", exp_y) != 1) begin $display("ERROR: lag_out EOF"); $finish; end
      if (y !== exp_y[25:0]) begin
        err = err + 1;
        if (err <= 10) $display("MISMATCH #%0d got %0d exp %0d", n, y, exp_y);
      end
      n = n + 1;
    end
    $display("asrc_lag: outputs=%0d errors=%0d", n, err);
    $display("RESULT: %s", (err == 0) ? "PASS" : "FAIL");
    $finish;
  end
endmodule
~~~

## `rtl/asrc/tb_asrc_lag_lat.v`

~~~verilog
module tbl; reg clk=0; always #5 clk=~clk; reg rst=1,start=0; wire done; wire signed [25:0] y; integer t0;
asrc_lag u(.clk(clk),.rst(rst),.start(start),.d0(26'sd1),.d1(26'sd2),.d2(26'sd3),.d3(26'sd4),.d4(26'sd5),.d5(26'sd6),.mu(24'd8388608),.y(y),.done(done));
initial begin #22 rst=0; @(negedge clk) start=1; t0=$time; @(negedge clk) start=0; @(posedge done); $display("latency start->done = %0d clk", ($time-t0)/10); $finish; end endmodule
~~~

## `rtl/asrc/tb_asrc_tick.v`

~~~verilog
`timescale 1ns/1ps
// Closed-loop tick-mode test (verifier): asrc_servo + asrc_core_t vs asrc_tick_model golden.
// Frames/samples from golden_tick/tick_frames.txt (cycle, L, R), ticks every 2560 clk from T0.
`ifndef NTICK
`define NTICK 5200
`endif
module tb_asrc_tick;
  reg clk=0; always #4.429 clk=~clk;
  reg rst=1;
  reg frame=0, tick=0;
  wire win_go, run, locked, geared, rate_ok, timeout;
  wire [15:0] n_o; wire [23:0] mu_o; wire signed [55:0] e_o, R_o;
  reg in_valid=0, in_ch=0; reg signed [25:0] in_data=0; wire in_ready;
  wire signed [25:0] out_l, out_r; wire out_valid, udf, ovf, late, dbg_dense;
  wire signed [15:0] slack_l; wire [7:0] udf_n, ovf_n;

  asrc_servo #(.LOCK_N(400), .GEAR_N(1500), .ACQ_LOG2(6)) srv(.clk(clk), .rst(rst), .frame(frame), .tick(tick),
    .win_go(win_go), .n_o(n_o), .mu_o(mu_o), .run(run), .locked(locked), .geared(geared),
    .rate_ok(rate_ok), .timeout(timeout), .e_o(e_o), .R_o(R_o));
  asrc_core_t core(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data), .in_ch(in_ch),
    .in_ready(in_ready), .tick(tick), .win_go(win_go), .n_i(n_o), .mu_i(mu_o), .err_clr(1'b0), .en(run), .udf_n(udf_n), .ovf_n(ovf_n),
    .out_l(out_l), .out_r(out_r), .out_valid(out_valid), .udf(udf), .ovf(ovf), .late(late),
    .slack_l(slack_l), .dbg_dense(dbg_dense));

  localparam integer NF = 6000, T0 = 500, TICK = 2560;
  reg [39:0] Fc [0:NF-1]; reg signed [25:0] Lx [0:NF-1], Rx [0:NF-1];
  integer nf=0, fi=0, fd, r, a, b, c, go, gi, gl, gr, nout=0, err=0, ti=-1, lock_t=-1, gear_t=-1;
  integer smin=99999, smax=-99999;
  reg signed [25:0] qd [0:15]; reg qc [0:15]; integer qh=0, qt=0;
  reg [8*200:1] line;
  reg in_ready_q = 0; always @(posedge clk) in_ready_q <= in_ready & in_valid;

  initial begin
    fd=$fopen("golden_tick/tick_frames.txt","r");
    while (!$feof(fd) && nf < NF) begin r=$fscanf(fd,"%d %d %d\n",a,b,c); if (r==3) begin Fc[nf]=a; Lx[nf]=b; Rx[nf]=c; nf=nf+1; end end
    go=$fopen("golden_tick/tick_out.txt","r"); r=$fgets(line, go);
    r=$fscanf(go,"%d %d %d\n",gi,gl,gr);
    repeat(3) @(posedge clk); @(negedge clk); rst=0;
  end

  // events on the servo's own time base (tcnt == clk cycle index after reset)
  wire [39:0] tc = srv.tcnt;
  reg gapped = 0; integer to_seen = 0, rerun_t = -1, lock2_t = -1;
`ifdef GAP0
  always @(posedge clk) if (!rst && fi == `GAP0 && !gapped) begin fi = `GAP0 + `GAPN; gapped = 1; end
`endif
  always @(posedge clk) if (!rst && timeout && gapped) to_seen = 1;
  always @(posedge clk) if (!rst && tick && to_seen && run && rerun_t < 0) rerun_t = ti;
  always @(posedge clk) if (!rst && tick && rerun_t > 0 && locked && lock2_t < 0) lock2_t = ti;
  always @(negedge clk) if (!rst) begin
    frame <= (fi < nf) && (tc == Fc[fi]);
    tick  <= (tc >= T0) && (((tc - T0) % TICK) == 0);
  end
  always @(posedge clk) if (!rst) begin
    if (frame) begin                                  // enqueue L, R of this frame
      qd[qt%16]=Lx[fi]; qc[qt%16]=1'b0; qt=qt+1;
      qd[qt%16]=Rx[fi]; qc[qt%16]=1'b1; qt=qt+1;
      fi=fi+1;
    end
    if (tick) begin
      ti=ti+1;
      if (locked && lock_t<0) lock_t=ti;
      if (geared && gear_t<0) gear_t=ti;
      if (ti == `NTICK) begin
        $display("tick test: ticks=%0d outputs=%0d errors=%0d | udf=%0d ovf=%0d late=%0d | locked@%0d geared@%0d rate_ok=%0d | slack L %0d..%0d",
                 ti, nout, err, udf, ovf, late, lock_t, gear_t, rate_ok, smin, smax);
`ifdef GAP0
        $display("gap test: timeout seen=%0d, re-preset at tick %0d, re-locked at tick %0d | now udf=%0d ovf=%0d late=%0d | events udf_n=%0d ovf_n=%0d",
                 to_seen, rerun_t, lock2_t, udf, ovf, late, udf_n, ovf_n);
        $display("RESULT: %s", (err==0 && to_seen && rerun_t > 0 && lock2_t > 0 && !udf && !ovf && !late && ovf_n == 0) ? "PASS" : "FAIL");
`else
        $display("RESULT: %s", (err==0 && nout>0 && !udf && !ovf && !late) ? "PASS" : "FAIL");
`endif
        $finish;
      end
    end
  end
  // pusher: one word per handshake
  always @(negedge clk) if (!rst) begin
    if (in_valid && in_ready_q) begin in_valid=0; end
    if (!in_valid && qh != qt) begin in_data=qd[qh%16]; in_ch=qc[qh%16]; in_valid=1; qh=qh+1; end
  end
  // compare
  always @(posedge clk) if (!rst && win_go) begin #1; if (slack_l < smin) smin=slack_l; if (slack_l > smax) smax=slack_l; end
  always @(negedge clk) if (!rst && out_valid && !gapped) begin
    if (gi != ti || out_l !== gl[25:0] || out_r !== gr[25:0]) begin
      err=err+1; if (err<=5) $display("MISMATCH tick %0d: got %0d %0d | golden tick %0d: %0d %0d", ti, out_l, out_r, gi, gl, gr);
    end
    nout=nout+1;
    r=$fscanf(go,"%d %d %d\n",gi,gl,gr);
  end
endmodule
~~~

## `rtl/asrc/tb_asrc_top.v`

~~~verilog
`timescale 1ns/1ps
module tb_asrc_top;
  reg clk=0; always #5 clk=~clk;
  reg rst=1, in_valid=0; reg signed [25:0] in_data=0;
  wire in_ready, out_valid, dbg_dense;
  wire signed [25:0] out_data;
  localparam [45:0] R = 46'd19147957599364;   // 16*48/44.1*2^40 (golden header)
  asrc_top dut(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data), .in_ready(in_ready),
    .R(R), .out_data(out_data), .out_valid(out_valid), .dbg_dense(dbg_dense));
  integer fi, fo, r, xi, n=0, nd=0;
  initial begin
    fi = $fopen("golden/resample_x.txt", "r");
    fo = $fopen("asrc_top_dump.txt", "w");
    if (fi == 0) begin $display("ERROR: no input file"); $finish; end
    repeat (4) @(posedge clk); @(negedge clk); rst = 0;
    while (!$feof(fi)) begin
      r = $fscanf(fi, "%d\n", xi);
      if (r == 1) begin
        while (!in_ready) @(negedge clk);
        in_data = xi[25:0]; in_valid = 1;
        @(negedge clk); in_valid = 0;
      end
    end
    repeat (200000) @(negedge clk);
    $fclose(fo);
    $display("asrc_top: outputs=%0d dense=%0d W=%0d phi=%0d", n, nd, dut.W, dut.phi);
    $finish;
  end
  always @(posedge clk) if (dbg_dense) nd = nd + 1;
  always @(negedge clk) if (out_valid) begin
    $fwrite(fo, "%0d %0d %0d %0d %0d %0d %0d %0d %0d\n",
      dut.dbg_n, dut.dbg_mu, dut.dbg_w[0], dut.dbg_w[1], dut.dbg_w[2], dut.dbg_w[3], dut.dbg_w[4], dut.dbg_w[5], out_data);
    n = n + 1;
  end
endmodule
~~~

## `rtl/asrc/tb_asrc_top_chk.v`

~~~verilog
`timescale 1ns/1ps
// Self-checking asrc_top tb (verifier): golden/resample_x.txt -> asrc_top -> compare every
// output (mu, d0..d5, y; n modulo 2^32 relative to OFS) with golden/resample_trace.txt.
//   iverilog -g2012 [-DOFS=4294966296] -o t.vvp tb_asrc_top_chk.v asrc_top.v asrc_hb.v ...
`ifndef OFS
`define OFS 0
`endif
module tb_asrc_top_chk;
  reg clk=0; always #5 clk=~clk;
  reg rst=1, in_valid=0; reg signed [25:0] in_data=0;
  wire in_ready, out_valid, dbg_dense; wire signed [25:0] out_data;
  localparam [45:0] R = 46'd19147957599364;   // 16*48/44.1*2^40 (golden header)
  asrc_top #(.OFS(`OFS)) dut(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data), .in_ready(in_ready),
    .R(R), .out_data(out_data), .out_valid(out_valid), .dbg_dense(dbg_dense));
  integer fi, fg, r, xi, n=0, err=0, gn, gmu, g0, g1, g2, g3, g4, g5, gy, ngold=0;
  reg [8*200:1] line;
  wire [31:0] nrel = dut.dbg_n - `OFS;                   // modulo 2^32
  initial begin
    fi = $fopen("golden/resample_x.txt", "r"); fg = $fopen("golden/resample_trace.txt", "r");
    if (fi == 0 || fg == 0) begin $display("ERROR: golden files missing"); $finish; end
    r = $fgets(line, fg);                                   // header
    repeat (4) @(posedge clk); @(negedge clk); rst = 0;
    while (!$feof(fi)) begin
      r = $fscanf(fi, "%d\n", xi);
      if (r == 1) begin while (!in_ready) @(negedge clk); in_data = xi[25:0]; in_valid = 1; @(negedge clk); in_valid = 0; end
    end
    repeat (200000) @(negedge clk);
    $display("asrc_top OFS=%0d: outputs=%0d errors=%0d", `OFS, n, err);
    $display("RESULT: %s", (err == 0 && n == 368) ? "PASS" : "FAIL");
    $finish;
  end
  always @(negedge clk) if (out_valid) begin
    r = $fscanf(fg, "%d %d %d %d %d %d %d %d %d\n", gn, gmu, g0, g1, g2, g3, g4, g5, gy);
    if (r != 9 || nrel !== gn[31:0] || dut.dbg_mu !== gmu[23:0] ||
        dut.dbg_w[0] !== g0[25:0] || dut.dbg_w[1] !== g1[25:0] || dut.dbg_w[2] !== g2[25:0] ||
        dut.dbg_w[3] !== g3[25:0] || dut.dbg_w[4] !== g4[25:0] || dut.dbg_w[5] !== g5[25:0] || out_data !== gy[25:0]) begin
      err = err + 1;
      if (err <= 5) $display("MISMATCH out #%0d: n=%0d mu=%0d y=%0d | golden n=%0d mu=%0d y=%0d", n, nrel, dut.dbg_mu, out_data, gn, gmu, gy);
    end
    n = n + 1;
  end
endmodule
~~~

## `rtl/asrc/tb_asrc_top_s.v`

~~~verilog
`timescale 1ns/1ps
module tb_asrc_top_s;
  reg clk=0; always #5 clk=~clk;
  reg rst=1, in_valid=0, in_ch=0;
  reg signed [25:0] in_data=0;
  wire in_ready, out_valid, dbg_dense;
  wire signed [25:0] out_l, out_r;
  localparam [45:0] R = 46'd19147957599364;
  asrc_top_s dut(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data), .in_ch(in_ch),
    .in_ready(in_ready), .R(R), .out_l(out_l), .out_r(out_r), .out_valid(out_valid), .dbg_dense(dbg_dense));
  integer fi, ft, r, xi, exp, n=0, err=0;
  integer ng, mg, q0,q1,q2,q3,q4,q5, yg;
  initial begin
    fi=$fopen("golden/resample_x.txt","r"); ft=$fopen("golden/resample_trace_nd.txt","r");
    if (fi==0 || ft==0) begin $display("ERROR: golden missing"); $finish; end
    repeat(4) @(posedge clk); @(negedge clk); rst=0;
    while (!$feof(fi)) begin
      r=$fscanf(fi,"%d\n",xi);
      if (r==1) begin
        while(!in_ready) @(negedge clk);
        in_data=xi[25:0]; in_ch=0; in_valid=1; @(negedge clk); in_valid=0;
        while(!in_ready) @(negedge clk);
        in_data=xi[25:0]; in_ch=1; in_valid=1; @(negedge clk); in_valid=0;
      end
    end
    repeat(4000) @(negedge clk);
    $display("asrc_top_s: outputs=%0d L-errors=%0d", n, err);
    $display("RESULT: %s", (err==0 && n==368) ? "PASS" : "FAIL");
    $finish;
  end
  always @(negedge clk) if (!rst && out_valid) begin
    r = $fscanf(ft,"%d %d %d %d %d %d %d %d %d\n", ng, mg, q0, q1, q2, q3, q4, q5, yg);
    exp = yg;
    if (out_l !== exp[25:0] || out_r !== exp[25:0]) begin
      err=err+1;
      if (err<=6) $display("MISMATCH #%0d L=%0d R=%0d exp %0d", n, out_l, out_r, exp);
    end
    n=n+1;
  end
endmodule
~~~

## `rtl/asrc/tb_dec2_dc.v`

~~~verilog
`timescale 1ns/1ps
// asrc_dec2 DC gain check at the real word rate: 192k words/channel/s
module tb_dec2_dc;
    reg clk = 0;
    always #4.429 clk = ~clk;

    localparam signed [25:0] DIN = 26'sd8388608;   // 0.25 of 2^25
    localparam integer GAP = 294;                  // 112.896M / (2*192k) clk per word, both ch interleaved

    reg rst = 1;
    reg in_valid = 0;
    reg signed [25:0] in_data = 0;
    reg in_ch = 0;
    wire out_valid;
    wire signed [25:0] out_data;
    wire out_ch;

    asrc_dec2 dut(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data), .in_ch(in_ch),
                  .out_valid(out_valid), .out_data(out_data), .out_ch(out_ch), .out_ready(1'b1));

    integer n, k, g, cnt0 = 0, cnt1 = 0;
    integer sum0 = 0, sum1 = 0, min0 = 0, max0 = 0, min1 = 0, max1 = 0;
    reg skip = 1;

    initial begin
        repeat (20) @(posedge clk);
        @(negedge clk); rst = 0;
        for (n = 0; n < 3000; n = n + 1) begin
            for (k = 0; k < 2; k = k + 1) begin
                g = GAP;                       // one L/R pair per 2*GAP clocks
                while (g > 0) begin @(posedge clk); g = g - 1; end
                @(negedge clk);
                in_ch = k[0];
                in_data = DIN;
                in_valid = 1;
                @(negedge clk);
                in_valid = 0;
            end
            if (n == 2600) skip = 0;           // ignore the startup transient
        end
        repeat (4000) @(posedge clk);
        if (cnt0 > 0)
            $display("RESULT ch0 n=%0d mean=%0d min=%0d max=%0d (in=%0d)", cnt0, sum0/cnt0, min0, max0, DIN);
        if (cnt1 > 0)
            $display("RESULT ch1 n=%0d mean=%0d min=%0d max=%0d (in=%0d)", cnt1, sum1/cnt1, min1, max1, DIN);
        if (cnt0 > 0 && cnt1 > 0 && sum0/cnt0 == DIN && sum1/cnt1 == DIN)
            $display("RESULT DC GAIN = 1.000  PASS");
        else
            $display("RESULT DC GAIN MISMATCH  FAIL");
        $finish;
    end

    always @(posedge clk) if (out_valid && !skip) begin
        if (out_ch) begin
            if (cnt1 == 0) begin min1 = out_data; max1 = out_data; end
            if (out_data < min1) min1 = out_data;
            if (out_data > max1) max1 = out_data;
            sum1 = sum1 + out_data; cnt1 = cnt1 + 1;
        end else begin
            if (cnt0 == 0) begin min0 = out_data; max0 = out_data; end
            if (out_data < min0) min0 = out_data;
            if (out_data > max0) max0 = out_data;
            sum0 = sum0 + out_data; cnt0 = cnt0 + 1;
        end
    end
endmodule
~~~

## `rtl/asrc/tb_dec2_tone.v`

~~~verilog
`timescale 1ns/1ps
module tb;
  reg clk=0, rst=1; always #4.43 clk=~clk;
  reg iv=0, ich=0; reg signed [25:0] id=0;
  wire ov, och; wire signed [25:0] od;
  asrc_dec2 d(.clk(clk),.rst(rst),.in_valid(iv),.in_data(id),.in_ch(ich),.out_valid(ov),.out_data(od),.out_ch(och),.out_ready(1'b1));
  integer f, n; real A;
  always @(posedge clk) if (ov) $fwrite(f,"%0d %0d\n",och,od);
  initial begin
    f=$fopen(`OUT,"w"); A=0.5*33554431.0;
    repeat(5) @(posedge clk); rst<=0; repeat(5) @(posedge clk);
    for (n=0;n<4000;n=n+1) begin
      @(posedge clk); iv<=1; ich<=0; id<=$rtoi(A*$sin(6.283185307179586*`F*n/`FS));
      @(posedge clk); iv<=0;
      repeat(20) @(posedge clk);
      @(posedge clk); iv<=1; ich<=1; id<=$rtoi(A*$sin(6.283185307179586*`F*n/`FS));
      @(posedge clk); iv<=0;
      repeat(`P-24) @(posedge clk);
    end
    $fclose(f); $finish;
  end
endmodule
~~~

## `rtl/asrc/tb_feeder.v`

~~~verilog
`timescale 1ps/1ps
// asrc_feeder rev B integration test (verifier): real asynchronous I2S in -> rx -> servo ->
// core -> stream_ok supervision. Short servo params (LOCK_N 400, GEAR_N 1500, ACQ 2^6).
// Phases: lock -> stream_ok must open (after geared + UP_TICKS) -> dump 1024 output pairs
// -> stop the I2S clock -> stream_ok must close within 10 ticks.
// -DFS=96000.0 : out of range, stream_ok must never open (fs_ok = 0).
`ifndef OUTF
`define OUTF "feeder_out.txt"
`endif
`ifndef FS
`define FS 48000.0
`endif
module tb_feeder;
  localparam integer HCLK = 4429;
  localparam real TBCK = 1.0e12/(`FS*64.0);
  reg clk=0; always #(HCLK) clk=~clk;
  reg rst=1;
  reg bck=0, lrck=1, din=0, run_i2s=1;
  integer tc=0; reg tick=0;
  always @(posedge clk) begin tc <= rst ? 0 : tc + 1; tick <= !rst && (tc % 2560 == 2559); end
  wire signed [25:0] ol, orr; wire ov, sok; wire [15:0] st;
  asrc_feeder #(.LOCK_N(400), .GEAR_N(1500), .ACQ_LOG2(6), .UP_TICKS(50)) dut(
    .clk(clk), .rst(rst), .tick(tick), .bck_i(bck), .lrck_i(lrck), .din_i(din),
    .out_l(ol), .out_r(orr), .out_valid(ov), .stream_ok(sok),
    .dbg_locked(), .dbg_timeout(), .dbg_frame(), .dbg_status(st));
  // I2S master: sine L 997 Hz, R 7 kHz, 0.5 FS, 24 bit, 32 BCK/slot, jitter +-2 ns
  integer seed=3, n=0, k, ch; reg [23:0] w;
  // edges on an ABSOLUTE schedule: ideal time + bounded jitter (+-2 ns), no random walk
  real t0, tb_; integer hb;
  task at(input real t); begin if (t > $realtime) #(t - $realtime); end endtask
  initial begin
    repeat(5) @(posedge clk); rst=0; #(777777); t0=$realtime; hb=0;
    while (run_i2s) begin
      for (ch=0; ch<2; ch=ch+1) begin
        w = $rtoi(0.5*8388607.0*$sin(6.283185307179586*(ch ? 7000.0 : 997.0)*n/`FS));
        for (k=0;k<32;k=k+1) begin
          at(t0 + hb*TBCK/2.0 + ($random(seed)%2000)); bck=0; hb=hb+1;
          #(20000); lrck=ch; din=(k>=1 && k<=24) ? w[24-k] : 1'b0;
          at(t0 + hb*TBCK/2.0 + ($random(seed)%2000)); bck=1; hb=hb+1;
        end
      end
      n=n+1;
    end
  end
  integer ti=0, open_t=-1, close_t=-1, stop_t=-1, nd=0, fd;
  initial fd=$fopen(`OUTF,"w");
  always @(posedge clk) if (tick) begin
    ti=ti+1;
    if (ti % 200 == 0 || (ti > 62 && ti < 70)) $display("[tick %0d] st=%b e=%0d/2^16 R=%0d/2^16 lockcnt=%0d nrun=%0d slack=%0d", ti, st[15:4], dut.e_s >>> 24, dut.R_s >>> 24, dut.servo.lockcnt, dut.servo.nrun, dut.slack_l);
    if (sok && open_t<0) begin open_t=ti; $display("[tick %0d] stream_ok opened, status=%b", ti, st); end
    if (open_t>0 && stop_t<0 && nd>=1024) begin run_i2s=0; stop_t=ti; $display("[tick %0d] I2S stopped", ti); end
    if (stop_t>0 && !sok && close_t<0) begin close_t=ti; $display("[tick %0d] stream_ok closed (%0d ticks after stop), status=%b", ti, ti-stop_t, st); end
    if ((close_t>0 && ti>close_t+5) || ti>=3200) begin
`ifdef OOR
      $display("OOR fs=%0.0f: stream_ok opened=%0d status=%b (fs_ok bit 9)", `FS, open_t, st);
      $display("RESULT: %s", (open_t<0 && st[9]==1'b0) ? "PASS" : "FAIL");
`else
      $display("feeder fs=%0.0f: open@%0d dumped=%0d close after %0d ticks", `FS, open_t, nd, close_t-stop_t);
      $display("RESULT: %s", (open_t>0 && nd>=1024 && close_t>0 && close_t-stop_t<=10) ? "PASS" : "FAIL");
`endif
      $fclose(fd); $finish;
    end
  end
  always @(posedge clk) if (ov && sok && stop_t<0) begin #1; $fdisplay(fd, "%0d %0d %0d", ti, ol, orr); nd=nd+1; end
endmodule
~~~

## `rtl/asrc/tb_hb3s.v`

~~~verilog
`timescale 1ns/1ps
module tb_hb3s;
  reg clk=0; always #5 clk=~clk;
  reg rst=1, in_valid=0, in_ch=0;
  reg signed [25:0] in_data=0;
  wire in_ready, out_valid, out_ch;
  wire signed [25:0] out_data;
  wire [5:0] ca; wire signed [26:0] cd;
  asrc_hb3s #(.L(18), .AW(4)) dut(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data),
    .in_ch(in_ch), .in_ready(in_ready), .out_valid(out_valid), .out_ch(out_ch),
    .out_data(out_data), .out_ready(1'b1), .caddr(ca), .coef(cd));
  asrc_coef_2 rom(.addr(ca), .data(cd));
  reg signed [25:0] xl [0:999], xr [0:999];
  integer fl, fr, il=0, ir=0, i, r, n=0, err=0, xi;
  integer fo_l, fo_r, exp;
  initial begin
    fl=$fopen("golden/hb2_in.txt","r"); fo_l=$fopen("golden/hb2s_L_out.txt","r"); fo_r=$fopen("golden/hb2s_R_out.txt","r");
    for (i=0;i<400;i=i+1) begin r=$fscanf(fl,"%d\n",xi); xl[i]=xi; xr[i]=i*1000; end
    repeat(4) @(posedge clk); @(negedge clk); rst=0;
    for (i=0;i<400;i=i+1) begin
      while(!in_ready) @(negedge clk);
      in_data=xl[i]; in_ch=0; in_valid=1; @(negedge clk); in_valid=0;
      while(!in_ready) @(negedge clk);
      in_data=xr[i]; in_ch=1; in_valid=1; @(negedge clk); in_valid=0;
    end
    repeat(1000) @(negedge clk);
    $display("stereo hb3s: outputs=%0d errors=%0d", n, err);
    $display("RESULT: %s", (err==0) ? "PASS" : "FAIL");
    $finish;
  end
  always @(negedge clk) if (!rst && out_valid) begin
    r = out_ch ? $fscanf(fo_r,"%d\n",exp) : $fscanf(fo_l,"%d\n",exp);
    if (r!=1 || out_data !== exp[25:0]) begin err=err+1; if (err<=6) $display("MISMATCH #%0d ch=%b got %0d exp %0d", n, out_ch, out_data, exp); end
    n=n+1;
  end
endmodule
~~~

## `rtl/asrc/tb_hb3s_full.v`

~~~verilog
`timescale 1ns/1ps
module tb_hb3s_full;
  localparam integer L  = (`ST==1) ? 100 : (`ST==2) ? 18 : 14;
  localparam integer AW = (`ST==1) ? 6   : (`ST==2) ? 4  : 3;
  reg clk=0; always #5 clk=~clk;
  reg rst=1, in_valid=0, in_ch=0; reg signed [25:0] in_data=0;
  wire in_ready, out_valid, out_ch; wire signed [25:0] out_data;
  wire [AW-1:0] ca; wire signed [26:0] cd;
  reg out_ready=1;
`ifdef BP
  always @(posedge clk) out_ready <= ($random & 3) != 0;
`endif
  asrc_hb3s #(.L(L), .AW(AW)) dut(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data),
    .in_ch(in_ch), .in_ready(in_ready), .out_valid(out_valid), .out_ch(out_ch),
    .out_data(out_data), .out_ready(out_ready), .caddr(ca), .coef(cd));
  generate if (`ST==1) begin : g1 asrc_coef_1 rom(.addr(ca), .data(cd)); end
  else if (`ST==2) begin : g2 asrc_coef_2 rom(.addr(ca), .data(cd)); end
  else begin : g3 asrc_coef_3 rom(.addr(ca), .data(cd)); end endgenerate
  integer fl, fr, gl, gr, r1, r2, xl, xr, ex, n=0, nl=0, nr=0, err=0, nin=0;
  initial begin
    fl=$fopen(`FL,"r"); fr=$fopen(`FR,"r"); gl=$fopen(`GL,"r"); gr=$fopen(`GR,"r");
    repeat(4) @(posedge clk); @(negedge clk); rst=0;
    while (!$feof(fl)) begin
      r1=$fscanf(fl,"%d\n",xl); r2=$fscanf(fr,"%d\n",xr);
      while(!in_ready) @(negedge clk); in_data=xl[25:0]; in_ch=0; in_valid=1; @(negedge clk); in_valid=0;
      while(!in_ready) @(negedge clk); in_data=xr[25:0]; in_ch=1; in_valid=1; @(negedge clk); in_valid=0;
      nin=nin+1;
    end
    while (nl < 2*nin || nr < 2*nin) @(negedge clk);
    $display("hb3s ST%0d: in=%0d pairs, out L=%0d R=%0d, errors=%0d", `ST, nin, nl, nr, err);
    $display("RESULT: %s", (err==0) ? "PASS" : "FAIL"); $finish;
  end
  always @(negedge clk) if (!rst && out_valid && out_ready) begin
    if (out_ch) begin r1=$fscanf(gr,"%d\n",ex); nr=nr+1; end else begin r1=$fscanf(gl,"%d\n",ex); nl=nl+1; end
    if (out_data !== ex[25:0]) begin err=err+1; if (err<=4) $display("MISMATCH ch=%b got %0d exp %0d", out_ch, out_data, ex); end
  end
endmodule
~~~

## `rtl/asrc/tb_lag_golden_lag_revA.v`

~~~verilog
`timescale 1ns/1ps
// Lagrange (Farrow) self-check against golden_lag_revA/lag_*.txt from asrc_model.py
module tb_asrc_lag;
  reg clk = 0; always #5 clk = ~clk;
  reg rst = 1, start = 0;
  reg signed [25:0] d0=0,d1=0,d2=0,d3=0,d4=0,d5=0;
  reg [23:0] mu = 0;
  wire signed [25:0] y; wire done;
  asrc_lag dut(.clk(clk), .rst(rst), .start(start), .d0(d0), .d1(d1), .d2(d2), .d3(d3),
    .d4(d4), .d5(d5), .mu(mu), .y(y), .done(done));
  integer fi, fo, i, n = 0, err = 0;
  integer a,b,c,dd,e,f,mv, exp_y;
  initial begin
    fi = $fopen("golden_lag_revA/lag_in.txt", "r");
    fo = $fopen("golden_lag_revA/lag_out.txt", "r");
    repeat (3) @(posedge clk); @(negedge clk); rst = 0;
    for (i = 0; i < 300; i = i + 1) begin
      if ($fscanf(fi, "%d %d %d %d %d %d %d\n", a,b,c,dd,e,f,mv) != 7) begin
        $display("ERROR: lag_in EOF"); $finish; end
      d0 = a; d1 = b; d2 = c; d3 = dd; d4 = e; d5 = f; mu = mv;
      start = 1; @(negedge clk); start = 0;
      @(posedge done); @(negedge clk);
      if ($fscanf(fo, "%d\n", exp_y) != 1) begin $display("ERROR: lag_out EOF"); $finish; end
      if (y !== exp_y[25:0]) begin
        err = err + 1;
        if (err <= 10) $display("MISMATCH #%0d got %0d exp %0d", n, y, exp_y);
      end
      n = n + 1;
    end
    $display("asrc_lag: outputs=%0d errors=%0d", n, err);
    $display("RESULT: %s", (err == 0) ? "PASS" : "FAIL");
    $finish;
  end
endmodule
~~~

## `rtl/asrc/tb_lag_golden_lag_worst.v`

~~~verilog
`timescale 1ns/1ps
// Lagrange (Farrow) self-check against golden_lag_worst/lag_*.txt from asrc_model.py
module tb_asrc_lag;
  reg clk = 0; always #5 clk = ~clk;
  reg rst = 1, start = 0;
  reg signed [25:0] d0=0,d1=0,d2=0,d3=0,d4=0,d5=0;
  reg [23:0] mu = 0;
  wire signed [25:0] y; wire done;
  asrc_lag dut(.clk(clk), .rst(rst), .start(start), .d0(d0), .d1(d1), .d2(d2), .d3(d3),
    .d4(d4), .d5(d5), .mu(mu), .y(y), .done(done));
  integer fi, fo, i, n = 0, err = 0;
  integer a,b,c,dd,e,f,mv, exp_y;
  initial begin
    fi = $fopen("golden_lag_worst/lag_in.txt", "r");
    fo = $fopen("golden_lag_worst/lag_out.txt", "r");
    repeat (3) @(posedge clk); @(negedge clk); rst = 0;
    for (i = 0; i < 300; i = i + 1) begin
      if ($fscanf(fi, "%d %d %d %d %d %d %d\n", a,b,c,dd,e,f,mv) != 7) begin
        $display("ERROR: lag_in EOF"); $finish; end
      d0 = a; d1 = b; d2 = c; d3 = dd; d4 = e; d5 = f; mu = mv;
      start = 1; @(negedge clk); start = 0;
      @(posedge done); @(negedge clk);
      if ($fscanf(fo, "%d\n", exp_y) != 1) begin $display("ERROR: lag_out EOF"); $finish; end
      if (y !== exp_y[25:0]) begin
        err = err + 1;
        if (err <= 10) $display("MISMATCH #%0d got %0d exp %0d", n, y, exp_y);
      end
      n = n + 1;
    end
    $display("asrc_lag: outputs=%0d errors=%0d", n, err);
    $display("RESULT: %s", (err == 0) ? "PASS" : "FAIL");
    $finish;
  end
endmodule
~~~

## `rtl/asrc/tb_pcm_mon.v`

~~~verilog
// ============================================================================
//  tb_pcm_mon — drives pcm_mon with an interleaved 176.4 kHz stereo stream read
//  from a text file ("<ch> <24-bit value>" per line) and dumps the paired
//  44.1 kHz outputs ("<L> <R>" per line).  The expected values are computed by
//  chk_pcm_mon.py from hb_dec_coef.v with the same integer rounding as the RTL.
//
//  Usage:  vvp t_pcm_mon.vvp +IN=pcm_mon_in.txt +OUT=pcm_mon_out.txt
// ============================================================================
`timescale 1ns/1ps
module tb_pcm_mon;
    localparam integer CLK_PER_SAMPLE = 640;      // 112.896 MHz / 176.4 kHz

    reg clk = 0;
    always #4 clk = ~clk;                          // ~125 MHz, fast enough for the MAC

    reg rst = 1, in_valid = 0, in_ch = 0;
    reg signed [23:0] in_data = 0;
    wire out_valid, err;
    wire signed [23:0] out_l, out_r;

    pcm_mon dut (.clk(clk), .rst(rst), .in_valid(in_valid), .in_ch(in_ch),
                 .in_data(in_data), .out_valid(out_valid), .out_l(out_l), .out_r(out_r),
                 .err(err));

    integer fin, fout, r, ch, val, nin = 0, nout = 0;
    reg [1023:0] fname_in, fname_out;

    initial begin
        if (!$value$plusargs("IN=%s", fname_in))   fname_in  = "pcm_mon_in.txt";
        if (!$value$plusargs("OUT=%s", fname_out)) fname_out = "pcm_mon_out.txt";
        fin  = $fopen(fname_in, "r");
        fout = $fopen(fname_out, "w");
        if (fin == 0) begin
            $display("ERROR: cannot open %0s", fname_in);
            $finish;
        end
        repeat (4) @(posedge clk);
        @(negedge clk) rst = 0;
        repeat (600) @(negedge clk);               // S_CLR is 512 clk: all inputs accepted
        begin : feed
            while (!$feof(fin)) begin
                r = $fscanf(fin, "%d %d\n", ch, val);
                if (r != 2) disable feed;           // EOF / partial line
                in_ch    = ch[0];
                in_data  = val[23:0];
                in_valid = 1;
                @(negedge clk);
                in_valid = 0;
                nin = nin + 1;
                repeat (CLK_PER_SAMPLE - 1) @(negedge clk);
            end
        end
        repeat (4 * CLK_PER_SAMPLE) @(negedge clk);
        $fclose(fout);
        $display("SAMPLES: in=%0d out_pairs=%0d err=%0b", nin, nout, err);
        $display("RESULT: DONE");
        $finish;
    end

    always @(negedge clk) if (!rst && out_valid) begin
        $fwrite(fout, "%0d %0d\n", out_l, out_r);
        nout = nout + 1;
    end
endmodule
~~~

## `rtl/asrc/tb_pd.v`

~~~verilog
`timescale 1ns/1ps
module tb_pd; reg clk=0; always #4.43 clk=~clk; reg rst=1, frame=0; wire signed [23:0] err; wire done;
asrc_pd dut(.clk(clk),.rst(rst),.frame(frame),.nom(24'sd2560),.err(err),.done(done));
integer i, n=0, sum=0;
initial begin repeat(3) @(posedge clk); rst=0;
 for (i=0;i<20;i=i+1) begin repeat(2559) @(posedge clk); frame<=1; @(posedge clk); frame<=0; end
 #100 $display("period=2560 clk, nom=2560: %0d reports, sum(err)=%0d, last err=%0d (expect 0)", n, sum, err); $finish; end
always @(posedge clk) if (done) begin n=n+1; sum=sum+err; end
endmodule
~~~

## `rtl/asrc/tb_pd2.v`

~~~verilog
`timescale 1ns/1ps
module tb_pd2; reg clk=0; always #4.43 clk=~clk; reg rst=1, frame=0;
wire [39:0] ts; wire [23:0] period; wire signed [23:0] err; wire done, timeout;
asrc_pd dut(.clk(clk),.rst(rst),.frame(frame),.nom(24'sd2560),.ts(ts),.period(period),.err(err),.done(done),.timeout(timeout));
integer i, n=0, sum=0, bad=0, pmin=99999, pmax=0;
task fr(input integer p); begin repeat(p-1) @(posedge clk); frame<=1; @(posedge clk); frame<=0; end endtask
initial begin repeat(3) @(posedge clk); rst=0;
 for (i=0;i<20;i=i+1) fr(2560);
 repeat(3) @(posedge clk); $display("A exact 2560: reports=%0d (expect 19) sum(err)=%0d period=%0d timeout=%0d", n, sum, period, timeout);
 n=0; sum=0;
 for (i=0;i<100;i=i+1) fr((i==0)?2556:(i%4==0)?2559:2560);   // i=0: -3 compensates the tb display wait
 repeat(3) @(posedge clk); $display("B mixed 2559/2560 x100: reports=%0d sum(err)=%0d (expect -25)", n, sum);
 repeat(30000) @(posedge clk);
 $display("C 30000 clk without frames: timeout=%0d (expect 1)", timeout);
 n=0; fr(2560); fr(2560); fr(2560);
 repeat(3) @(posedge clk); $display("D return: reports after 3 frames=%0d (expect 2), timeout=%0d", n, timeout);
 $finish; end
always @(posedge clk) if (done) begin n=n+1; sum=sum+err; end
endmodule
~~~

## `rtl/asrc/tb_rx.v`

~~~verilog
`timescale 1ns/1ps
module tb_rx;
  reg clk=0; always #5 clk=~clk;
  reg rst=1;
  // I2S master at f_in = clk/2352 (48 kHz), BCK = 32*f_in, LRCK half = 32 BCK
  reg bck=0, lrck=0, din=0;
  reg [15:0] div=0; reg [5:0] bc=0;
  integer l=0, r=0;   // sample indices
  reg [31:0] slot; integer bi;
  task send_slot(input [23:0] s); integer k; begin
    for (k=0;k<32;k=k+1) begin
      @(negedge clk); bck=1;
      din = (k==0) ? 1'b0 : (k<=24 ? s[24-k] : 1'b0);
      @(negedge clk); bck=0;
    end
  end endtask
  wire signed [25:0] sample; wire sv, sc, fr; wire [39:0] ts;
  asrc_rx_i2s dut(.clk(clk), .rst(rst), .bck_i(bck), .lrck_i(lrck), .din_i(din),
    .sample(sample), .sample_valid(sv), .sample_ch(sc), .frame(fr), .ts(ts));
  integer n=0, err=0, nf=0;
  always @(posedge clk) if (!rst && fr) nf = nf + 1;
  always @(negedge clk) if (!rst && dut.sample_valid) begin
    n = n + 1;
    if (n<=3) $display("dbg n=%0d sh=%h bitc=%0d", n, dut.sh, dut.bitc);
    if (sc) begin if ($signed(sample) !== ((-r*1000) << 2)) begin err=err+1; if(err<=5) $display("R bad %0d got %0d exp %0d", r, sample, (-r*1000)<<2); end r=r+1; end
    else    begin if ($signed(sample) !== (( l*1000) << 2)) begin err=err+1; if(err<=5) $display("L bad %0d got %0d exp %0d", l, sample, (l*1000)<<2); end l=l+1; end
  end
  integer i;
  initial begin
    repeat(4) @(posedge clk); @(negedge clk); rst=0;
    for (i=0;i<200;i=i+1) begin
      lrck = 0; send_slot(l*1000);
      lrck = 1; send_slot((-i*1000) & 24'hFFFFFF);
    end
    repeat(100) @(negedge clk);
    $display("rx: samples=%0d (L=%0d R=%0d) frames=%0d errors=%0d", n, l, r, nf, err);
    $display("RESULT: %s", (err==0 && l==199 && r==200 && nf==199) ? "PASS" : "FAIL");
    $finish;
  end
endmodule
~~~

## `rtl/asrc/tb_rx2.v`

~~~verilog
`timescale 1ns/1ps
module tb_rx2;
  reg clk=0; always #5 clk=~clk;
  reg rst=1;
  reg bck=0, lrck=0, din=0;
  task send_slot(input [23:0] s); integer k; begin
    for (k=0;k<32;k=k+1) begin
      @(negedge clk); bck=1;
      din = (k==0) ? 1'b0 : (k<=24 ? s[24-k] : 1'b0);
      @(negedge clk); bck=0;
    end
  end endtask
  wire signed [25:0] sample; wire sv, sc, fr; wire [39:0] ts;
  asrc_rx_i2s dut(.clk(clk), .rst(rst), .bck_i(bck), .lrck_i(lrck), .din_i(din),
    .sample(sample), .sample_valid(sv), .sample_ch(sc), .frame(fr), .ts(ts));
  integer f, i;
  initial begin
    f=$fopen("rx_trace.txt","w");
    repeat(4) @(posedge clk); @(negedge clk); rst=0;
    lrck=0; send_slot(24'd500);
    lrck=1; send_slot(24'hFFFFF);
    lrck=0; send_slot(24'd1000);
    lrck=1; send_slot(24'hFFFC18);
    lrck=0; send_slot(24'd1500);
    repeat(20) @(negedge clk);
    $fclose(f); $display("trace done"); $finish;
  end
  always @(posedge clk) if (!rst)
    $fwrite(f, "%0t bck=%b lr=%b din=%b rise=%b lre=%b bitc=%0d sh=%h samp=%0d sv=%b ch=%b\n",
      $time, bck, lrck, din, dut.bck_rise, dut.lrck_e, dut.bitc, dut.sh, sample, sv, sc);
endmodule
~~~

## `rtl/asrc/tb_rx_b.v`

~~~verilog
`timescale 1ps/1ps
// asrc_rx_i2s rev B test (verifier): asynchronous I2S master (own time base, jitter),
// DIN/LRCK change on the BCK falling edge, start mid-slot, 200 frames of random /
// extreme 24-bit words. Checks: every L and R value x4, tag, count (no spurious valid),
// 200 frame pulses, ts spacing and ts offset spread <= 1 clk.
`ifndef BPS
`define BPS 32            // BCK per slot (>= 25)
`endif
`ifndef FS
`define FS 48000.0
`endif
module tb_rx_b;
  localparam integer HCLK = 4429;                           // ps, half period (1 ps grid)
  localparam real TCLK = 2.0*HCLK;                          // actual period 8858 ps (112.89 MHz)
  localparam real TBCK = 1.0e12/(`FS*2.0*`BPS);            // ps
  reg clk=0; always #(HCLK) clk=~clk;
  reg rst=1;
  reg bck=0, lrck=1, din=0;
  wire signed [25:0] sample; wire sv, sc, fr, serr; wire [39:0] ts;
  asrc_rx_i2s dut(.clk(clk), .rst(rst), .bck_i(bck), .lrck_i(lrck), .din_i(din),
    .sample(sample), .sample_valid(sv), .sample_ch(sc), .frame(fr), .ts(ts), .slot_err(serr));

  localparam integer NF = 200;
  reg [23:0] WL [0:NF-1], WR [0:NF-1];
  real t_ref [0:NF-1];                 // tx time of the BCK rise carrying R bit 24
  integer i, k, ch, seed = 7;
  real t_rst;
  task half(input real h); begin #(h + ($random(seed) % 3000)); end endtask   // +-3 ns jitter
  initial begin
    for (i=0;i<NF;i=i+1) begin
      case (i % 10)
        0: begin WL[i]=24'h7FFFFF; WR[i]=24'h800000; end
        1: begin WL[i]=24'h000000; WR[i]=24'hFFFFFF; end
        2: begin WL[i]=24'h000001; WR[i]=24'hAAAAAA; end
        default: begin WL[i]=$random(seed); WR[i]=$random(seed); end
      endcase
    end
    repeat(5) @(posedge clk); rst=0; t_rst=$realtime;
    #(1234567);                                        // arbitrary phase vs clk
    // partial R slot first (start mid-slot): 9 bits of garbage, lrck=1
    for (k=0;k<9;k=k+1) begin bck=0; din=$random(seed); half(TBCK/2.0); bck=1; half(TBCK/2.0); end
    for (i=0;i<NF;i=i+1) for (ch=0;ch<2;ch=ch+1) for (k=0;k<`BPS;k=k+1) begin
      bck=0;                                           // falling edge: update LRCK/DIN
      #(20000);                                        // 20 ns after the fall
      lrck = ch;
      din  = (k>=1 && k<=24) ? (ch ? WR[i][24-k] : WL[i][24-k]) : 1'b0;
      half(TBCK/2.0 - 20000.0);
      bck=1;                                           // rising edge: receiver samples
      if (ch==1 && k==24) t_ref[i] = $realtime;
      half(TBCK/2.0);
    end
    bck=0; #(TBCK*4);
    lrck = 0; bck=1; #(TBCK); bck=0; #(TBCK*4);        // trailing edge so the last slot closes
    #(200000);
    report;
  end

  integer nl=0, nr=0, err=0, nfr=0, sp_err=0; reg [39:0] ts0; real off, offmin=1e9, offmax=-1e9;
  always @(posedge clk) if (!rst && sv) begin
    #1;
    if (!sc) begin
      if (nl >= NF || sample !== {WL[nl],2'b00} || nr != nl) begin err=err+1; if (err<=5) $display("L#%0d got %h exp %h", nl, sample, {WL[nl],2'b00}); end
      nl=nl+1;
    end else begin
      if (nr >= NF || sample !== {WR[nr],2'b00} || nr+1 != nl) begin err=err+1; if (err<=5) $display("R#%0d got %h exp %h", nr, sample, {WR[nr],2'b00}); end
      nr=nr+1;
    end
  end
  always @(posedge clk) if (!rst && fr) begin
    #1;
    off = ts - (t_ref[nfr] - t_rst)/TCLK;              // clk index of detection - tx rise
    if (off < offmin) offmin = off; if (off > offmax) offmax = off;
    nfr = nfr + 1;
  end
  task report; begin
    $display("rx rev B: BPS=%0d fs=%0.0f | L=%0d R=%0d (of %0d) frames=%0d errors=%0d slot_err=%0d | ts - t_rise = %0.2f..%0.2f clk (spread %0.2f)",
             `BPS, `FS, nl, nr, NF, nfr, err, serr, offmin, offmax, offmax-offmin);
    $display("RESULT: %s", (err==0 && nl==NF && nr==NF && nfr==NF && !serr && (offmax-offmin) <= 1.5) ? "PASS" : "FAIL");
    $finish;
  end endtask
endmodule
~~~

## `rtl/asrc/tb_servo_div.v`

~~~verilog
// ============================================================================
//  tb_servo_div — equivalence of the asrc_servo divider before/after rev H7c.
//  OLD: one bit per clock (41-bit compare + 41-bit subtract in the same cycle).
//  NEW: one bit per two clocks (subtract in cycle 1, apply in cycle 2) - the build's
//  worst path (servo/dcnt -> servo/rem 8.64 ns) was exactly compare+subtract.
//  Same restoring MSB-first algorithm and same operand widths as asrc_servo.v
//  (DW = 46+ACQ_LOG2 = 56 dividend, 40-bit divisor); the quotient must be identical.
// ============================================================================
`timescale 1ns/1ps
module tb_servo_div;
    localparam integer DW = 56;
    reg clk = 0, rst = 1, go = 0;
    reg [DW-1:0] dvd = 0;
    reg [39:0]   dvs = 1;

    // ---------------- OLD (rev H7b) ----------------
    reg [40:0] rem_o; reg [35:0] q_o; reg [6:0] dcnt_o; reg busy_o;
    always @(posedge clk) begin
        if (rst) begin rem_o <= 0; q_o <= 0; dcnt_o <= 0; busy_o <= 0; end
        else if (go) begin rem_o <= 0; q_o <= 0; dcnt_o <= DW; busy_o <= 1; end
        else if (busy_o) begin
            if (dcnt_o == 0) busy_o <= 0;
            else begin
                if ({rem_o[39:0], dvd[dcnt_o-1]} >= {1'b0, dvs}) begin
                    rem_o <= {rem_o[39:0], dvd[dcnt_o-1]} - {1'b0, dvs};
                    q_o   <= {q_o[34:0], 1'b1};
                end else begin
                    rem_o <= {rem_o[39:0], dvd[dcnt_o-1]};
                    q_o   <= {q_o[34:0], 1'b0};
                end
                dcnt_o <= dcnt_o - 1;
            end
        end
    end

    // ---------------- NEW (rev H7c) ----------------
    reg [40:0] rem_n; reg [35:0] q_n; reg [6:0] dcnt_n; reg busy_n, dsub, ge;
    reg [41:0] sub;
    wire [5:0]  dib   = (dcnt_n == 7'd0) ? 6'd0 : (dcnt_n[5:0] - 6'd1);
    wire [41:0] sub_w = {1'b0, rem_n[39:0], dvd[dib]} - {2'b00, dvs};
    always @(posedge clk) begin
        if (rst) begin rem_n <= 0; q_n <= 0; dcnt_n <= 0; busy_n <= 0; dsub <= 0; sub <= 0; ge <= 0; end
        else if (go) begin rem_n <= 0; q_n <= 0; dcnt_n <= DW; busy_n <= 1; dsub <= 0; end
        else if (busy_n) begin
            if (!dsub) begin
                if (dcnt_n == 0) busy_n <= 0;
                else begin sub <= sub_w; ge <= ~sub_w[41]; dsub <= 1; end
            end else begin
                rem_n  <= ge ? sub[40:0] : {rem_n[39:0], dvd[dib]};
                q_n    <= {q_n[34:0], ge};
                dcnt_n <= dcnt_n - 1;
                dsub   <= 0;
            end
        end
    end

    integer errs = 0, checked = 0;

    task run(input [DW-1:0] a, input [39:0] b);
        begin
            @(negedge clk); dvd = a; dvs = b; go = 1;
            @(negedge clk); go = 0;
            @(posedge clk);                       // both start here
            while (busy_o | busy_n) @(posedge clk);
            #1;
            checked = checked + 1;
            if (q_o !== q_n) begin
                errs = errs + 1;
                $display("MISMATCH dvd=%0d dvs=%0d q_old=%0d q_new=%0d", a, b, q_o, q_n);
            end
        end
    endtask

    integer j;
    initial begin
        repeat (3) @(posedge clk);
        @(negedge clk) rst = 0;

        // acquisition periods the servo really sees (44.1k..192k, 1024 frames)
        run((56'd1 << 54) + 56'd1310720, 40'd2621440);      // 44.1k
        run((56'd1 << 54) + 56'd1310720, 40'd2621440 - 40'd1);
        run((56'd1 << 54) + 56'd1204224, 40'd2408448);      // 48k
        run((56'd1 << 54) + 56'd602112,  40'd1204224);      // 96k
        run((56'd1 << 54) + 56'd301056,  40'd602112);       // 192k
        run((56'd1 << 54) + 56'd300000,  40'd600000);
        run(56'd1, 40'd1);                                 // smallest
        run(56'h3_FFFF_FFFF_FFFF, 40'hFF_FFFF_FFFF);        // largest
        for (j = 0; j < 60; j = j + 1) begin
            run({$random, $random} & 56'h0FFF_FFFF_FFFF_FFFF,
                (($random & 40'h3FFF_FFFF) + 40'd2));
        end
        if (errs == 0) $display("RESULT: PASS  (%0d operands, quotient bit-identical)", checked);
        else           $display("RESULT: FAIL  (%0d mismatches of %0d)", errs, checked);
        $finish;
    end

    always #4 clk = ~clk;
endmodule
~~~

## `rtl/asrc/tb_t441.v`

~~~verilog
`timescale 1ns/1ps
// Closed-loop tick-mode test (verifier): asrc_servo + asrc_core_t vs asrc_tick_model golden.
// Frames/samples from golden_tick_441/tick_frames.txt (cycle, L, R), ticks every 2560 clk from T0.
`ifndef NTICK
`define NTICK 5200
`endif
module tb_asrc_tick;
  reg clk=0; always #4.429 clk=~clk;
  reg rst=1;
  reg frame=0, tick=0;
  wire win_go, run, locked, geared, rate_ok, timeout;
  wire [15:0] n_o; wire [23:0] mu_o; wire signed [55:0] e_o, R_o;
  reg in_valid=0, in_ch=0; reg signed [25:0] in_data=0; wire in_ready;
  wire signed [25:0] out_l, out_r; wire out_valid, udf, ovf, late, dbg_dense;
  wire signed [15:0] slack_l; wire [7:0] udf_n, ovf_n;

  asrc_servo #(.LOCK_N(400), .GEAR_N(1500), .ACQ_LOG2(6)) srv(.clk(clk), .rst(rst), .frame(frame), .tick(tick),
    .win_go(win_go), .n_o(n_o), .mu_o(mu_o), .run(run), .locked(locked), .geared(geared),
    .rate_ok(rate_ok), .timeout(timeout), .e_o(e_o), .R_o(R_o));
  asrc_core_t core(.clk(clk), .rst(rst), .in_valid(in_valid), .in_data(in_data), .in_ch(in_ch),
    .in_ready(in_ready), .tick(tick), .win_go(win_go), .n_i(n_o), .mu_i(mu_o), .err_clr(1'b0), .en(run), .udf_n(udf_n), .ovf_n(ovf_n),
    .out_l(out_l), .out_r(out_r), .out_valid(out_valid), .udf(udf), .ovf(ovf), .late(late),
    .slack_l(slack_l), .dbg_dense(dbg_dense));

  localparam integer NF = 6000, T0 = 500, TICK = 2560;
  reg [39:0] Fc [0:NF-1]; reg signed [25:0] Lx [0:NF-1], Rx [0:NF-1];
  integer nf=0, fi=0, fd, r, a, b, c, go, gi, gl, gr, nout=0, err=0, ti=-1, lock_t=-1, gear_t=-1;
  integer smin=99999, smax=-99999;
  reg signed [25:0] qd [0:15]; reg qc [0:15]; integer qh=0, qt=0;
  reg [8*200:1] line;
  reg in_ready_q = 0; always @(posedge clk) in_ready_q <= in_ready & in_valid;

  initial begin
    fd=$fopen("golden_tick_441/tick_frames.txt","r");
    while (!$feof(fd) && nf < NF) begin r=$fscanf(fd,"%d %d %d\n",a,b,c); if (r==3) begin Fc[nf]=a; Lx[nf]=b; Rx[nf]=c; nf=nf+1; end end
    go=$fopen("golden_tick_441/tick_out.txt","r"); r=$fgets(line, go);
    r=$fscanf(go,"%d %d %d\n",gi,gl,gr);
    repeat(3) @(posedge clk); @(negedge clk); rst=0;
  end

  // events on the servo's own time base (tcnt == clk cycle index after reset)
  wire [39:0] tc = srv.tcnt;
`ifdef GAP0
  always @(posedge clk) if (!rst && fi == `GAP0 && !gapped) begin fi = `GAP0 + `GAPN; gapped = 1; end
`endif
  reg gapped = 0; integer to_seen = 0, rerun_t = -1, lock2_t = -1;
  always @(posedge clk) if (!rst && timeout && gapped) to_seen = 1;
  always @(posedge clk) if (!rst && tick && to_seen && run && rerun_t < 0) rerun_t = ti;
  always @(posedge clk) if (!rst && tick && rerun_t > 0 && locked && lock2_t < 0) lock2_t = ti;
  always @(negedge clk) if (!rst) begin
    frame <= (fi < nf) && (tc == Fc[fi]);
    tick  <= (tc >= T0) && (((tc - T0) % TICK) == 0);
  end
  always @(posedge clk) if (!rst) begin
    if (frame) begin                                  // enqueue L, R of this frame
      qd[qt%16]=Lx[fi]; qc[qt%16]=1'b0; qt=qt+1;
      qd[qt%16]=Rx[fi]; qc[qt%16]=1'b1; qt=qt+1;
      fi=fi+1;
    end
    if (tick) begin
      ti=ti+1;
      if (locked && lock_t<0) lock_t=ti;
      if (geared && gear_t<0) gear_t=ti;
      if (ti == `NTICK) begin
        $display("tick test: ticks=%0d outputs=%0d errors=%0d | udf=%0d ovf=%0d late=%0d | locked@%0d geared@%0d rate_ok=%0d | slack L %0d..%0d",
                 ti, nout, err, udf, ovf, late, lock_t, gear_t, rate_ok, smin, smax);
`ifdef GAP0
        $display("gap test: timeout seen=%0d, re-preset at tick %0d, re-locked at tick %0d | now udf=%0d ovf=%0d late=%0d | events udf_n=%0d ovf_n=%0d",
                 to_seen, rerun_t, lock2_t, udf, ovf, late, udf_n, ovf_n);
        $display("RESULT: %s", (err==0 && to_seen && rerun_t > 0 && lock2_t > 0 && !udf && !ovf && !late && ovf_n == 0) ? "PASS" : "FAIL");
`else
        $display("RESULT: %s", (err==0 && nout>0 && !udf && !ovf && !late) ? "PASS" : "FAIL");
`endif
        $finish;
      end
    end
  end
  // pusher: one word per handshake
  always @(negedge clk) if (!rst) begin
    if (in_valid && in_ready_q) begin in_valid=0; end
    if (!in_valid && qh != qt) begin in_data=qd[qh%16]; in_ch=qc[qh%16]; in_valid=1; qh=qh+1; end
  end
  // compare
  always @(posedge clk) if (!rst && win_go) begin #1; if (slack_l < smin) smin=slack_l; if (slack_l > smax) smax=slack_l; end
  always @(negedge clk) if (!rst && out_valid && !gapped) begin
    if (gi != ti || out_l !== gl[25:0] || out_r !== gr[25:0]) begin
      err=err+1; if (err<=5) $display("MISMATCH tick %0d: got %0d %0d | golden tick %0d: %0d %0d", ti, out_l, out_r, gi, gl, gr);
    end
    nout=nout+1;
    r=$fscanf(go,"%d %d %d\n",gi,gl,gr);
  end
endmodule
~~~
