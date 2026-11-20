# Передача на верификацию — primer25k_sdm, rev H + ASRC v2 (ядро в работе)

Дата: 20.11.2026. Состояние git: `master`, HEAD `3d91680`, дерево чистое.

## Что это за проект

Стерео тракт для AK4499EX на Tang Primer 25K (GW5A-LV25MG121NC1/I0):
внешний I2S 32…192 кГц → ASRC → интерполятор ×128 → два ΣΔ-модулятора (7 бит) → MBD/I2S,
плюс SPI-инициализация ЦАП и fade/MUTEN.

## Что проверять в первую очередь

**1. ASRC v2 — единственное незавершённое место.**
`rtl/asrc/asrc_fd.v` (ядро дробной задержки) проходит только DC-инвариант (T15), но
**путь интерполяции фазы неисправен**: при линейном входе `x[n] = n·S` выход должен быть
`y = S·(K0 + mu)`, а получается другое, причём `acc_b = −acc_a` — то есть чтение `c1` по
адресу `cbase + stride` возвращает нули. Локализовано до момента выдачи адреса в
регистровый ROM: похоже, для `c1` нужен ещё один такт (адрес за два состояния до захвата).
Готовый тест-критерий: в `tb_asrc_fd.v` добавить блок линейного входа (DC + рампа), допуск
±3000 LSB. Причина и история попыток — `SPEC_ASRC_V2.md` §9.

Таблицы коэффициентов при этом верны: `asrc_fd_coef.v` генерируется `gen_asrc_fd_coef.py`,
сумма по каждой фазе = 2^17 ± 6 (проверяется T11 и отдельным чтением файла).

**2. Остальное — проверено, можно смотреть как эталон.**
- `rtl/regression.py` — 13/13 PASS + 1 SKIP (T6 — legacy `dt_dbg`, не входит в сборку).
- Прошитый битстрим (rev H, без ASRC v2): `impl/pnr/sdm_dbg.fs`, MD5
  `40F07B879303EDE30CEB06578D419770`, Fmax 118.097 МГц, TNS 0.
- На железе: 32/44.1/48/88.2/96/176.4/192 кГц, уровень 192k/16 бит = 2.0 Вpp,
  щелчка при старте/стопе нет, срывов потока при переключении сеток нет.

## Как запускать

Инструменты (Windows): `C:\iverilog\bin\iverilog.exe`, `vvp.exe`;
Gowin 1.9.12.04 в `D:\Gowin\Gowin_V1.9.12.04_x64`.

```powershell
# регрессия (все стенды, ~1.5 минуты)
cd rtl
python regression.py

# модели ASRC v2 (numpy): числа из SPEC_ASRC_V2.md
cd rtl\asrc
python asrc_v2_model.py
python asrc_p_sweep.py
python gen_asrc_fd_coef.py     # перегенерация таблиц (перезапишет asrc_fd_coef.v)

# сборка ПЛИС (после любой правки RTL — обязательно с перебором)
cd rtl
python sweep_place_route.py    # Place/Route, гейт через check_sta.py
python check_sta.py            # Fmax >= 112.892 МГц, TNS 0
```

Прошивка (SRAM, volatile) — `programmer_cli --device GW5A-25B --cable "USB Debugger A"
--location 753 --run 2 --fsFile <абсолютный путь к .fs>`. Относительный путь CLI не
принимает.

## Что внутри архива

| Путь | Что это |
|---|---|
| `PASSPORT.md` | паспорт проекта: тактирование, архитектура, ресурсы, состояние, открытые вопросы |
| `ARCHITECTURE_REVIEW.md` | разбор по блокам с вердиктами, бюджеты DSP/тактов, таблица пинов J3 |
| `SPEC_ASRC_V2.md` | спецификация нового ядра: числа модели, решения, §9 — текущий статус и дефект |
| `RELEASE_HISTORY.md`, `VERIFY_112M.md`, `HANDOFF_NEW_AGENT.md` | история ревизий и точки входа |
| `rtl/*.v` | топ и блоки: `dac_top`, `dt_chain`, `interp_cascade`, `hb_stage`, `sdm_core`, `cic128`, `mbd_out`, `i2s_tx`, `spi_init`, `fade_muten`, `fade_lut`, `fault_agg` |
| `rtl/asrc/*.v` | ASRC: `asrc_rx_i2s`, `asrc_feeder`, `asrc_servo`, `asrc_core_t`, `asrc_hb3s`, `asrc_lag`, `asrc_dec2` (текущий тракт) и `asrc_fd` + `asrc_fd_coef` (v2, в работе) |
| `rtl/tb_*.v`, `rtl/asrc/tb_*.v` | стенды, включая `tb_fade_muten`, `tb_fault_agg`, `tb_asrc_fd`, `tb_sdm_core`, `tb_mbd_out` |
| `rtl/regression.py`, `rtl/check_sta.py`, `rtl/sweep_place_route.py` | регрессия, гейт тайминга, перебор Place/Route |
| `rtl/asrc/asrc_v2_model.py`, `asrc_p_sweep.py`, `gen_asrc_fd_coef.py` | модель ASRC v2 и генератор таблиц |
| `rtl/*.py`, `rtl/asrc/*.py` | golden-модели модулятора и ASRC, анализ захватов ЛА |
| `rtl/impl/pnr/sdm_dbg.fs`, `.rpt.txt`, `.tr`, `.log` | прошитый битстрим и отчёты PnR/тайминга |

## Известные ограничения (не дефекты)

- AA-фильтра в текущем (прошитом) тракте нет: содержимое выше 22.05 кГц складывается в
  полосу. Именно это исправляет ASRC v2 (−50 дБ на 23 кГц, −90…−115 дБ выше 24 кГц).
- `MUTEN` (J3.29, пин L8) не имеет внешнего pull-down: при пропадании клока ПЛИС пин
  замерзает. Требование к плате — резистор на землю.
- T6 (legacy debug top `dt_dbg`) — SKIP: модуль не входит в `dac.gprj` и его dump-FSM
  сломан исторически.
- `mbd_out.k_ready` нигде не используется как backpressure; тракт держится на совпадении
  темпов (1 код на слот). В штатном режиме не проявляется.
