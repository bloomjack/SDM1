# HANDOFF для нового агента — проект primer25k_sdm (ASRC на GW5A-25B)

Дата: 20.11.2026. Проект: `D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm`
Плата: Tang Primer 25K, GW5A-LV25MG121NC1/I0, внешний кварц **22.5792 МГц** на E2.

---

## 1. Где что лежит

| Что | Путь |
|---|---|
| RTL тракта | `rtl\dac_top.v`, `dt_chain.v`, `interp_cascade.v`, `hb_stage.v`, `interp_coeffs.v`, `sdm_core.v`, `cic128.v`, `i2s_tx.v`, `mbd_out.v`, `spi_init.v` |
| ASRC (от верификатора) | `rtl\asrc\` — `asrc_rx_i2s.v` (rev B), `asrc_servo.v` (rev B), `asrc_core_t.v`, `asrc_feeder.v` (rev B), `asrc_hb3s.v`, `asrc_lag.v` (C1), ROM `asrc_coef_1..4.v`, `asrc_lag_coef.v` |
| Констрейнты | `rtl\dac.cst` (пины), `rtl\i2s.sdc` (clk 44.29/8.858 нс + output delays + false path reset), `rtl\impl\project_process_config.json` |
| Проект | `rtl\dac.gprj` (список файлов; ВАЖНО: он же задаёт top = dac_top) |
| Тестбенчи/модели | `rtl\tb_*.v`, `rtl\asrc\tb_*.v`, `rtl\asrc\asrc_model.py`, `asrc_tick_model.py`, `asrc_resample_ref.py`, `analyze_sr_i2s.py`, golden в `rtl\asrc\golden*`, `rtl\*.txt` |
| Регрессия | `rtl\regression.py` (T1–T10), `rtl\asrc\run_asrc.sh`, `run_hb3.sh`, `run_tick.sh`, `run_16.sh`, `run_rx.sh` |
| STA-гейт | `rtl\check_sta.py` (Fmax ≥ 112.892, TNS=0, WARN если запас <5 %) |
| Документация | `docs\` (PLAN_asrc_rev2/rev3, REQ/RESP всех итераций), `HANDOFF*.md`, `RELEASE_HISTORY.md`, `BENCH_CHECKLIST.md`, `VERIFY_112M.md` |
| Пакеты верификатору | `C:\Users\HOME\Downloads\VV_FPGA\2..16` (+ .zip), его ответы в `rtl\asrc\RESP_*.md` |
| Временные артефакты | `C:\Users\HOME\AppData\Local\Temp\kilo\` (захваты .sr, патч-скрипты) — **не зачищается**, но volatile |

---

## 2. Инструменты и их пути

| Инструмент | Путь / команда | Примечания |
|---|---|---|
| **Gowin gw_sh** | `D:\Gowin\Gowin_V1.9.12.04_x64\IDE\bin\gw_sh.exe` | сборка: `'open_project dac.gprj\nrun all\nexit' \| & gw_sh` из каталога `rtl`; `-batch` с файлом в этой версии **не работает**, только stdin! |
| **Gowin programmer_cli** | `D:\Gowin\Gowin_V1.9.12.04_x64\Programmer\bin\programmer_cli.exe` | `--device GW5A-25B --cable "USB Debugger A" --location 753 --run 2 --fs <path>\impl\pnr\sdm_dbg.fs`. Ловушки: `--run 4` (verify) не работает; `--location 754` — фантомный кабель, зависает; перед прошивкой убить `programmer_cli,jtagserver` |
| Icarus Verilog | `C:\iverilog\bin\iverilog.exe`, `C:\iverilog\bin\vvp.exe` | `iverilog -g2012 -o x.vvp <tb> <dut files>`; `vvp -n x.vvp` |
| Python | `C:\Users\HOME\AppData\Local\Programs\Python\Python310\python.exe` | numpy и scipy установлены; в PowerShell просто `python` |
| **Генератор сигналов** | `rtl\tools\siggen\siggen.py` | паспорт `SIGGEN_PASSPORT.md`, мануал `SIGGEN_AI_MANUAL.md`; WASAPI exclusive → REFLEX; файлы WAV/raw/hex; `selftest`, `caps`, `seq`, `play` |
| Git Bash | `C:\Program Files\Git\bin\bash.exe` | для шелл-скриптов верификатора: `-lc 'export PATH=/usr/bin:/c/iverilog/bin:$PATH; cd <dir> && bash run_*.sh'`; `python3` в нём нет — либо PATH-шим, либо `function python3 { ...python.exe "$@"; }; export -f python3; bash run_*.sh` |
| **Логический анализатор** | `C:\Users\HOME\AppData\Local\Temp\SLogic\sigrok-cli-73180c8c9d3dc907\bin\sigrok-cli.exe` | драйвер `sipeed-slogic-analyzer`, SLogic16 U3 (S/N 202610230557), 16 каналов; `--config 'logic_channels=16:samplerate=25m:voltage_threshold=1.7-1.7:pattern=Normal'` (не `--channels`); unitsize брать из metadata (на 100 МГц/8 каналов встречался **2**, не 1); **перед захватом убивать PulseView** (`Get-Process pulseview \| Stop-Process`), иначе `LIBUSB_ERROR_ACCESS`; если файл ~4 КБ — устройство «залипло», нужен ре-плаг |
| Осциллограф | — (у пользователя) | полезен для проверки уровней/частот на пинах |

### Полезные однострочники

```powershell
# сборка
cd D:\...\primer25k_sdm\rtl
'open_project dac.gprj
run all
exit' | & 'D:\Gowin\Gowin_V1.9.12.04_x64\IDE\bin\gw_sh.exe' *> build.log
python check_sta.py

