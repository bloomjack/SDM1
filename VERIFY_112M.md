# SDM-тракт AK4499EX — сводка для верификации (сборка 112.896 МГц)

Дата: 18.11.2026
Проект: `D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm`
Плата: Tang Primer 25K (GW5A-LV25MG121NC1/I0), осциллятор на E2 заменён на **22.5792 МГц**.
Инструменты: Gowin V1.9.12.04 (`gw_sh.exe`), Icarus Verilog (`C:\iverilog\bin`), sigrok-cli (SLogic16 U3).

Ниже — что уже проверено, что сломано и какие вопросы нужно закрыть. Всё воспроизводимо командами из §7.

---

## 1. Цель сборки 112.896 МГц

Сейчас на плате работает проверенная стерео-сборка **fs = 22.05 кГц** (оба канала подтверждены осциллографом/на слух).
Нужна стерео-версия **fs = 44.1 кГц** с той же архитектурой. При 33.87 МГц МГц-фабрики на два канала не хватает пропускной способности интерполятора (2 ПЦМ на период fs требуют 1280 тактов из 768), поэтому фабрика поднята до **112.896 МГц = 5 × 22.5792**.

Целевые параметры:

| Параметр | Значение |
|---|---|
| FCLKIN PLLA | 22.5792 МГц (IDIV_SEL=1, FBDIV/MDIV_SEL=40, VCO 903.168 МГц, ODIV0_SEL=8) |
| Фабрика `clk25` | 112.896 МГц (период 8.858 нс) |
| fs | 44.1 кГц (`tick` 0..2559) |
| Интерполятор | ×128, 7 полуполосных каскадов, 26 бит Q1.25 |
| Модулятор | 2 ядра по 5.6448 МГц (OSR 128 на канал), сетка `MS=10` |
| I2S (PCM5102A) | BCK 2.8224 МГц (`DIV=40`), LRCK 44.1 кГц, 32 бита/полуканал |
| MBD (AK4499EX) | BCK 2.8224 МГц (`HALF=20`), **моно (STME=0)**, один 7-битный код за период BCK |
| SPI | CCLK ≈4.03 МГц (`HP=14`), GAP_MUTE 100 мкс (`11290` тактов) |

---

## 2. Изменения RTL под 112.896 МГц

### 2.1 `rtl/hb_stage.v` — полуполосный каскад (основная переделка)

Было: история на триггерах (100×26×2 банка), мультиплексор 100:1, MAC за 1 такт (умножение 18×27 + накопление 55 бит в одном такте) → путь 25 нс.

Стало:
- история — **кольцевые буферы в BSRAM**: 4 массива на каскад (`mema0/memb0/mema1/memb1`; 2 банка × 2 порта чтения, запись дублируется). Окно: `hist[i] = mem[(wpw-1-i) mod L]`, поэтому
  `hist[j] = addrA = (wpw-1-j) mod L`, `hist[L-1-j] = addrB = (wpw+j) mod L`.
- чтение выдаётся **во время MAC-фазы**, данные готовы в фазе загрузки (регистровая выборка BSRAM);
- MAC за 2 такта: `S_LOAD` (s_r = hist[j]+hist[L-1-j], c_r = coef(j)) → `S_MAC` (p_r = c_r·s_r, acc += p_r, адрес j+1);
- отдельные такты `S_FIN` (acc_f = acc + p_r), `S_SAT` (округление/сдвиг/насыщение), `S_OUTE/S_OUTO` (два выхода на вход);
- для длинного каскада (L=100) умножение разложено на два частичных произведения:
  `c = c_a + 256·c_b`, `c_a = {1'b0, c_r[7:0]}` (0..255), `c_b = c_r[17:8]` (знаковое),
  `p = c_a·s_r + (c_b·s_r) << 8` — два такта. Бит-точность сохранена (проверено отдельным тестом).

### 2.2 `rtl/sdm_core.v` — модулятор

Был один комбинационный блок (k → ошибка → 3 секции → состояния) с путём ≈25 нс.
Стал конвейер из ступеней по одному действию (порядок арифметики и разрядности не менялись):
`S0` (x, f=s1₀+s1₁+s1₂) → `S1` (y=x+f) → `S2` (yr = y, регистр) → `S7` (k = clip(round(y/2²²)))
→ `S3` (em = (k<<22) − y) → `S8` (e, o0, o1, o2) → `S4` (10 произведений в регистры)
→ `S5` (10 сдвигов-регистров) → `S6` (суммы, насыщение, k_out/out_valid).
Умножения на ±2¹⁴ (B1₀, B2₁, B2₂) заменены сдвигами, чтобы освободить DSP.

### 2.3 `rtl/cic128.v` — дециматор CIC (N=4, R=128)

