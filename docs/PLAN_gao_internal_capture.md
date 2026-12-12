# План: GAO internal capture (debug-сборка; release не трогаем)

Статус: **P1**, после функционального sign-off. Цель — наблюдать внутренние сигналы
через JTAG (GAO), без вывода быстрых шин на J3.33–40 (именно это давало SSO-наводку на
LRCK). Release-проект и его `.fs` (0x09F3) остаются без изменений.

## 1. Что уже подтверждено

- `.gao` — **XML 3.0** (`GAO_CONFIG → AoCore`): `sample_clock`, `trig_type`,
  `storage_depth`, `capture_amount`, `window_num`, `trigger_pos`, `implementation`,
  `module_name`; `<SignalList><Signal>net[bit]</Signal>…`; `<Triggers><Trigger index=…>`.
- **CLI `gao_sh.exe`** (SUG114, гл. 5):
  `gao_sh -gao <file> -cable FT2CH -location <loc> -device GW5A-25 -device_version B
   -out cap.vcd cap.csv -report cap.json -overwrite -auto_run N
   -force_trigger_timeout S -stop_timeout S`
  В руководстве есть пример именно для GW5A-25/B; экспорт VCD/CSV/PRN/GWD + JSON.
- В IDE есть `GAOIns`/`RtlGAOIns` — вставка GAO-ядра в RTL/проект; ядро использует BSRAM
  и JTAG-хаб.

## 2. Что снимать и каким тактом

| задача | sample_clock | глубина | окно |
|---|---|---|---|
| тайминги mute/kill/fade | `u_dac/fs_tick` (44.1 кГц) | 4096–8192 | 93–186 мс |
| kill/stream_ok вокруг события | `u_dac/clk25` (112.896 МГц) | 4096 | 36 мкс |
| MBD bit-exact | `u_dac/mbd_bck_w` (5.6448 МГц) | 4096 | 0.73 мс |

Сигналы-кандидаты (имена уточнить по post-synth netlist):
`stream_ok`, `locked`, `fault_kill`, `fade_mst[2:0]`, `fade_gph[15:0]`, `gain_r[17:0]`,
`muten_r`, `dbg_xint[28:0]` (xq), `mbd_w[6:0]`, `mbd_bck_w`, `dbg_status[15:0]`,
`fault_src[7:0]`.

## 3. Работы

1. Взять **копию/отдельный debug-проект** (например, `dac_gao.gprj`, top
   `dac_rel_gao_top`) и вставить GAO IP (RtlGAO / GAO IP) — release-проекты не менять.
2. Сгенерировать `.gao` XML скриптом из post-synth netlist: сигналы, `sample_clock`,
   `storage_depth`, триггер (например, `fault_kill` rising или `!stream_ok`), pre/post.
3. Собрать debug-`.fs`, проверить Fmax/ресурсы (BSRAM!) и записать в отчёт.
4. Прошить debug-образ (`--run 2`), снять: `gao_sh -gao … -cable FT2CH -location 16689
   -device GW5A-25 -device_version B -out cap.vcd -report cap.json -overwrite`.
5. Разобрать VCD/CSV Python-скриптом; сверить:
   - mute/kill/fade с точностью до такта clk25 (8.86 нс);
   - MBD-коды окна против `dt_model_st`/T9 (bit-exact);
   - триггерные события (kill, потеря/возврат `stream_ok`).
6. Задокументировать результаты; release-`.fs` не пересобирать.

## 4. Бюджет и риски

- BSRAM: `storage_depth × ширина`; 4096×32 ≈ 7 блоков (18 Кбит/блок), 8192×16 ≈ 7;
  release 25/56, AA 29/56 — влезает, но с AA проверять. GAO-ядро — только в debug.
- GAO меняет размещение/тайминг → проверить Fmax и регрессию; в release не входит.
- Кабель эксклюзивен: `gao_sh` и `programmer_cli` не одновременно; устройство уже должно
  быть прошито `.fs` с GAO-ядром.
- Имена сигналов в XML — сетевые после синтеза; при переименованиях (см.
  `PLAN_naming_audit.md`) обновлять генератор XML.
- Поддержка GW5A подтверждена SUG114; при первом билде проверить, что GAO IP для
  GW5A-25B доступен в IDE.

## 5. Критерии приёмки

- Снят kill/mute с разрешением 1 такт; тайминги совпадают с RTL/T34 (88/128/441/4410).
- MBD-окно совпадает с моделью bit-exact.
- Debug-сборка: Fmax/TNS зафиксированы, регрессия не хуже текущей.
- Release 0x09F3 и его `.fs` не изменены.

## 6. Ссылки

- SUG114-3.5E, гл. 4–5 (GUI/CLI), пример `.gao` — `IDE/data/examples/FFT/src/FFT.gao`.
- `rtl/tools/mute_timeline.py`, `mbd_to_wav.py` — разбор захватов.
- `docs/MUTE_BEHAVIOR_2026-12-02.md` — эталонные тайминги mute.