# прошивка
Stop-Process -Name programmer_cli,jtagserver -Force -EA SilentlyContinue
& 'D:\Gowin\...\Programmer\bin\programmer_cli.exe' --device GW5A-25B --cable "USB Debugger A" `
    --location 753 --run 2 --fs D:\...\rtl\impl\pnr\sdm_dbg.fs

# LA: захват 16 каналов 80 мс @25 МГц (echo-билд: BCK=D6, LRCK=D3, DIN=D7)
$sr="$env:TEMP\SLogic\sigrok-cli-73180c8c9d3dc907\bin\sigrok-cli.exe"
& $sr -d sipeed-slogic-analyzer --config 'logic_channels=16:samplerate=25m:voltage_threshold=1.7-1.7:pattern=Normal' --samples 2000000 -o cap.sr -O srzip
# разбор I2S (для echo-билда: 6 3 7; старые умолчания 14/12/13 — для прежней раскладки)
python rtl\asrc\analyze_sr_i2s.py cap.sr 6 3 7 48000
```

---

## 3. Состояние на момент передачи

- **Прошит** диагностический билд с быстрым открытием: отводы J3.33=`din_act` (DIN≠0, sticky 0.58 мс),
  J3.34=`ac_act` (знак выхода ASRC меняется = AC-звук), J3.35=`dbg_slow` (1 = fs > ~45.6 кГц),
  J3.36=`stream_ok`. Fmax **113.451 МГц**, TNS 0, Place_Option=2,
  MD5 `C220F26659A2B5B51A214D9BA729D354`.
- **Быстрое открытие потока** (`asrc_feeder` defaults): `USE_GEARED=0` (открытие по `locked`, переключение
  полосы идёт в фоне), `LOCK_N=2205` (50 мс), `ACQ_LOG2=9` (512 кадров), `UP_TICKS=441` (10 мс).
  Время до звука ≈ ACQ 11.6 мс + lock 50 мс + UP 10 мс ≈ **72 мс** вместо ~2.2 с.
  Симуляция (копия tb_feeder с hw-параметрами, LOCK_N 2205 / ACQ_LOG2 9 / UP 441):
  открытие на тике 3120 (48k) / 3161 (44.1k) = 70.8 / 71.7 мс, PASS.
  Переключение полосы на 2 с непрерывно по R (интегратор масштабируется `(I>>>KI1)<<KI2`), клик не ожидается —
  проверить на слух.
  `dbg_slow` — новый выход фидера (`dpc > 7.1e9`), добавлен для диагностики, без влияния на верифицированную логику.
- Вход I2S проверен на железе: транспорт 24 бита/48k, 64 BCK/кадр, 1 кГц 0 дБFS, SNR 147.8 дБ
  (разбор `now16.sr`; LRCK был D12, BCK D14=3.072 МГц, DIN D13). Формат совместим с RX rev B.