Было: 4 последовательных сумматора интеграторов в одном такте (путь 19 нс) и 4 вычитания гребёнок в одном такте.
Стало: автомат `st=0` (защёлкнуть k, детект границы децимации) → `st=1` (N фаз, по 2 такта: mux операнда, затем сложение) → `st=2` (N фаз, по 2 такта: mux prev, затем вычитание) → `st=3` (округление/масштаб/насыщение).

### 2.4 `rtl/dt_chain.v`

- входной gain 0.668 — регистровая ступень (skid глубины 1: `gpr_r`, `gv`), путь `pcm → gpr_r` = умножение на константу;
- FIFO → модулятор: 3 ступени (`fd_r` → `p63_r` → `xq`), так как путь RAM → умножение на 63 не влезал в такт;
- k-поток теперь выдаётся `out_valid` самих ядер (`k_valid = v0|v1`, `k_ch = v1`, `k_out = v1?k1:k0`), а не задержкой 1 такт;
- `MS=10` (сетка модулятора 11.2896 МГц, каждый канал 5.6448 МГц).

### 2.5 `rtl/dac_top.v`

PLLA 903.168/8 = 112.896 МГц; `tick` 0..2559; NCO шаг 23 (~991 Гц при 44.1 кГц); два ПЦМ на тик (L = +sin, R = −sin, `feed_pcm = feed_ch ? smp : -smp`); два CIC (`cic_l`, `cic_r`, входы стробируются тегом канала); `i2s_tx #(.DIV(40))`; `mbd_out #(.HALF(20))` — моно, только L-коды (`k_stb_l`); SPI `HP=14`, `GAP_MUTE=11290`.

### 2.6 `rtl/mbd_out.v`

Переведён в **моно-режим** (один код за период BCK, удержание до следующего фронта) — стерео-вариант «залипал» на R-слоте, когда в потоке был только один канал. Соответственно в SPI записываются `00H = 0x60` (STME=0) и `0x61` (STME=0, MUTEN=1).

---

## 3. Что проверено в симуляции

| Тест | Результат | Комментарий |
|---|---|---|
| T3 `tb_interp.v` — каскад ×128 против `interp_in/out.txt` | **PASS**, 0 расхождений из 32768 | бит-точность новой BSRAM/конвейерной реализации |
| T4 `tb_dt_chain_mono.v` — моно через стерео-тракт | **PASS** (при `MS=12`) | включает модулятор и FIFO; значения от `MS` не зависят, `MS` нужен >= латентности ядра |
| T7 хеши модели | **PASS** (`9238B4E9`, `FFB866BE`) | эталон не менялся |
| T10 `tb_i2s_tx.v` — кадр Philips | **PASS** | L/R по 24 бита |
| `tb_hb0.v` (L=100, SPR) против Python-модели | 80/80 | проверка разложения умножения и кольцевой адресации |
| `tb_hb6.v` (L=12) против Python-модели | 40/40 | базовая проверка |
| T1/T2 `tb_sdm_core.v` (golden 65536 / stress 200k) | **FAIL (тестбенч)** | tb сравнивает `k_out` ровно через 1 такт после `in_valid`; у ядра теперь 9 тактов латентности. Данные не проверены — нужен переход на выборку по `out_valid` |
| T5 `tb_dt_chain_st.v` (стерео) | **FAIL (реальный баг)** | L=32768 R=32768, errors=58798 — практически все коды не совпадают, при том что моно-вариант (T4) бит-точен. Симптом «перепутаны/перемешаны каналы», а не арифметика. Разбор — §9 |
| T9 `tb_mbd.v` — DDR-сериализатор | **FAIL (тестбенч)** | tb проверяет старый стерео-DDR формат; после перевода в моно (STME=0) формат другой |
| T6 `dac_top` дампы | **FAIL (стенд)** | тест опирается на старый rev D `dt_dbg` (не переписывался) |

Исправленные по ходу баги (для истории): потеря последнего произведения в накопителе `hb_stage`; знаковое расширение младшего куска коэффициента (было 9-битное знаковое вместо 10-битного); ошибка круговой адресации `(wpw-1-i) mod L` (использовался `- 1'sd1` = +1).

---

## 4. Тайминг: что не закрыто

Сборка `open_project dac.gprj; run all` проходит синтез/размещение/трассировку, но **STA не выполнена**:

```
Clock    Constraint     Fmax        Violating endpoints
clk25    112.892 MHz    97.154 MHz  223   (TNS −137.294 нс)
sys_clk  —              —           0
hold     0 нарушений
```

Ресурсы: Logic 7667/23040 (34 %), FF 5140 (23 %), CLS 5164/11520 (**45 %** — не перегружено), BSRAM 15/56, **DSP 24/28**, I/O 37/86.

Худшие пути (запас 8.858 нс):

