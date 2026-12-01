# ПАСПОРТ ВЕРСИИ — primer25k_sdm, rev H7e (fixed dual-mono)

| | |
|---|---|
| Статус | **рабочая сборка**, не прошита; последний формальный релиз — r1 (`release-18.11.2026`) |
| Дата паспорта | 29.11.2026 |
| Git | HEAD **`4a0c086`** «rev H7e: fixed dual-mono MBD (J4/J6, CSN L/R), SRC4192 matrix slice 2, pinout»; история: `4487379` (pysdm) ← `c9ce8cc` (dec2 rev D) ← `9d46e60` (H7d) |
| Проект | `dac.gprj`, top `dac_rel_top` (`MONITOR=0`, без PCM5102A-монитора) |
| Битстрим | `rtl/impl/pnr/sdm_dbg.fs`, 7 143 176 Б, **21.11.2026 23:21**, User Code **`0x0000B7D8`**, MD5 `786809274C31EF0DEBA83C1937E8B5C3` (MD5 нестабилен из-за Created Time — идентифицировать по UserCode) |
| Тайминг | **Fmax 125.774 МГц**, TNS 0 (setup/hold), Place 2 / Route 2; период 8.858 нс, худший slack **0.907 нс** |
| Ресурсы | Logic 12 563/23 040 (55 %), FF 8 548/23 280, CLS 8 097/11 520 (71 %), **BSRAM 25/56**, **DSP 27/28 (97 %)**, I/O **54/86**, PRIMARY 3/8 |
| Инструменты | Gowin IDE 1.9.12.04 (`gw_sh`), Icarus Verilog, Python 3.10.6, sigrok-cli (SLogic16U3), `rtl/tools/siggen` |

---

## 1. Назначение

PCM-поток от внешнего транспорта (I2S, 44.1…192 кГц) → **ASRC** на фиксированные 44.1 кГц →
интерполятор ×128 → **2× мультибитный ΣΔ** (7 бит) → AK4499EX по **MBD** (dual-mono, два чипа).
Параллельно (только в сборке `MONITOR=1`) — I2S на PCM5102A.

Выходная сетка: fs = 112.896 МГц / 2560 = **44.1 кГц**, тактируется от кварца 22.5792 МГц.
Модулятор: OSR 128, 5-й порядок, H∞ = 1.3, 7-бит mid-tread (−63…+63), headroom 0.668 (−3.5 дБ).

## 2. Аппаратная платформа

| Узел | Значение |
|---|---|
| Плата | Tang Primer 25K, ПЛИС **GW5A-25B** (GW5A-LV25MG121NC1/I0) |
| Опорный кварц | 22.5792 МГц на **E2** (`clk`), PULL_MODE=DOWN |
| Рабочий такт | PLLA: 22.5792 × 40 / 8 = **112.896 МГц** (VCO 903.168), `clk25` |
| ЦАП | AK4499EX (MBD7…MBD1 + BCK + SPI ×2 CSN), TVDD **3.3 В** (допустимо: TVDD = DVDD…3.6 В) |
| MCLK ЦАП | 22.5792 МГц, 512·fs — по проекту **один генератор, звезда** (`APPENDIX_sources.md`, REQ-CLK-5); на стенде проверить, что это не второй кварц (см. §9) |
| Транспорт | STM32F446 (REFLEX), I2S в J3.30–32 |

## 3. Архитектура (as built)

```
I2S (J3.30-32) -> asrc_rx_i2s --+-- fs <= 113 кГц ------------------+
                                +-- fs >= 125 кГц -> asrc_dec2 (/2) -+
                                     v
   asrc_servo (44.1 кГц тик: DPC, phi, PI) -> asrc_core_t: 4x asrc_hb3s (x16)
                                            -> ring 2x128 -> Lagrange-5
                                     v
   asrc_feeder (stream_ok, watchdog 200 мс)
                                     v
   dt_chain: gain 0.668 -> interp x128 (7 HB) -> 2x SDM (5-й пор., 7 бит)
        +-> mbd_out (HALF=10, dual-mono) -> L: J4.5-12 (BCK_L+L1..L7), R: J6.5-12
        +-> cic128 x2 -> i2s_tx (MONITOR=1 only) -> PCM5102A J3.13-15
   spi_init (HP=14) -> AK4499EX: CSN_L J3.18, CSN_R J5.5, PDN/CCLK/CDTI общие
   fade_muten -> MUTEN J3.29
```

### Ключевые параметры (сверено с RTL)

