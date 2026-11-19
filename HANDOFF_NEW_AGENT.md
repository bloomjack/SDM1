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
| Git Bash | `C:\Program Files\Git\bin\bash.exe` | для шелл-скриптов верификатора: `-lc 'export PATH=/usr/bin:/c/iverilog/bin:$PATH; cd <dir> && bash run_*.sh'`; `python3` в нём нет — либо PATH-шим, либо `function python3 { ...python.exe "$@"; }; export -f python3; bash run_*.sh` |
| **Логический анализатор** | `C:\Users\HOME\AppData\Local\Temp\SLogic\sigrok-cli-73180c8c9d3dc907\bin\sigrok-cli.exe` | драйвер `sipeed-slogic-analyzer`, SLogic16 U3 (S/N 202610230557), 16 каналов; `--config samplerate=25m --channels D0..D15`; unitsize=1 для ≤8 каналов, 2 для 9..16; **перед захватом убивать PulseView** (`Get-Process pulseview \| Stop-Process`), иначе `LIBUSB_ERROR_ACCESS`; если файл ~4 КБ — устройство «залипло», нужен ре-плаг |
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

# LA: захват 16 каналов 80 мс @25 МГц
$sr="$env:TEMP\SLogic\sigrok-cli-73180c8c9d3dc907\bin\sigrok-cli.exe"
& $sr -d sipeed-slogic-analyzer --config samplerate=25m --channels D0,...,D15 --samples 2000000 -o cap.sr
# разбор I2S (BCK D14, LRCK D12, DIN D13 по умолчанию)
python rtl\asrc\analyze_sr_i2s.py cap.sr
```

---

## 3. Состояние на момент передачи

- **Прошит** ASRC-битстрим с эхо-отводами: Fmax **114.033 МГц**, TNS 0, MD5 `E82E018CFA8B294C895DE1BD0A882C88`.
- **В рабочем дереве — незакоммиченный патч**: отводы J3.33–36 переведены на диагностику
  (`dbg_status[15]`=ok_raw, `[13]`=locked, `[9]`=fs_ok, `[23]`→`stream_ok`), сборка/прошивка
  **прервана пользователем** → сначала `git diff` и решить: собрать+прошить или откатить.
- Вход I2S проверен на железе: транспорт 24 бита/48k, 64 BCK/кадр, 1 кГц 0 дБFS, SNR 147.8 дБ
  (разбор `now16.sr`; LRCK был D12, BCK D14=3.072 МГц, DIN D13). Формат совместим с RX rev B.
- **`stream_ok` = 0** при поданном потоке — причина не найдена; следующие шаги — диагностические
  отводы (ok_raw/locked/fs_ok) → проверка J3.36 и тона на PCM5102A → при необходимости `dbg_status`
  полностью (в фидере есть биты: ok_raw,run,locked,geared,timeout,rate_ok,fs_ok,udf,ovf,late,rx_ovf,slot_err).
- Все блоки ASRC бит-в-бит проверены в симуляции: тик 5139/5139 (48k+100ppm), 5133/5133
  (44.1k−250ppm), обрыв→перезахват PASS; hb3s 3400/3400; lag C1 3×300/300; rx rev B 6 режимов.

---

## 4. Грабли (проверено на своей шкуре)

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

---

## 5. Ближайшие шаги (по порядку)

1. `git status` → решить судьбу незакоммиченного патча статус-отводов; собрать (`run all`), проверить
   `check_sta.py` (нужно ≥112.892, TNS 0), прошить.
2. Снять ЛА с отводов **J3.33=ok_raw, J3.34=locked, J3.35=fs_ok, J3.36=stream_ok** (пока пользователь
   держит на них 4 провода) через `--channels` с D-номерами, куда они воткнуты; определить по duty:
   DC-1 = 1, DC-0 = 0. Ожидание при валидном потоке: locked=1 через ~10 мс, fs_ok=1, ok_raw/stream_ok=1
   после ~2 с (geared).
3. Если `stream_ok` не открывается — вывести `dbg_status[11:4]` (timeout/rate_ok/udf/ovf/late/rx_ovf/slot_err)
   на свободные пины J3.37–40 (j3_hi[24..27]) и повторить.
4. После открытия `stream_ok`: тон на PCM5102A, MBD на J3.21–28 (5.6448 МГц BCK), MUTEN J3.29=1;
   ЛА-проверки из `docs\REQ_asrc_to_LA.md`.
5. Вернуть «полезные» отводы (BCK/LRCK/DIN) вместо статуса, когда диагностика не нужна — **с пересборкой
   и проверкой STA**.