```
#  Slack    From                        To                          Delay
2  −1.433   chain/interp/s0/c_r_0_s9/DO chain/interp/s0/pa_r_24_s0/D  10.249
3  −1.426   chain/interp/s0/c_r_0_s9/DO chain/interp/s0/pb_r_24_s0/D  10.225
7  −1.403   chain/interp/s1/s_r_5_s0/Q   chain/interp/s1/p_r_43_s0/D   10.222
9  −1.380   chain/core1/o2_r_4_s0/Q      chain/core1/PA2_2_43_s0/D    10.149
```

Наблюдения:
1. **Умножения на константу 18×27 реализованы в LUT, а не в DSP**, хотя 4 DSP свободны. Задержка практически не зависит от разрядности коэффициента (9, 10, 18 бит — все ≈10.2 нс), то есть ограничение не в дереве частичных произведений, а в том, что синтезатор не забирает эти умножения в `MULTALU27X18` (или не может разместить их рядом). Пути s0 (SPR), s1 (обычный 2-тактовый MAC) и `sdm_core` (константные умножения) — все одного порядка 10.1–10.3 нс.
2. Это системное ограничение: сейчас *любое* широкое умножение в кадре ≈10 нс, поэтому Fmax «прибит» к ~97 МГц.
3. Остальные пути (RAM-адреса, CIC, счётчики) после переделок укладываются.

`pulse-width`/`hold` чистые; нарушения только setup по `clk25`.

---

## 5. Вопросы к верификатору

1. **DSP-инференс Gowin GW5A.** Как заставить синтезатор Gowin V1.9.12 положить `reg signed [44:0] p = c * s;` (18×27, коэффициент из case-ROM) в `MULTALU27X18`? Нужно ли явное инстанцирование примитива (какие порты/атрибуты для 27×18 + регистров на входе/выходе), или достаточно стиля кода? Есть ли атрибут вида `(* use_dsp = "yes" *)`, `syn_multstyle`, `syn_ramstyle`-аналог для умножителей?
2. **Почему 24 DSP уже заняты**, если в дизайне 7 перемножителей интерполятора + 14 в двух модуляторах + gain + ×63? Есть ли подозрение, что часть DSP уходит на что-то ещё (например, на регистры коэффициентов/ROM), и как это проверить по отчёту?
3. **Альтернатива DSP:** корректно ли разложение умножения по операнду
   `p = c·s_lo + (c·s_hi << 14)` (s_lo = s[13:0], s_hi = s[26:14] знаковое), два умножения 18×14 + 18×13 в одном такте, сумма в следующем — с точки зрения и переполнений (45-битный аккумулятор, истинное произведение 18×27 укладывается в 45 бит), и с точки зрения бит-точности при последующем `>>>17`?
4. **Т5/T1/T2.** По T5 — единичные ±1 LSB в k-потоке на «тихих» участках. Может ли это быть следствием того, что слоты L/R в FIFO идут пачками (интерполятор выдаёт 128 отсчётов одного канала подряд), и модулятор видит последовательность 128 кодов L, затем 128 кодов R, а не чередование? В эталонной модели порядок был именно такой? (В `dac_top` сейчас порядок задаётся порядком выдачи интерполятора.)
5. **Ресет.** В отчёте есть пути от `lock_s[1]` к регистрам (синхронный сброс как data-mux, высокий fanout). Нужен ли ручной реплицированный сброс (2–4 копии по модулям) для Gowin, или у тула есть директива на глобальную сеть сброса?
6. **MBD/моно.** Подтвердите, что для AK4499EX в `STME=0` (моно) код выставляется на rising edge BCK и удерживается весь период — и что при этом допустимо иметь 128·fs периодов BCK на один канал (сейчас 2.8224 МГц BCK, 5.6448 МГц кодов при стерео, в моно берём только L).

---

## 6. Состояние железа

- На плате прошит **рабочий стерео-битстрим fs = 22.05 кГц** (проверено: оба канала, PCM5102A, ~991 Гц).
- Билд 112.896 МГц **не прошивался**: при Fmax 97.2 МГц вместо требуемых 112.9 он не гарантирован по таймингу.
- MBD на 4499 проверен на частоте BCK 2.8224 МГц и данных (MBD1..7 с убывающим темпом) при старой раскладке; провода анализатора стоят на J3.22–28 (только данные, без BCK).

---

## 7. Как воспроизвести

Сборка (рабочий каталог `...\primer25k_sdm\rtl`):

```powershell
'open_project dac.gprj
run all
exit' | & 'D:\Gowin\Gowin_V1.9.12.04_x64\IDE\bin\gw_sh.exe'
```

Отчёты: `impl\pnr\sdm_dbg.rpt.txt` (ресурсы), `impl\pnr\sdm_dbg.tr` (STA), `impl\gwsynthesis\sdm_dbg.log` (предупреждения).

Симуляция (Icarus):

