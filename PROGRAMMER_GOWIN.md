# Программатор Gowin: рабочая инструкция для агентов (GW5A-25B, Tang Primer 25K)

Дата: 21.11.2026. Всё ниже, помеченное **[ПРОВЕРЕНО]**, выполнено на этой плате в этой
сессии (или в сессии скилла 21.11, см. `..\changelog\20261121-gowin-programmer-skill.md`).
Источники для остального: SUG502-2.5.2E (Programmer User Guide), UG714-1.0.4E (Arora V
Programming and Configuration Guide), UG290-2.9E.

Полная библиотека: скилл `.kilo/skills/gowin-flash/` (`SKILL.md`,
`references/programmer-cli-reference.md`, `references/gw5a-25-tang-primer-25k.md`,
`references/troubleshooting.md`, `scripts/gowin-programmer.ps1`). Этот файл — короткая
проектная выжимка, чтобы не грузить скилл ради рутины.

---

## 0. TL;DR — что нужно в 95 % случаев

```powershell
$cli = 'D:\Gowin\Gowin_V1.9.12.04_x64\Programmer\bin\programmer_cli.exe'
$fs  = 'D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\impl\pnr\sdm_dbg.fs'

& $cli --device GW5A-25B --run 0  --location 753                      # ID / UserCode / Status
& $cli --device GW5A-25B --run 2  --location 753 --fsFile $fs          # SRAM (волатильно)
& $cli --device GW5A-25B --run 54 --location 753 --fsFile $fs          # ПЗУ: Erase,Program,Verify
& $cli --device GW5A-25B --run 66 --location 753 --fsFile $fs          # ПЗУ: сверка
& $cli --device GW5A-25B --run 2  --location 753 --fsFile $fs          # вернуть SRAM после ПЗУ-операций
```

**Идентификатор сборки — `UserCode`, а не MD5 `.fs`.** MD5 меняется при каждой пересборке
(в шапку `.fs` пишется `Created Time`). UserCode читается из шапки файла (`//UserCode: ...`)
и из платы (`--run 0` / `--run 73`); их совпадение = на плате именно этот файл.

---

## 1. Инструменты и железо

| | значение |
|---|---|
| CLI | `D:\Gowin\Gowin_V1.9.12.04_x64\Programmer\bin\programmer_cli.exe` (V1.9.12.04 b2743) |
| Кабель | `USB Debugger A/0/753/null` **[ПРОВЕРЕНО]**; `USB Debugger A/1/754` — фантом, **никогда не использовать** |
| ПЛИС | `GW5A-25B`, ID `0x0001281B` **[ПРОВЕРЕНО]** |
| Внешний SPI-флеш | JEDEC `0x0B4017`, 8 МБ / 64 Мбит **[ПРОВЕРЕНО]** |
| Встроенный флеш битстрима | нет (только 128-бит OTP eFuse) — операции embFlash неприменимы |
| SecurityBit | ON: чтение SRAM назад запрещено, поэтому `--run 4` **всегда** пишет `Verify failed at 0` |
| Обязательные аргументы | `--device GW5A-25B`, `--location 753`, абсолютный `--fsFile`; `--cable "USB Debugger A"` рекомендуется |

Правила:
- Один `programmer_cli` за раз: два процесса дают `Error: Cable failed to open via the location`.
- `--output <файл>` в этой сборке файл не создаёт — снимайте stdout.
- `--scan-cables` безопасен; `--scan-cables F` / `L` — то же с деталями.
- `--cable "USB Debugger A"` рекомендуется указывать явно; в командах ниже он опущен,
  потому что `--location 753` уже выбирает нужный кабель, а `754` — фантом.

---

## 2. Операции для Arora V (GW5A-25B)

Поддерживаются (SUG502 табл. 4-6) **[ПРОВЕРЕНО на этой плате]**:

| `--run` | Операция | Что делает с платой |
|---|---|---|
| 0 / 73 / 74 | Read Device Codes / User Code / Status | ничего, читает |
| 2 | SRAM Program | загружает SRAM (волатильно), дизайн работает сразу |
| 3 / 4 | SRAM Read / Program+Verify | **не работают** из-за SecurityBit (`Verify failed at 0`) |
| 16 / 17 | SRAM через JTAG-1149 | не нужны при обычном кабеле |
| 1 | Reprogram (из флеша) | **на остановленной ПЛИС ничего не делает** (статус остаётся `0x30004460`) |
| 51 | exFlash Detect ID | печатает JEDEC, **останавливает дизайн** (`0x30020020`) |
| 52 | exFlash Bulk Erase | стирает всё, необратимо |
| 53 / 54 | exFlash Erase,Program / +Verify | пишет ПЗУ (персистентно) |
| 66 | exFlash Verify | сверяет ПЗУ с `.fs`, **останавливает дизайн** |
| 68 / 69 | то же через GAO-Bridge | нужна отдельная обвязка |

**Ловушка [ПРОВЕРЕНО, стоила переподключения платы].** В общем списке `--help` есть
`8/9/11` («exFlash Erase,Program[,Verify]»), но **для Arora V они не поддерживаются**.
`--run 9` возвращает `spi flash not found` за 0.8 с, после чего движок конфигурации
перестаёт отвечать по JTAG: `--run 0/73/1` дают `Gowin Device not found` или
`ID/UserCode/Status = 0x00000000`, дизайн потушен, из CLI **не восстанавливается**.
Лечение — только RESET на плате или снятие питания; после него плата грузится из ПЗУ.
Для GW5A-25B использовать только `51/52/53/54/66`.

---

## 3. Статус-регистр (`--run 0` / `74`)

Наблюдаемые значения **[ПРОВЕРЕНО]**:

| Status | Смысл |
|---|---|
| `0x70026020` | норма: `wakeup=1`, `done_final=1`, дизайн работает |
| `0x30020020` | ПЛИС в edit mode после flash-операции: `wakeup=0`, `done_final=0`, дизайн потушен → `--run 2` |
| `0x30004460` | после `--run 1` на остановленной ПЛИС: остаётся неконфигурированной |
| `0x00000000` | JTAG-цепочка не отвечает (последствие неподдерживаемой операции, обрыв, питание) → power cycle |

Биты (UG714): 10 `nj_active_r`, 9 `auto_boot_1st_fail`, 8 `prgm_spi`, 7 `edit_mode`,
5 `memory_erase`, 4 `auto_boot_2nd_fail`, 3 `time_out_r`, 2 `id_fail_r`.

---

## 4. Сценарии

### 4.1 Прочитать, что на плате

```powershell
& $cli --device GW5A-25B --run 0 --location 753
# ID Code 0x0001281B; User Code = //UserCode из .fs; Status 0x70026020
```

### 4.2 Загрузить SRAM (обычная работа, стенд)

```powershell
& $cli --device GW5A-25B --run 2 --location 753 --fsFile $fs    # 5–6 с
& $cli --device GW5A-25B --run 0 --location 753                # UserCode должен совпасть с файлом
```

Перед этим битстрим обязан пройти гейт STA (`python rtl\check_sta.py` → `GATE : PASS`;
порог — эффективный период с джиттером 8.708 нс = 114.837 МГц). После любой правки RTL —
новый перебор Place/Route (`python rtl\sweep_place_route.py <place:route> ...`).

### 4.3 Записать ПЗУ (внешний SPI-флеш, персистентно)

Порядок **[ПРОВЕРЕНО 21.11.2026, revH7b UserCode 0xAAC9]**:

```powershell
& $cli --device GW5A-25B --run 51 --location 753                                    # JEDEC 0x0B4017
& $cli --device GW5A-25B --run 54 --location 753 --fsFile $fs                       # 33 с, «Program and Verify Flash successfully»
& $cli --device GW5A-25B --run 66 --location 753 --fsFile $fs                       # 17 с, «Verify Flash successfully»
& $cli --device GW5A-25B --run 2  --location 753 --fsFile $fs                       # вернуть SRAM, Status 0x70026020
```

Что происходит:
- `--run 54` печатает `Programmning Flash ends at 0x00D4200` — это ~869 КБ образа;
- после flash-операций дизайн потушен (`0x30020020`), поэтому шаг `--run 2` обязателен,
  если плата должна работать сразу;
