# ПАСПОРТ — dac_direct (ASRC-free), 16.12.2026

| | |
|---|---|
| Статус | рабочая сборка `dac_direct.gprj` (top `dac_direct_top`), не прошита |
| Дата | 16.12.2026 |
| Основание | решение 16.12.2026: **ASRC в ПЛИС не будет** (окончательно) |
| Проект | `dac_direct.gprj`, файлов 17: `dac_direct_top`, `i2s_direct`, `asrc_rx_i2s`, `asrc_hb255`, `hb255_coef`, `pcm_sdm_chain`, `hb_stage`, `interp_cascade`, `interp_coeffs`, `sdm_core`, `mbd_out`, `mbd_mclk_out`, `spi_init`, `fade_muten`, `fade_lut`, `fault_agg`, `dac.cst`, `dac_direct.sdc` |
| Тайминг | **Fmax 137.810 МГц** при требуемых 125.188 (8.138 нс − 0.150; worst case 122.88) → **+10.08 %**; TNS 0 (setup/hold `clk_sys`, `sys_clk`), `check_sta` PASS |
| Ресурсы | Logic 7 788/23 040 (34 %), CLS 5 497/11 520 (48 %), Register 6 004/23 280 (26 %), BSRAM 23/56, **DSP 23/28**, I/O 54/86 |
| Регрессия | 24/24 + T35 (`i2s_direct` ×1/×2/×4), T26 (SPI A0/A1); T9 mbd_out |

## Тракт

`I2S (J3.30-32) → asrc_rx_i2s (клок clk_sys) → детектор отношения fs (период LRCK: 2560/1280/640 clk → ×1/×2/×4) → HB255 (bypass / 1 / 2 ступени) → pcm_sdm_chain (gain 0.805 → interp ×128 → 2×ΣΔ 7-бит) → mbd_out (clk_sys) → mbd_mclk_out (MCLK) → MBD J4/J6`

- `clk` (MCLK 22.5792/24.576) → PLLA ×5 (40/8) → `clk_sys` 112.896/122.88 МГц; tick 2560, `pcm_sdm_chain MS_DIV=10`, `mbd_out HALF=10` масштабируются автоматически: один битстрим на обе семьи (44.1/88.2/176.4 при MCLK 22.5792; 48/96/192 при 24.576).
- `i2s_direct`: `stream_ok` (10 мс гистерезиса), `timeout` 5 мс, `slot_err`, `dsel` 0/1/2/3; смена `dsel` → сброс RX+HB255 → `stream_ok=0` → fade/mute → lock → fade in.
- `mbd_mclk_out`: BCK = MCLK/4 (5.6448/6.144 МГц), все 7 данных + BCK каждой шины — на одном фронте MCLK (спад BCK), ЦАП защёлкивает на подъёме через 2 MCLK (88.6/81.4 нс); L/R — отдельные FF, один фронт. `mute_force`: нет `code_tog` >16 MCLK → MUTEN pin = 0.
- `spi_init`: MSTBN=1 (`00A0`/`00A1`), тёплый ре-инит (PDN только при первом включении; relock → state 5 без PDN, те же кадры).
- `fade_muten`: gain 0→0.805 raised-cosine (out 2 мс / in 10 мс), FLUSH 2.9 мс, MUTE_MIN 181 мкс; выход `unmute` (1 = Normal; ДШ Table 11: pin H и bit 1).
- `pcm_sdm_chain`: gain 0.805 (105513 Q1.17); headroom 1.88 дБ (MSA на 0.805 **не подтверждён** — см. SPEC_modulator).

## Открыто

- Стенд AK4499EX: MSTBN=1/тёплый ре-инит/смена сетки 44.1↔48, `mute_force`, фронты BCK/MBD от MCLK (см. `docs/SYSTEM_MODES_MUTE_PLL.md` §7).
- MSA на 0.805; TVDD 3.3; один источник MCLK/BCK.
- Дочистить: `_r→_q`, `FS_*_HZ`, удалить ASRC-файлы/тесты T15/T16/T17/T24/T31/T32 (в дереве ещё лежат, ASRC-проекты не собираются).
- Паспорт `PASSPORT_revH7E.md` — исторический (21.11, 0.668).