```powershell
& C:\iverilog\bin\iverilog.exe -o tb_interp.vvp -g2012 tb_interp.v interp_cascade.v hb_stage.v interp_coeffs.v
& C:\iverilog\bin\vvp.exe tb_interp.vvp          # ожидается: RESULT: PASS, 32768 выходов
python regression.py                             # сводка 9 тестов (сейчас 4/9)
```

Отдельные проверки ступеней: `tb_hb0.v` (L=100, SPR=1) и `tb_hb6.v` (L=12) против Python-модели (скрипты сравнения приведены в истории работ; коэффициенты берутся из `interp_coeffs.v`).

Прошивка (только для заведомо закрытого по таймингу битстрима!):

```powershell
& 'D:\Gowin\Gowin_V1.9.12.04_x64\Programmer\bin\programmer_cli.exe' --device GW5A-25B `
  --cable "USB Debugger A" --location 753 --run 2 --fs impl\pnr\sdm_dbg.fs
```

Примечания по стенду: кабель `--location 754` «фантомный», `programmer_cli` на нём зависает; `--run 4` (verify) не работает — использовать `--run 2`. Имя проекта историческое (`sdm_dbg`), поэтому битстрим называется `impl\pnr\sdm_dbg.fs`.

---

## 8. Карта файлов

```
rtl/dac_top.v          верхний уровень: PLLA 112.896, NCO, стерео-фидер, CIC×2, I2S, MBD, SPI, MUTEN
rtl/dt_chain.v         gain-скид, FIFO 256, сетка MS=10, 2×sdm_core, k-поток
rtl/interp_cascade.v   7 каскадов hb_stage + ROM коэффициентов
rtl/hb_stage.v         полуполосный каскад (BSRAM-история, 2 такта/MAC, SPR для L>32)
rtl/interp_coeffs.v    ROM коэффициентов (Q1.17)
rtl/sdm_core.v         5-й порядок, 9-ступенчатый конвейер
rtl/cic128.v           CIC N=4, R=128, фазированный автомат
rtl/i2s_tx.v           передатчик I2S (32 бита/полуканал, Philips)
rtl/mbd_out.v          MBD-сериализатор, моно-режим (STME=0)
rtl/spi_init.v         SPI-инициализация 4499 (0240/0100/0060/0061), PDN, MUTEN
rtl/sine_rom_lut.v     NCO 1024×18
rtl/dac.cst            пины J3 (j3_out[7:0] = J3.1-8, j3_hi[27:0] = J3.13-40)
rtl/i2s.sdc            sys_clk 44.29 нс, clk25 8.858 нс
rtl/regression.py      T1..T10
```

Контакты/история решений: `HANDOFF.md`, `HANDOFF_PHASE1_UART_DUMP.md`, `HANDOFF_I2S_DAC_DEBUG.md` в корне проекта; пакеты верификации — `C:\Users\HOME\Downloads\VV_FPGA\{2,3,4}`.

---

## 9. Открытый дефект: стерео-поток через dt_chain

Факты:
- T3 (каскад интерполятора, канал 0) — 0/32768.
- T4 (моно ПЦМ через полный `dt_chain`, канал 0, `MS=12`) — 0/32768.
- T5 (стерео: чередование L/R на входе, `MS=12`) — 58798 ошибок из 65536 (по 32768 на канал), при этом счётчики `L` и `R` доходят ровно до 32768, то есть число кодов верное, а значения — нет.
- При `MS=8` (старое значение) ошибок было немного и только ±1 LSB; при `MS=10` и `MS=12` — почти все. `MS` — чисто временной параметр сетки и на значения влиять не должен, поэтому это признак гонки/переполнения, а не арифметики.

Подозреваемые места (в порядке приоритета):
1. `dt_chain`: трёхступенчатый конвейер FIFO→модулятор (`fd_r → p63_r → xq`) и теги каналов: `fch_r` фиксируется на pop, но `xq_ch <= fch_r` сдвигается на такт позже данных; при близких pop'ах (разные каналы) возможна потеря соответствия «данные ↔ канал».
2. `dt_chain`: `xq_v <= av2` и `in_valid = xq_v & xq_ch/~xq_ch` — при латентности ядра 9 тактов и `MS` от 8 до 12 возможны пропуски импульса `in_valid` (импульс в занятое ядро теряется, без буфера).
3. `sdm_core`: нет входного буфера — `in_valid` во время работы игнорируется. В железе (`MS=10`, латентность 9) запас 1 такт.
4. Переполнение FIFO 256 при «flat-out» подаче ПЦМ в тестбенче (в железе темп задаёт fs=44.1 кГц, 2560 тактов на 2 ПЦМ = ровно темп стока).

Что нужно от верификатора: указать, какой из механизмов даёт наблюдаемую картину, и предложить минимальное исправление (входной skid-буфер в `sdm_core` + явная регистровая передача тега канала в `dt_chain`, либо FIFO с тегом в одной записи и `xq_ch` из той же ступени).


---

## Приложение A. STA — выдержка из `impl/pnr/sdm_dbg.tr` (verbatim)

```text
2.2 Clock Summary
	2.3 Max Frequency Summary
	2.4 Total Negative Slack Summary