- **проверить именно загрузку из ПЗУ** можно только снятием питания: после power cycle
  `--run 0` должен показать UserCode файла. `--run 1` для этого не годится (см. §2).

Цена: образ по адресу `0x000000` перезаписывается безвозвратно — **CLI не умеет читать
флеш в файл**, бэкапа нет. Golden-адрес по умолчанию `0x800000` на 8-МБ микросхеме лежит
за её концом, поэтому fallback здесь не задействован.

### 4.4 SVF и конвертация

```powershell
& $cli --svfcreate --svf_frequency 2.5 -r 2 --fsFile $fs -d GW5A-25B   # проверенная форма
& $cli --filestransform 1 --files $fs                                  # -> merged.bin рядом с .fs
```

Короткие формы `--svfcreate --fsFile $fs` и `--filestransform 1 --fsFile $fs`
не проверены. Для SVF и конвертации использовать явные формы выше:
`Programmer\bin\output.svf` (не в каталог проекта), `merged.bin` — рядом с `.fs`.

---

## 5. Восстановление (playbook)

| Симптом | Причина / действие |
|---|---|
| `Gowin Device not found`, все ID = 0 | Неподдерживаемая flash-операция (8/9/11), обрыв или потеря питания. **RESET / power cycle**, из CLI не лечится. |
| `spi flash not found` на `--run 9` | Операция не для Arora V. Немедленно прекратить, использовать 51/54/66. |
| Дизайн потух, `0x30020020` | Норма после 51/66. `--run 2`. |
| `Verify failed of at 0` на `--run 4` | SecurityBit ON — не дефект. Проверяйте `--run 2` + UserCode. |
| `Verify Flash Failed!` на `--run 66` | Во флеше другой образ. Не делать bulk erase, пока не ясно, какой нужен. |
| `Cable failed to open via the location` | Второй `programmer_cli`/GUI держит кабель. Убить процессы, повторить. |
| Кабелей два | `753` — рабочая плата, `754` — фантом. Всегда `--location 753`. |
| `--run 2` «Finished», но ничего не работает | Сверить UserCode с нужным `.fs`; проверить питание/осцилляторы. |
| Плата после power cycle показывает чужой UserCode | Он в ПЗУ; SRAM волатилен. Так и должно быть. |

---

## 6. Чек-лист перед записью ПЗУ

- [ ] `python rtl\check_sta.py` → `GATE : PASS` (Fmax ≥ 114.837 МГц с джиттером, TNS 0).
- [ ] `--run 0` показывает ID `0x0001281B` (та плата) и текущий UserCode.
- [ ] UserCode в шапке `.fs` — ожидаемый; файл — из `rtl\impl\pnr\sdm_dbg.fs` последней сборки.
- [ ] Понятно, что прежний образ ПЗУ теряется безвозвратно (readback нет).
- [ ] После записи: `--run 66` → OK, `--run 2` → `0x70026020`, затем power cycle → UserCode совпал.

## 7. Что не делать

- Не использовать `--run 8/9/11` на GW5A-25B.
- Не запускать `--run 10`/`52` (bulk erase) без явного требования — это стирание всего флеша.
- Не трогать `--key*`, OTP и golden-адрес: необратимо.
- Не полагаться на MD5 `.fs` и не считать `--run 4` рабочим тестом.
- Не оставлять плату после flash-операции в состоянии `0x30020020` — вернуть `--run 2`.

---

## 8. Где смотреть дальше

- Все операции и опции: `..\.kilo\skills\gowin-flash\references\programmer-cli-reference.md`.
- Плата, транскрипты, модель памяти/загрузки: `..\.kilo\skills\gowin-flash\references\gw5a-25-tang-primer-25k.md`.
- Разбор отказов: `..\.kilo\skills\gowin-flash\references\troubleshooting.md`.
- Готовая PowerShell-обёртка (`scan/info/status/program/flash/detect-flash/verify-flash/svf/convert`):
  `..\.kilo\skills\gowin-flash\scripts\gowin-programmer.ps1` — запускать через
  `powershell -NoProfile -ExecutionPolicy Bypass -File <путь>`.
- Сборка и гейт STA: скилл `gowin-build`; проект — `README_VERIFY.md`.