| Параметр | Значение |
|---|---|
| fs_out | 112.896 МГц / 2560 = **44.1 кГц**; `tick` 0…2559 |
| ASRC-серво | тик 44.1 кГц; `LOCK_N=2205` (50 мс), `ACQ_LOG2=9` (512 кадров), `GEAR_N=88200`, `UP_TICKS=441`; `USE_GEARED=0`; окно `DPC ∈ [4.9e9, 3.2e10]` ⇒ 32.8…200 кГц по входу |
| ASRC-ядро | Лагранж-5 на ×16-потоке, фаза 16+40 бит, кольцо 2×128×26 |
| Интерполятор | ×128, 7 halfband-ступеней, MAC 26 бит, реквантование 28 бит |
| Модулятор | OSR 128, NTF 5-го пор., H∞ 1.3 = «1-й пор. + 2 биквада», квантователь 7 бит (−63…+63), FRAC_S=22, FRAC_C=14, состояния ±2 LSB |
| Частота кода | 5.6448 МГц/канал (`dt_chain MS=10`, L/R по очереди) |
| MBD | BCK 5.6448 МГц (`HALF=10`), `LRCK_BCK=128`; 1 код/период на чип; данные меняются по спаду BCK, захват по подъёму; setup ≈88.6 нс; R-шина сдвинута на +3 такта (латентность FIFO) |
| SPI | `HP=14` → CCLK **4.032 МГц** (tCCK 248 нс ≥ 200); на каждый чип `0240` `0100` `0020` (OSR=1/OSR128, STME=0/MONO, VTSEL=0) → пауза 100 мкс → `0021` (MUTEN=1); PDN low 10 мкс, пауза 2.2 мс |
| Fade/MUTEN | raised-cosine: out **2 мс** / in **10 мс**; `GAIN_NOM=87556` (0.668); `FLUSH_TICKS=128` (2.9 мс); `MUTE_MIN_TICKS=8` (181 мкс); потеря — sample-and-hold последнего валидного кадра |

## 4. Что такое rev H7e (fixed dual-mono)

- **Один режим, без страпа.** `mbd_out` всегда: L → bus A (J4), R → bus B (J6); `csn_r` всегда J5.5.
  `J3.9` свободен, `J3.21–28` (старая MBD-шина) запаркованы в 0.
- **SPI пишет 8 кадров:** 4 MONO-кадра каждому чипу (CSN_L J3.18, CSN_R J5.5); один чип = моно
  (только bus L), второй CSN никого не адресует.
- Подтверждено тестами: **T9** (bus A = L, bus B = R, 32768 кодов, `mism=0`), **T26** (кадры для
  чипа L и R `0240 0100 0020 0021`). `dac_dual_top.v`/`dac_dual.gprj` удалены.
- Пины J4/J6/J5.5 добавлены в `dac.cst`; занято **54 I/O**.

## 5. Пины (`rtl/dac.cst`, все LVCMOS33)

| Разъём | Пины | Сигнал |
|---|---|---|
| — | E2 | `clk` 22.5792 МГц (pull-down) |
| J3.30/31/32 | L7/K10/L10 | вход I2S: BCK/LRCK/DIN (pull-up) |
| J4.5…12 | C11 C10 B11 B10 D11 D10 G11 G10 | **bus L**: BCK_L + L1…L7 |
| J6.5…12 | H5 J5 H8 H7 G7 G8 F5 G5 | **bus R**: BCK_R + R1…R7 |
| J5.5 | L5 | CSN правого чипа |
| J3.17/.18/.19/.20 | A1/E1/D1/E3 | PDN / CSN_L / CCLK / CDTI |
| J3.29 | L8 | MUTEN |
| J3.13/.14/.15 | C2/B2/F1 | I2S → PCM5102A (BCK/LRCK/DIN), только `MONITOR=1`; в релизе = 0 |
| J3.1…8 | K2 K1 L1 L2 K4 J4 G1 G2 | эхо входа I2S (1–3) и 0 (4–8), для ЛА |
| J3.33…40 | K9 L9 K8 J8 F6 F7 J10 J11 | диагностика: stream_ok / locked / fs_ok / udf / ovf / late / rx_ovf / slot_err |
| J3.9, J3.16 | B3, F2 | свободны |

`dbg_status[15:0] = {ok_raw, run, locked, geared, timeout, rate_ok, fs_ok, udf, ovf, late, rx_ovf, slot_err, 3'b0, dmode}`.

## 6. Уровни и аналог (сверено с даташитом AK4499EX)

- **0 dBr AK4499EX = 0.805 × 7-bit FS** (Note 8); на eval-плате 0 dBr = **8.960 / 8.884 Vrms** (L/R,
  GC3-0=0110, VTSEL=1, XLR, OPA1612) — это свойство eval I/V, не чипа (выход токовый, 72.8 mApp @ 0 dBr).