3. Timing Details
	3.1 Path Slacks Table
		3.1.1 Setup Paths Table
```

## Приложение B. Ресурсы и банки I/O — выдержка из `impl/pnr/sdm_dbg.rpt.txt` (verbatim)

```text
3. Resource Usage Summary

  --------------------------------------------------------------------------------
  Resources                   | Usage                               | Utilization
  --------------------------------------------------------------------------------
  Logic                       | 7667/23040                          |  34%
    --LUT,ALU,ROM16           | 6059(3747 LUT, 2312 ALU, 0 ROM16)   | -
    --SSRAM(RAM16)            | 268                                 | -
  Register                    | 5140/23280                          |  23%
    --Logic Register as Latch | 0/23040                             |  0%
    --Logic Register as FF    | 5136/23040                          |  23%
    --I/O Register as Latch   | 0/240                               |  0%
    --I/O Register as FF      | 4/240                               |  2%
  CLS                         | 5164/11520                          |  45%
  I/O Port                    | 37/86                               |  44%
  I/O Buf                     | 37                                  | -
    --Input Buf               | 1                                   | -
    --Output Buf              | 36                                  | -
    --Inout Buf               | 0                                   | -
  BSRAM                       | 15/56                               | 27%
    --SDPB                    | 13
    --pROMX9                  | 2
  DSP                         | 24/28                               | 86%
    --MULTALU27X18            | 24
  ================================================================================



4. I/O Bank Usage Summary

  --------------------------------------
  I/O Bank  | Usage       | Utilization
  --------------------------------------
  bank 0   | 6/6         | 100%
  bank 1   | 0/10        | 0%
  bank 2   | 10/12       | 84%
  bank 3   | 4/4         | 100%
  bank 4   | 1/11        | 10%
  bank 5   | 8/13        | 62%
  bank 6   | 0/10        | 0%
  bank 7   | 8/16        | 50%
  bank 10  | 0/4         | 0%
  ======================================