- **`stream_ok` = 0 — ЗАКРЫТО.** На железе с диагностическими отводами J3.33=ok_raw, J3.34=locked,
  J3.35=fs_ok, J3.36=stream_ok **все = 1**, постоянно в двух окнах по 80 мс (~5 с и ~15 с после
  прошивки); 48 кГц / 3.07 МГц на каналах нет → старая эхо-сборка не активна. Фидер считает поток
  валидным (locked, fs_ok, без ошибок, geared, окно 2 с истекло). Прежний `stream_ok = 0` — почти
  наверняка захват до истечения ~2 с валидности потока (или до старта воспроизведения), не дефект.
- Все блоки ASRC бит-в-бит проверены в симуляции: тик 5139/5139 (48k+100ppm), 5133/5133
  (44.1k−250ppm), обрыв→перезахват PASS; hb3s 3400/3400; lag C1 3×300/300; rx rev B 6 режимов.
  `tb_feeder` на текущем дереве: 48k PASS и **44.1k PASS** (stream_ok@1617, 1024 пары, закрытие 6 тиков).
- **44.1k на железе — ПОДТВЕРЖДЁН (20.11.2026).** При входе 44.1k: `dbg_slow=0` (измеренная fs ≤45.6 кГц),
  `din_act=1`, `ac_act=1`, `stream_ok=1`, `locked=1`, `fs_ok=1`, `ok_raw=1`, MUTEN=1; тон 1 кГц на выходе
  присутствует. Прежнее «на 44.1k нет тона» — окно перезахвата (~2.2 с: timeout 177 мкс → ACQ ~23 мс →
  lock 100 мс → **gear 2 с** → UP 50 мс → fade-in): короткий тест-файл даёт полную тишину.
  Цифровой тракт после ASRC тактируется фиксированным тиком 44.1k и от входной fs не зависит.
- **96k ПОДДЕРЖАН (20.11.2026).** `DPC_MAX` 7.6e9 → 1.65e10: окно `fs_ok` теперь 32.8…103 кГц,
  т.е. 88.2k и 96k открываются; 176.4/192k остаются заглушёнными (DPC вне окна). Ядро ASRC
  ratio-независимо (6-точечный Лагранж по абсолютному счётчику n, кольцо 2×128), серво
  масштабно-инвариантно. Симуляция (hw-параметры): 96k открытие за 65.4 мс, спектр выхода
  997 Гц/7 кГц совпадает с 48k (RMS идентичен), 48k без регрессии, 192k глушится (`fs_ok=0`).
  ВНИМАНИЕ: антиалиасинг на 96k слабый (6-точечный Лагранж без децимации: контент 22…48 кГц
  складывается в звуковую полосу). Для музыки 96k нужен фронт-энд ÷2 (HB-дециматор) — см.
  `docs/PLAN_asrc_rev2.md`; тональные тесты чистые.

---

## 4. ЛА (SLogic16U3) — как снимаем (проверено 20.11.2026)

Полный мануал: `.kilo/skills/slogic16u3/SKILL.md` (+ `references/`). Кратко для этого проекта:

- Запуск — через лаунчер `C:\Users\HOME\Downloads\sigrok-cli-SLogic-2.3.2-windows-x86_64.exe`
  (аргументы форвардятся; временная распаковка в %TEMP% может исчезнуть).
- Self-test без проб: `--config 'logic_channels=4:samplerate=10m:pattern=Emulation'` →
  D0=1010…, D1=1100…, D2=11110000… (проверяет сэмплер/упаковку/USB).
- **Триггер хост-сайд** (`--triggers 'D12=r' --wait-trigger`), пре-триггер `captureratio=50`.
  Варнинг `Device only sent N samples` бывает ложным — проверять по файлу (в `.sr` был полный счёт).
- `logic_channels=N` ставить до `samplerate`; 16 каналов на Windows безопасно до 100 МГц.
- Порог `voltage_threshold=LOW-HIGH` 0..6 В/0.1 В (для 1.8 В логики DAC — опускать, напр. 0.9-0.9).
- Генератора в ЛА нет; `pattern` — внутренние источники, на пинах их не видно.
- Раскладка отводов (прошитый diag-билд): J3.33=BCK echo, J3.34=LRCK echo, J3.35=DIN echo,
  J3.36=stream_ok, J3.37=dmode (dbg_status[3]), J3.38=locked, J3.39=fs_ok, J3.40=dbg_slow.

## 5. Грабли (проверено на своей шкуре)