- Наша точка: PCM 0 dBFS → 0.668 × 63 = **42.1 код** = 0.830 от 0 dBr = **−1.62 дБ**.
  При том же I/V это **≈7.44 / 7.37 Vrms (+19.6 dBu)** — выше номинала XLR +18 dBu.
- S/N при PCM 0 dBFS: **138 − 1.62 ≈ 136.4 дБ** (mono, OSR128); stereo-чип дал бы 133.4 дБ.
  Наш цифровой запас на 1.6 дБ консервативнее AKM (0.668 против 0.805).
- **Тактирование MCLK/BCK.** Тактовый генератор SR DAC получается **делением MCLK** (§4.2, Clock
  Divider), код защёлкивается BCK (tMBS/tMBH = 5 нс; у нас запас ~88 нс). §9.2: критично
  **отношение** MCLK:BCK = 2 или 4; «phase between MCLK and BCK is not critical», но это не
  разрешает двух независимых кварцев — см. §9.4.
- **VTSEL=0** оставлен осознанно: это только порог MCLK (1.36/0.34 В); смена на 1 требует STBY=1 +
  остановленный MCLK (Note 19), у нас MCLK не останавливается. MCLK 3.3 В допустим: abs max = AVDD+0.3.
- TVDD=3.3 В: цифровые входы (MBD/BCK/CCLK…) имеют abs max TVDD+0.3 ≤ 4.0 В — 3.3 В легально.
  При TVDD=1.8 входы 3.3 В недопустимы (2.1 В) — тогда нужен сдвиг уровня на плате ЦАП.

## 7. Сборка и прошивка

```powershell
# из каталога rtl (gw_sh принимает команды только через stdin)
'open_project dac.gprj
run all
exit' | & 'D:\Gowin\Gowin_V1.9.12.04_x64\IDE\bin\gw_sh.exe'
python check_sta.py          # Fmax/TNS-гейт

& 'D:\Gowin\Gowin_V1.9.12.04_x64\Programmer\bin\programmer_cli.exe' --device GW5A-25B `
  --cable "USB Debugger A" --location 753 --run 2 --fs rtl\impl\pnr\sdm_dbg.fs