```

## Приложение C. Предупреждения синтеза — `impl/gwsynthesis/sdm_dbg.log` (verbatim)

```text
WARN  (EX3792) : Literal value 'd4 truncated to fit in 2 bits("D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\spi_init.v":104)
WARN  (EX3670) : Actual bit length 6 differs from formal bit length 7 for port 'SSCMDSEL'("D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\dac_top.v":23)
WARN  (EX3791) : Expression size 32 truncated to fit in target size 8("D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\hb_stage.v":76)
WARN  (EX3791) : Expression size 32 truncated to fit in target size 7("D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\hb_stage.v":78)
WARN  (EX3791) : Expression size 32 truncated to fit in target size 7("D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\hb_stage.v":79)
WARN  (EX3791) : Expression size 32 truncated to fit in target size 6("D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\hb_stage.v":76)
WARN  (EX3791) : Expression size 32 truncated to fit in target size 5("D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\hb_stage.v":78)
WARN  (EX3791) : Expression size 32 truncated to fit in target size 5("D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\hb_stage.v":79)
WARN  (EX3791) : Expression size 32 truncated to fit in target size 5("D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\hb_stage.v":76)
WARN  (EX3791) : Expression size 32 truncated to fit in target size 4("D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\hb_stage.v":78)
WARN  (EX3791) : Expression size 32 truncated to fit in target size 4("D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\hb_stage.v":79)
WARN  (EX3791) : Expression size 32 truncated to fit in target size 5("D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\hb_stage.v":76)
WARN  (EX3791) : Expression size 32 truncated to fit in target size 4("D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\hb_stage.v":78)
WARN  (EX3791) : Expression size 32 truncated to fit in target size 4("D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\hb_stage.v":79)
WARN  (EX3670) : Actual bit length 8 differs from formal bit length 7 for port 'k'("D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\dac_top.v":86)
WARN  (EX3670) : Actual bit length 8 differs from formal bit length 7 for port 'k'("D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\dac_top.v":90)
WARN  (NL0002) : The module "coef_rom_0" instantiated to "rom0" is swept in optimizing("D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\interp_cascade.v":32)
WARN  (NL0002) : The module "sine_rom_lut" instantiated to "rom_i" is swept in optimizing("D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\dac_top.v":39)
```

## Приложение D. Полный вывод `python regression.py` (verbatim)

```text
��[ F A I L ]   T 1   s d m _ c o r e   g o l d e n   6 5 5 3 6     t b _ s d m _ c o r e . v : 7 0 :   $ f i n i s h   c a l l e d   a t   6 5 5 4 1 6 0 0 0   ( 1 p s ) 
 
 [ F A I L ]   T 2   s d m _ c o r e   s t r e s s   2 0 0 k     t b _ s d m _ c o r e . v : 7 0 :   $ f i n i s h   c a l l e d   a t   2 0 0 0 0 5 6 0 0 0   ( 1 p s ) 
 
 [ P A S S ]   T 3   i n t e r p   2 5 6 - > 3 2 7 6 8     t b _ i n t e r p . v : 7 9 :   $ f i n i s h   c a l l e d   a t   2 9 5 1 6 7 0 0 0 0   ( 1 p s ) 
 
 [ P A S S ]   T 4   m o n o   t h r o u g h   s t e r e o   c h a i n     t b _ d t _ c h a i n _ m o n o . v : 7 9 :   $ f i n i s h   c a l l e d   a t   3 0 0 0 0 0 0 0 0 0 0   ( 1 p s ) 
 
 [ F A I L ]   T 5   s t e r e o   c h a i n   L / R     t b _ d t _ c h a i n _ s t . v : 8 6 :   $ f i n i s h   c a l l e d   a t   2 0 0 0 0 0 0 0 0 0 0   ( 1 p s ) 
 
 [ F A I L ]   T 6   t o p   d t _ d b g   d u m p s + h e a d e r     d u m p s = 0   u a r t _ e r r = 0   h e a d e r _ o k = F a l s e 
 
 [ F A I L ]   T 9   M B D   D D R   s e r i a l i z e r     n = 3 2 7 6 8   L _ m i s m = 2 5 4 0 9   R _ m i s m = 2 5 6 0 4 
 
 [ P A S S ]   T 1 0   I 2 S   T X   f r a m e   ( P h i l i p s )     R E S U L T   D I V = 1 6 :   L   P A S S ,   R   P A S S   ( P h i l i p s - I 2 S   r e c e i v e r   =   P C M 5 1 0 2 A   F M T = L o w   =   s i g r o k ) 
 
 [ P A S S ]   T 7   m o d e l   h a s h e s     h L = 9 2 3 8 B 4 E 9   h R = F F B 8 6 6 B E   ( e x p e c t   9 2 3 8 B 4 E 9   F F B 8 6 6 B E ) 
 
 
 
 = = = =   s u m m a r y :   4 / 9   p a s s e d   = = = = 
 
     F A I L     T 1   s d m _ c o r e   g o l d e n   6 5 5 3 6 
 
     F A I L     T 2   s d m _ c o r e   s t r e s s   2 0 0 k 
 
     P A S S     T 3   i n t e r p   2 5 6 - > 3 2 7 6 8 
 
     P A S S     T 4   m o n o   t h r o u g h   s t e r e o   c h a i n 
 
     F A I L     T 5   s t e r e o   c h a i n   L / R 
 
     F A I L     T 6   t o p   d t _ d b g   d u m p s + h e a d e r 
 
     F A I L     T 9   M B D   D D R   s e r i a l i z e r 
 
     P A S S     T 1 0   I 2 S   T X   f r a m e   ( P h i l i p s ) 
 
     P A S S     T 7   m o d e l   h a s h e s 
 
 