1. **Правки RTL через inline Python в PowerShell ломаются** на обратных кавычках/кавычках
   (`'`, `` `n ``, `1'b0`). Надёжно: писать скрипт-файл инструментом write и запускать `python file.py`
   с `assert old in text`.
2. **iverilog требует объявления до использования** (wire/reg/функции) — иначе
   `Unable to bind wire/reg/memory`. Gowin это часто прощает, iverilog — нет.
3. **Тайминг ASRC-интеграции без запаса**: 113–114 МГц при 112.892. Любое изменение выходных
   пинов/карты отводов сдвигает размещение и валит STA (наблюдалось 90.5 и 104 МГц). Менять
   отводы — только вместе с пересборкой и `check_sta.py`; если FAIL — не прошивать.
4. **`sine_rom_lut.v`/неиспользуемые модули в .gprj** становились автоопределённым top
   (`NOTE EX0101`), после чего CST падал с `Can't find object named 'clk'`. Лечится удалением
   неиспользуемых файлов из .gprj.
5. `Resource_Sharing` в проекте = **false**; floorplanning в этом flow нет — только
   `Place_Option/Route_Option`, `Route_Maxfan`, IOB-регистры.
6. `impl\pnr\sdm_dbg.fs` — имя от старого проекта `sdm_dbg`, не переименовывать.
7. У ASRC-приёмника окно слота: бит 0 после LRCK — dummy, данные 1..24; транспорт должен быть
   **I2S Philips, 32-битные слоты (64 BCK/кадр), 24 бита** — при 16-бит (32 BCK/кадр) не декодирует.
8. `fs_ok` фидера ограничивает вход **32.8…48.8 кГц** (96k ревизией не поддерживается).
9. ЛА: если захват возвращает только заголовок (≈1–4 КБ) — устройство занято или залипло:
   закрыть PulseView / вынуть-вставить USB. Захват 2 М сэмплов @25 МГц по времени — 80 мс,
   файл ~4 МБ (16 каналов, 2 Б/сэмпл).
10. Пакеты `VV_FPGA\N` и `docs\RESP_*.md` — это переписка с верификатором; перед «изобретением»
    решения проверить, нет ли уже готового файла от него (он присылает drop-in RTL).

11. **`Place_Option` = `"1"` — фикс детерминированного отказа размещения.** При `"0"` PnR
    детерминированно (3 сборки подряд) давал Fmax **109.408 МГц**, TNS −6.727 нс, 40 нарушений —
    все на делителе `asrc_servo` (`af/servo/dcnt_1_s3` → `af/servo/rem[39:0]`, slack −0.282 нс,
    цепочка 39 LUT + 4.5 нс маршрута). С `"1"` — Fmax **113.169 МГц**, TNS 0, 0 нарушений,
    slack серво +0.285 нс. `run all` перегенерирует `impl/pnr/cmd.do` из
    `rtl\impl\project_process_config.json`, поэтому опция должна оставаться `"1"` в JSON.
12. **BOM в tcl ломает gw_sh молча.** Если подать скрипт через вложенный `powershell -File`,
    добавляется UTF-8 BOM → `invalid command name "\ufeffopen_project"`, при этом gw_sh
    **возвращает 0**. Использовать `cmd /c "gw_sh.exe < cmds.txt > log 2>&1"` или прямой stdin
    и всегда проверять свежесть `.fs`/`.tr`, а не код возврата.

---

## 6. Ближайшие шаги (по порядку)

1. Тон на 44.1k и 48k подтверждён ✔. Осталось (по желанию): измерить MBD на J3.21–28
   (BCK 2.8224 МГц) и MUTEN J3.29 = 1 осциллографом/ЛА; проверить 32k (нижняя граница fs_ok).
2. Проверить на слух: (a) тон появляется за ~0.1 с после старта/смены частоты; (b) на отметке ~2 с
   после старта (переключение полосы servo) нет щелчка/скачка. Если щелчок есть — вернуть `USE_GEARED=1`
   с укороченным `GEAR_N` (например, 22050 = 0.5 с).
3. Решить, возвращать ли «полезные» эхо-отводы (BCK/LRCK/DIN) и убирать диагностику (`din_act`,
   `ac_act`, `dbg_slow`) — **только со свежей сборкой и проверкой `check_sta.py`**. ВАЖНО:
   `Place_Option` подбирается под каждый нетлист (наблюдалось: статус-билд → 1 (113.169),
   act-билд → 2 (113.865), ac-билд → 3 (117.796)); после любой правки RTL — перебор 0..3 до PASS.