```

Правила: `Place_Option=2` / `Route_Option=2`; после **любой** правки RTL — перебор Place/Route
(`sweep_place_route.py`), гейт `check_sta.py`, прошивка только после PASS; проверять свежесть
`.fs/.tr` (код возврата `gw_sh` не показателен). Route_Option=3 на GW5A-25B не поддерживается (CM2033).

**Оговорка по гейту:** `Gowin Actual Fmax` уже содержит `tUnc` (`set_clock_uncertainty 0.150`),
поэтому честное требование — **112.892 МГц**, а не `1/(8.858−0.150)=114.836`; текущий
`check_sta.py` считает по 114.836 (двойной учёт джиттера, гейт на 1.7 % строже, «+9.52 %» занижено —
реально +11.4 %). Исправлено в форке `primer25k_sdm_fork_df2`.

## 8. Верификация

| Что | Состояние |
|---|---|
| Регрессия | **22/22 PASS + 1 SKIP** (T6 legacy); T9 dual A/B, T24 servo divider split, T17 88k model, T26 SPI L/R |
| Модель SDM | python-deltasigma по коэффициентам RTL: `|NTF|∞ = 1.300`, `STF(1) = 1.000`, дизер не нужен |
| Матрица SRC4192 | T0 + M1–M12: **M6 и M12 (низкий уровень) — OPEN**: 1.2 дБ модуляции шума и 1.1 дБ ошибки уровня ниже −120 dBFS (предел fixed-point петли, не ASRC) |
| STA | Fmax 125.774 / TNS 0; худший путь — делитель серво (0.907 нс), второй — `af/rx/ts → fhi` (0.969 нс) |
| Железо | PCM5102A-путь: 44.1/48/96/192 кГц, 192k/16 бит = 2.0 Вpp (после фикса dec2). **AK4499EX не проверялся — платы нет** |

## 9. Ограничения и открытые вопросы

1. **AA-фильтра на fs_out/2 нет:** ASRC выдаёт 44.1 кГц прямо с ×16-сетки, поэтому вход 22…48 кГц
   (48k) и 22…96 кГц (96k) складывается в звуковую полосу при ≈0 дБ. Решение — `docs/PLAN_asrc_aa_hb191.md`
   (HB191 88.2→44.1, два окна серво). План ещё не принят.
2. **H0 — коэффициенты HB191.** В дереве `hb191_coef.v` и слот в `hb_dec_coef.v` — **Kaiser 121.3 дБ**,
   хотя решение 27.11 — remez 136.9 дБ; генераторов два. Без перегенерации DoD плана (−138 дБн на
   30/40 кГц) недостижим.
3. **Fmax-запас.** 0.907 нс до 112.892; DSP 27/28, long wires 8/8. Любая правка RTL требует нового
   перебора Place/Route; 48k/122.88 МГц при текущей разводке — запас ≈0.19 нс.
4. **MCLK/BCK — один источник.** Даташит требует только отношение (2 или 4) и прямо говорит, что
   фаза MCLK↔BCK не критична (§9.2). Но SR-DAC тактируется от **MCLK** (§4.2, Clock Divider), а код
   защёлкивается BCK: при двух кварцах частоты расходятся на ppm, и раз в 1/Δppm происходит
   дубль/пропуск кода → паразит на частоте биений (Δ = 20 ppm → ≈113 Гц). Table 3 и eval-цепочка
   AKM используют один источник. Проверка на стенде: измерить Δf двух 22.5792 и искать тон на Δf;
   целевую плату — на одну «звезду» (`APPENDIX_sources.md`, REQ-CLK-5).
5. **AK4499EX не проверен вживую:** MBD/SPI/MUTEN/PDN, VTSEL=0, TVDD=3.3, уровень/THD+N — только по
   даташиту и симуляции. Битстрим `0xB7D8` не прошит.
6. **`k_ready`** в `mbd_out` не используется как backpressure: тракт держится на совпадении темпа
   (1 код/слот); при ускоренной подаче FIFO 512 переполняется молча (в норме не проявляется).
7. **Мониторный путь** (`MONITOR=1`) не пересобирался после fixed-пинов; в релизе вырезан.
   `pcm_mon` — единственный bit-exact HB191-движок и стендовая опора, удалять только после стенда 4499.
8. **Долг документации:** шапка `dac_top.v` описывает старые сборки; `asrc_feeder.v` («96 kHz must stay
   muted», 32…48 кГц) устарела; в `rtl/` есть файлы вне `dac.gprj` (`dt_dbg`, `sdm_dbg`, `*_demo`).

## 10. Состав

| Блок | Файлы `rtl/` |
|---|---|
| Верх | `dac_top.v`, `dac_rel_top.v` |
| ASRC | `asrc/asrc_rx_i2s.v`, `asrc_dec2.v`, `asrc_servo.v`, `asrc_core_t.v`, `asrc_hb3s.v`, `asrc_lag.v`, `asrc_feeder.v` + коэффициентные ROM |
| Fade / аварии | `fade_muten.v`, `fade_lut.v`, `fault_agg.v` |
| Модулятор | `dt_chain.v`, `interp_cascade.v`, `hb_stage.v`, `interp_coeffs.v`, `sdm_core.v` |
| Выход | `mbd_out.v`, `spi_init.v`, `cic128.v`, `i2s_tx.v` |
| Ограничения | `dac.cst`, `i2s_rel.sdc`; `dac.gprj` (top `dac_rel_top`) |

Документы: `PASSPORT.md` (снимок 21.11), `ARCHITECTURE_REVIEW.md`, `BENCH_CHECKLIST.md`,
`SPEC_modulator_AK4499EX.md`, `SPEC_ASRC_V2.md`, `README_VERIFY.md`, `VERIFY_REVH7E.md`,
`RELEASE_NOTES.md`, `RELEASE_HISTORY.md`, `docs/` (REQ/RESP/PLAN), `docs/PLAN_asrc_aa_hb191.md`.
Архивы: `primer25k_sdm_release_2026-11-21.zip` (41 файл, только синтезируемое),
`primer25k_sdm_verify_revH7E_2026-11-21.zip` (329 файлов).

## 11. Вехи (H7e)

| Дата | Коммит | Событие |
|---|---|---|
| 21.11 | — | ASRC v2 dec2 rev D (43 отв.), делитель серво 2 такта/бит, матрица SRC4192 (срез 2), pysdm; Fmax 131.408 |
| 21.11 | `4a0c086` | **fixed dual-mono**: L→J4, R→J6, CSN_R J5.5, без страпа/стерео; T9/T26; Fmax 125.774, DSP 27/28, I/O 54, UserCode `0xB7D8`; релиз-архив |
| 29.11 | — | паспорт; план AA/HB191 (`docs/PLAN_asrc_aa_hb191.md`); перенос идей DF2 в форк `primer25k_sdm_fork_df2` |

---
*Паспорт составлен по HEAD `4a0c086` и отчёту PnR от 21.11.2026 23:21 (Place 2 / Route 2).
При следующей правке RTL обновить §3, §7, §8, §9.*