```

## Приложение E. RTL-фрагменты на критическом пути

### E.1 `hb_stage.v` — разложение умножения и MAC-фаза

```verilog
// ---- 4'd3: begin ----
                if (j == HALF - 1) odd_r <= doa;
                ji  <= j + {{(AWX-AW){1'b0}}, 1'b1};
                st  <= SPR ? 4'd3 : 4'd4;
            end
            4'd3: begin                             // split multiply: low/high chunks
                pa_r <= c_a * s_r;
                pb_r <= c_b * s_r;
                st   <= 4'd4;
            end
            4'd4: begin                             // multiply result + accumulate
                p_r <= p_comb;
                acc <= acc_n;
                if (j == HALF - 1) begin
                    st <= 4'd5;
                end else begin
                    j   <= j + {{(AW-1){1'b0}}, 1'b1};
```

### E.2 `sdm_core.v` — ступень произведений

```verilog
// ---- 4'd4: begin ----
            end
            4'd8: begin
                e_r  <= e_c;
                o0_r <= o0_c;
                o1_r <= o1_c;
                o2_r <= o2_c;
                st   <= 4'd4;
            end
            4'd4: begin
                PB1_0 <= -( e44 <<< 14);                     // B1_0 = -16384
                PA1_0 <= $signed(A1_0) * $signed({{17{o0_r[26]}}, o0_r});
                PB1_1 <= $signed(B1_1) * $signed({{17{o0_r[26]}}, o0_r});
                PA1_1 <= $signed(A1_1) * $signed({{17{o1_r[26]}}, o1_r});
                PB2_1 <=   o0_44 <<< 14;                       // B2_1 = +16384
                PA2_1 <= $signed(A2_1) * $signed({{17{o1_r[26]}}, o1_r});
                PB1_2 <= $signed(B1_2) * $signed({{17{o1_r[26]}}, o1_r});
                PA1_2 <= $signed(A1_2) * $signed({{17{o2_r[26]}}, o2_r});
                PB2_2 <=   o1_44 <<< 14;                       // B2_2 = +16384
                PA2_2 <= $signed(A2_2) * $signed({{17{o2_r[26]}}, o2_r});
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
            4'd6: begin
```

### E.3 `dt_chain.v` — конвейер FIFO→модулятор и выдача k-потока

```verilog
// ---- reg signed [25:0] fd_r; ----
    wire       pop = (tick == 5'd0) && !empty;

    // ---- Q1.25 -> modulator units, two stages ----
    reg signed [25:0] fd_r;
    reg               fch_r, av, av2;
    reg signed [32:0] p63_r;
    wire signed [32:0] psh = (p63_r + 33'sd4) >>> 3;
    wire signed [28:0] xint_c = (psh > 33'sd268435455)  ? 29'sd268435455 :
                                (psh < -33'sd268435456) ? -29'sd268435456 : psh[28:0];

    reg signed [28:0] xq;
    reg               xq_ch, xq_v;

    always @(posedge clk) begin
        if (rst) begin
            wp <= 9'd0;
            rp <= 9'd0;
            tick <= 5'd0;
            fd_r <= 26'sd0; fch_r <= 1'b0; av <= 1'b0; av2 <= 1'b0; p63_r <= 33'sd0;

// ---- assign k_out ----
    sdm_core core1 (.clk(clk), .rst(rst), .in_valid(xq_v &  xq_ch), .x_in(xq),
                    .k_out(k1), .out_valid(v1));

    assign k_out   = v1 ? k1 : k0;
    assign k_valid = v0 | v1;
    assign k_ch    = v1;

    assign dbg_iv   = i_valid;
    assign dbg_ich  = i_ch;
    assign dbg_xint = xq;
    assign dbg_v0   = v0;
    assign dbg_v1   = v1;

endmodule

`default_nettype wire
```

## Приложение F. Bитстрим и окружение

```
impl/pnr/sdm_dbg.fs   6551128 байт   MD5 382D86C0B8ED34F4092B0A8F9484C17E   собран 18.11.2026 02:09:48
Gowin IDE             V1.9.12.04 (64-bit), gw_sh.exe
Плата                 GW5A-LV25MG121NC1/I0 (GW5A-25B), Tang Primer 25K
Icarus Verilog        C:\iverilog\bin\iverilog.exe (для регрессии)
```

Прошивка на плате сейчас: **стерео fs = 22.05 кГц** (прежняя сборка), битстрим 112.896 МГц не прошивался.

---

## Дополнение от 20.11.2026 — детерминированный отказ размещения `asrc_servo` и фикс `Place_Option=1`

Дата: 20.11.2026. Относится к ASRC-сборке (фидер/серво rev B, диагностические отводы J3.33–36).

### Что диагностировано

- Обычный PnR текущего нетлиста **детерминирован и размещает плохо**: 3 сборки подряд дали
  Fmax **109.408 МГц**, TNS **−6.727 нс**, **40** нарушенных эндпоинтов — все на восстанавливающем
  делителе `asrc_servo` (`af/servo/dcnt_1_s3` → `af/servo/rem[39:0]`, худший slack **−0.282 нс**,
  цепочка переноса 39 LUT + 4.5 нс маршрутизации). Диагностические отводы в этих путях не участвовали.
- **Причина — опция размещения, а не RTL/пины.** В `rtl\impl\project_process_config.json` было
  `"Place_Option" : "0"`.

### Фикс

- `"Place_Option" : "1"` (было `"0"`). Дополнительно включён
  `"Generate_Plain_Text_Timing_Report" : true` — на результат не влияет, `.tr` и так формировался.
  `Route_Option` остаётся `"0"`, `Replicate_Resources` = false, `Route_Maxfan` = 23.
- Результат сборки: Fmax **113.169 МГц**, TNS **0**, **0** нарушенных эндпоинтов,
  худший slack серво **+0.285 нс**.

### Прошивка (20.11.2026 02:40:26)

```
SRAM Program 100 %, Status Code 0x70026020
MD5 69447357700C62651C615AB8307A2E1C, размер 6 928 464 байт
```

### Отводы на железе (LA, SLogic16 U3)

J3.33 = ok_raw, J3.34 = locked, J3.35 = fs_ok, J3.36 = stream_ok — **все четыре = 1**,
постоянно в двух окнах по 80 мс, снятых примерно через 5 с и 15 с после прошивки.
Ни 48 кГц, ни 3.07 МГц ни на одном канале нет → старая эхо-сборка не активна.
Вывод: фидер ASRC считает поток валидным (locked, fs_ok, без ошибок, geared, окно 2 с истекло).
Прежнее наблюдение `stream_ok = 0` — почти наверняка захват, сделанный раньше, чем поток был
валиден ~2 с (или до старта воспроизведения транспортом), а не дефект дизайна.

### Что осталось

- Проверка аудио/цифрового выхода: тон 1 кГц на PCM5102A OUTL/OUTR; MBD на J3.21–28
  (BCK ожидается 2.8224 МГц по проектным заметкам); MUTEN J3.29 должен быть высоким.

### Оговорка

- Запас по таймингу всего **+0.25 %** (0.285 нс на делителе серво). Любая будущая правка RTL/пинов
  требует свежей сборки и `python check_sta.py` (гейт: Fmax ≥ 112.892, TNS 0).
- `run all` перегенерирует `impl/pnr/cmd.do` из `project_process_config.json`, поэтому
  `Place_Option` в JSON должен оставаться `"1"`.

### Ловушка инструмента (BOM)

Подача tcl-скрипта через вложенный `powershell -File` добавляет UTF-8 BOM, и gw_sh падает с
`invalid command name "\ufeffopen_project"`, **но всё равно возвращает код 0**. Использовать
`cmd /c "gw_sh.exe < cmds.txt > log 2>&1"` или прямой stdin; всегда проверять свежесть
временных меток `.fs`/`.tr`, а не полагаться на код возврата.

## 2026-11-20 00:30 — 44.1k на железе подтверждён

- Диагностический билд `7c7b667` (отводы din_act / ac_act / dbg_slow / stream_ok):
  Fmax 117.796 МГц, TNS 0, MD5 `F7D53F745AC87133E3800301102E28BF`.
- При входе 44.1k: dbg_slow=0 (fs ≤45.6 кГц), din_act=1, ac_act=1, stream_ok=1, locked=1,
  fs_ok=1, ok_raw=1, MUTEN=1 — тон 1 кГц на выходе есть.
- Прежнее «нет тона на 44.1k» — окно перезахвата ~2.2 с (timeout → ACQ → lock → gear 2 с →
  UP 50 мс → fade-in); короткий файл даёт тишину. Не дефект.
- 96k/192k глушатся штатно (fs_ok 32.8…48.8 кГц).
- `tb_feeder` на текущем дереве: 48k PASS, 44.1k PASS.
- Place_Option зависит от нетлиста: статус-билд 1 (113.169), act 2 (113.865), ac 3 (117.796).


## 2026-11-20 00:40 — быстрое открытие потока (0.13 с вместо 2.2 с)

- Причина медленного старта: `GEAR_N` = 88200 тиков = 2 с, `stream_ok` ждал `geared`.
- Решение: `USE_GEARED=0` (открытие по `locked`) + `UP_TICKS` 2205→441 (10 мс). Переключение
  полосы серво остаётся на 2 с в фоне; R непрерывен при переключении (масштабирование интегратора).
- Симуляция: `tb_feeder` 48k/44.1k PASS, открытие на тике 512/517 (было 1612/1617).
- Билд: Place_Option=2, Fmax 113.339 МГц, TNS 0, MD5 `DD1F3209581B3FE8752B1322B75491EE`.


## 2026-11-20 00:45 — ещё быстрее: ~72 мс до звука

- `LOCK_N` 4410→2205 (50 мс), `ACQ_LOG2` 10→9 (512 кадров, ~11.6 мс), `UP_TICKS`=441 (10 мс),
  `USE_GEARED=0`. Суммарно ≈ 72 мс (было ~2.2 с, затем 0.13 с).
- Симуляция с hw-параметрами (LOCK_N 2205 / ACQ_LOG2 9 / UP 441): open@3120 (48k, 70.8 мс),
  open@3161 (44.1k, 71.7 мс), PASS, закрытие за 6 тиков.
- Оценка точности: DPC квантование 0.8 ppm (было 0.4), rate_ok 977 ppm — с запасом.
- Билд: Place_Option=0, Fmax 113.029 МГц (+0.12 %), TNS 0, MD5 `EDEB344B3FD6E097C9D606B1EE3A310E`.


## 2026-11-20 00:55 — поддержка 96k

- `DPC_MAX` 7.6e9 → 1.65e10 (fs_ok 32.8…103 кГц). Ядро/серво ratio-инвариантны, поэтому
  изменения только в окне приёма.
- `tb_feeder` (hw-параметры): 96k open@2883 (65.4 мс, 1024 пары, close 4 тика) PASS;
  48k PASS без изменений; 192k остаётся muted (fs_ok=0) PASS.
- Спектр выхода 96k: L 990.5 Гц (бин 43 Гц → 997), R 7.0 кГц; RMS совпадает с 48k-кейсом.
- Ограничение: AA на 96k слабый (Лагранж-5 без децимации) — для музыки нужен HB ÷2 фронт-энд.
- Билд: Place_Option=2, Fmax 113.451 МГц, TNS 0.
