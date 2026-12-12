# Мануал для ИИ-агентов — siggen

Операционное руководство по генератору `rtl/tools/siggen/siggen.py`. Техническое описание и результаты проверки — `SIGGEN_PASSPORT.md`.

## 0. Контракт

- Инструмент неинтерактивный: один вызов — один результат; прогресса и запросов нет.
- Машинный результат — `--json <path>` или `--json -` (только JSON в stdout).
- Коды возврата: `0` успех, `2` аргументы, `3` устройство, `4` поток/underrun, `5` проверка не прошла, `6` формат не поддержан, `7` громкость/mute, `130` Ctrl+C.
- Все уровни и длительности задаются явно; секунды переводятся в отсчёты по `fs`.
- Не менять RTL, `.cst`, `.gprj`, битстрим и не прошивать ПЛИС ради задач генератора.
- Не использовать shared-режим и ресемплинг для эталонных проверок.
- Не доверять коду возврата захвата ЛА: проверять сохранённый `.sr`.

## 1. Быстрый старт

```powershell
$SIG = 'D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\tools\siggen\siggen.py'
$SEQ = 'D:\Gowin\Gowin_V1.9.12.04_x64\IDE\data\examples\primer25k_sdm\rtl\tools\siggen\seq_example.json'

python $SIG selftest
python $SIG caps --device REFLEX --probe --json caps.json
python $SIG tone --wave sine --freq 1000 --amp -6 --fs 48000 --dur 1 --out t.wav
python $SIG play --in t.wav --device REFLEX --json play.json
```

Ниже `siggen` — сокращение для `python $SIG`; команды с относительными путями (`rtl\...`) выполняются из корня проекта. `--script` ищется от текущего каталога, а `csv` внутри `seq.json` — от каталога сценария.

Ожидаемо: `RESULT: PASS (20 checks)`, в `caps.json` — подтверждённые форматы и `volume: {status: ok, db: 0.0}`, в `play.json` — `underflows: 0`.

## 2. Cheatsheet

| Задача | Команда |
|---|---|
| Список устройств | `siggen devices --json -` |
| Форматы карты | `siggen caps --device REFLEX --probe` |
| DC | `siggen dc --level 0.25 --fs 48000 --samples 48000 --out dc.raw` |
| DC в LSB | `siggen dc --level 1234567lsb --bits 24 --out dc.wav` |
| Рампа | `siggen ramp --start -0.5 --end 0.5 --samples 480000 --out ramp.wav` |
| Ступенька | `siggen step --from -0.25 --to 0.25 --at 100 --samples 200 --out step.raw` |
| Синус | `siggen tone --freq 997 --amp -3 --dur 10 --out t.wav` |
| Меандр | `siggen tone --wave square --freq 1000 --amp -6 --duty 0.5 --out sq.wav` |
| Целое число периодов | `siggen tone --freq 23000 --fs 192000 --amp -6 --cycles 4096 --out a23.raw` |
| Противофаза | `siggen tone --freq 1000 --amp -6 --antiphase --out t.wav` |
| Мультитон | `siggen multitone --tones "997:-6:0;7020:-9:90" --dur 1 --out mt.wav` |
| Произвольная форма | `siggen arbitrary --csv arb.csv --samples 1000 --norm peak --out arb.wav` |
| Сценарий | `siggen seq --script $SEQ --out seq.raw --json r.json` |
| Отчёт seq без файла | `siggen seq --script $SEQ --json -` |
| Воспроизведение | `siggen play --script $SEQ --device REFLEX --loop --duration 10` |
| Готовность | `siggen play ... --ready-file ready.json` |
| Шов лупа | `siggen play ... --loop --loop-gap-ms 5` |
| Проверка файла | `siggen check --in t.wav --expect freq_hz=997 --expect peak_db=-3` |
| Self-test | `siggen selftest` |

Уровни: голое число — доля FS; `-3db`, `0.25fs`, `1234567lsb` — явные единицы. Пара `L,R` через запятую.

## 3. JSON-отчёты

### 3.1 Генератор

```json
{
  "tool": "siggen", "version": "1.1", "command": "dc",
  "fs": 48000, "bits": 24, "channels": 2, "frames": 9600,
  "seconds": 0.2, "peak_lsb": 2097152,
  "format": "raw", "file": "...", "bytes": 57600, "sha256": "...",
  "level_lsb": [2097152, -2097152]
}
```

Для `hex` со стерео: `files: [l.hex, r.hex]`, `sha256` — объект с двумя хешами.

### 3.2 `caps`

`device` (index/name/hostapi), `supported[]`, `verified[]` (только с `--probe`, иначе `null`), `rejected[]`, `volume`, `notes`. Считать формат доступным только если он в `verified`; `supported` — предварительная оценка API.

### 3.3 `play`

`device`, `exclusive`, `loop`, `sha256_payload`, `bytes`, `volume`, `elapsed_s`, `frames_done`, `underflows`, `status_events` — как раньше. Добавлено:

- `loop_period_frames`, `loop_period_s` — длина итерации с учётом `--loop-gap-ms` (вне `--loop` — `null`);
- `loop_gap_frames` — вставленная тишина в отсчётах;
- `device_format` — фактически открытый формат `{fs,bits,channels}` (в `--dry-run` — `null`);
- `status_log` — события callback со статусом: `{t_monotonic, kind: "output_underflow"|"other", underflow}`; счётчики `underflows`/`status_events` сохранены.

`sha256_payload` и `bytes` относятся к базовому сигналу (без gap), `frames` — к базовому сигналу; длина итерации видна в `loop_period_frames`.

`--ready-file <path>` пишет **атомарно** JSON после успешного `stream.start()` (до окончания проигрывания):

```json
{"ready":true,"t_monotonic":123.4,"t_wall":"2026-11-21T00:00:00+00:00",
 "fs":48000,"bits":24,"channels":2,"loop":true,"frames":7200,
 "sha256_payload":"..."}
```

В stderr печатается одна строка `ready`. При ошибке до старта и при `--dry-run` файл не создаётся. Для эталона требование: `underflows == 0`; при серийном прогоне смотреть `status_log` конкретной итерации.

### 3.4 `check`

`stats.left/right`: `dc_lsb`, `dc_db`, `min/max_lsb`, `peak_lsb/db`, `rms_lsb/db`, `clipped`, `freq_hz`, `freq_zero_cross_hz`; плюс `sha256` файла и `mismatches[]`. Ключи `--expect`: `dc_lsb`, `freq_hz`, `peak_db`, `rms_db`, `clipped`, `dc_db`. Допуски: 0.5 Гц для `freq*`, 1 LSB для `*lsb`, 0.01 для остальных; переопределяются `--tol`.

## 4. `seq.json`

Полная схема — `SIGGEN_PASSPORT.md` §6. Минимум:

```json
{"version":1,"sample_rate":48000,"channels":2,"bit_depth":24,
 "segments":[{"type":"marker","samples":64},
             {"type":"dc","samples":4800,"level":0.25},
             {"type":"ramp","samples":4800,"start":-0.25,"end":0.25},
             {"type":"tone","samples":48000,"freq":997,"amp":-6}]}
```

Правила: длительности в отсчётах; `bit_depth` и `sample_rate` должны совпадать с `--bits/--fs`, если заданы; `repeat` — один уровень вложенности; пик проверяется до записи; для `arbitrary` путь `csv` относителен каталога сценария.

Маркер: 64 отсчёта, LFSR `0xACE1`, `±(FS-1)`, R = −L. Использовать первым сегментом для поиска начала в захвате.

Отчёт `seq` (с `--out` или только `--json`; без `--out` разрешён при наличии `--json`) содержит `segments`:
`[{"index":0,"type":"marker","start_sample":0,"frames":64}, ...]`. Для `repeat` сегменты развёрнуты в плоский список; у детей есть `parent_index` (индекс repeat-сегмента в исходном `segments[]`) и `iteration` (0…count−1). Гарантии: `sum(frames) == frames` и монотонные `start_sample`.

## 5. Рецепты

### 5.1 Векторы для симуляции (26 бит, Q1.25)

```powershell
python $SIG dc   --level 0.25 --bits 26 --channels 1 --samples 260 --out dc.hex
python $SIG ramp --start -0.25 --end 0.25 --bits 26 --channels 1 --samples 260 --out ramp.hex
```

В `tb_asrc_fd.v`:

```verilog
reg signed [25:0] mem [0:259];
initial $readmemh("dc.hex", mem);
...
y = $signed(mem[i]);
```

Проверено в Icarus: hex — доп. код, ширина 7 цифр, `$signed` даёт верный знак. Для 48k/24-битного тракта использовать `--bits 24`.

### 5.2 Проверка файла до подачи

```powershell
python $SIG check --in ramp.raw --fs 48000 --bits 24 --channels 2 --expect dc_lsb=0 --json -
```

Рампа: `dc_lsb≈0`, `min_lsb/max_lsb` — заданные концы. DC: `dc_lsb` равен коду. Синус: `freq_hz` и `peak_db` в допуске.

### 5.3 Воспроизведение в REFLEX

```powershell
python $SIG play --in t.wav --device REFLEX --json play.json
python $SIG play --script $SEQ --device REFLEX --loop --duration 10 --ready-file ready.json --json play.json
python $SIG play --script $SEQ --device REFLEX --loop --loop-gap-ms 5
```

`ready.json` появляется после старта потока (до окончания), `play.json` — только по завершении. `--loop-gap-ms` вставляет цифровую тишину между итерациями (по умолчанию 0 — прежний шов отсчёт-в-отсчёт); число отсчётов = `round(N·fs/1000)`, работает и с `--in`, и с `--script`. Проверить `underflows == 0` и `status_log`; если `volume.status == ok` и `db != 0`/`mute` — выставить 0 дБ или осознанно `--volume-ok`. Без звука: `--dry-run`.

### 5.4 Форматы карты

```powershell
python $SIG caps --device REFLEX --rates 44100,48000,96000,192000 --bits-list 16,24 --probe --json -
```

На REFLEX подтверждены 44.1/48/88.2/96/176.4/192 кГц × 16/24/32 бита (exclusive); 32 кГц нет. 192 кГц на I2S всё равно 16-битный слот.

### 5.5 Прямой захват J3.30–32 и сверка

> Каналы ниже — состояние конкретной сборки (`bb7ca16`) на 20.11; это авторский контекст стенда, а не свойство генератора. Перед захватом подтвердить карту у автора/контрольным захватом.

```powershell
$SL = 'C:\Users\HOME\Downloads\sigrok-cli-SLogic-2.3.2-windows-x86_64.exe'
& $SL --driver sipeed-slogic-analyzer `
  --config 'logic_channels=16:samplerate=25m:voltage_threshold=1.7-1.7:pattern=Normal' `
  --samples 2000000 -o cap.sr -O srzip
python rtl\asrc\analyze_sr_i2s.py cap.sr 6 3 7 48000
```

Для echo-билда (J3.1–8 = эхо входа): BCK = D6, LRCK = D3, DIN = D7. Для старого билда (J3.1–8 = дубль MBD) — MBD BCK на D6, данные MBD1…7 = D3,D7,D4,D5,D0,D1,D2; статус J3.33–36 → D14/D12/D13/D15.

Побитовая сверка (48k/24, Philips, 64 BCK/кадр):

```python
import re, zipfile, numpy as np
def decode(path, bck=6, lrck=3, din=7, bits=24):
    z = zipfile.ZipFile(path)
    meta = z.read('metadata').decode('utf-8', 'replace')
    us = int(re.search(r'unitsize=(\d+)', meta).group(1))
    u = np.frombuffer(z.read('logic-1-1'), np.uint8 if us == 1 else '<u2')
    b = lambda c: ((u >> c) & 1).astype(np.uint8)
    up = np.flatnonzero((b(bck)[1:] == 1) & (b(bck)[:-1] == 0)) + 1
    lr = b(lrck)[up]
    st = np.flatnonzero((lr[1:] == 0) & (lr[:-1] == 1)) + 1
    d = b(din)
    def val(idx):
        v = 0
        for x in idx: v = (v << 1) | int(x)
        return v - (1 << bits) if v & (1 << (bits - 1)) else v
    L = []
    for s in st:
        if s + 64 <= len(up):
            L.append(val(d[up[s + 1:s + 1 + bits]]))
    return np.array(L)
```

Далее сравнить с `siggen.read_wav(...).left` на целом числе периодов/по смещению; для DC — все отсчёты равны коду, для рампы — 0 отличий.

## 6. Стенд и маппинг

> **Это контекст стенда, а не свойство генератора.** Карта каналов ЛА и назначение пинов — отдельные указания автора на текущую сборку; прошивка меняет мультиплексирование. Перед захватом уточнить карту у автора или перепроверить контрольным захватом; не переносить её из прошлых сессий автоматически.

- Транспорт: STM32F446 (REFLEX), I2S в **J3.30 (BCK), J3.31 (LRCK), J3.32 (DIN)**, 3.3 В, pull-up на стороне ПЛИС.
- ЛА: SLogic16U3, S/N 202610230557; 16 каналов; порог 1.7 В; закрыть PulseView перед захватом.
- Echo-сборка `bb7ca16` (20.11): J3.1–8 — эхо входа; **D6/D3/D7**; статус D12–D15 = 1/1/1/0.
- Старый билд: J3.1–8 — дубль MBD; MBD BCK D6; данные D3,D7,D4,D5,D0,D1,D2 (MBD1…7).
- Комментарии `dac.cst` для J3.1–8 устарели (D3/D6 перепутаны) — верить захвату, не комментарию.

## 7. Ошибки и диагностика

| Симптом | Действие |
|---|---|
| `error: device selector ... ambiguous` | указать индекс из `devices`; WASAPI выбирается автоматически, если он один |
| `format ... not supported` (код 6) | `caps --probe`; на REFLEX нет 32 кГц; 192k USB exclusive подтверждён для 16/24/32, но I2S-транспорт отдаёт 16-битный слот |
| `endpoint volume is not 0 dB` (код 7) | выставить 0 дБ/снять mute или `--volume-ok` |
| `sounddevice is not available` | `pip install sounddevice`; файловые команды работают без него |
| `underflows > 0` (код 4) | уменьшить `--buffer-ms`? нет — увеличить; закрыть нагрузку; проверить USB-порт |
| ЛА: `No devices found` / `in use` | кабель USB3, закрыть PulseView, переподключить |
| Захват короче запрошенного | на 16 каналах/25 МГц фактический предел ≈2^21 отсчётов; уменьшить запрос |
| Данные ЛА «мусор» при 8 каналах/100 МГц | `unitsize` брать из metadata (может быть 2), не угадывать по числу probe |
| Имена устройств `????` | это кодировка консоли; JSON в UTF-8 корректен |

## 8. Подводные камни

1. **192 кГц**: 32 BCK/кадр, 16-битный слот; 24-битная точность невозможна. Ожидаемая ошибка ≤1 LSB (16 бит), ДД ≈ 92 дБ.
2. **Синус 1 кГц, захват 25 МГц**: до 1.2 % отсчётов могут отличаться на 1 LSB; для доказательства побитовости использовать DC с нечётным кодом и рампу.
3. **WASAPI exclusive**: только он даёт побитовость; shared/микшер/ресемплер запрещены для эталона.
4. **Громкость**: проверяется по endpoint, совпавшему по имени; при нескольких копиях устройства выбирается WASAPI.
5. **`seq` в памяти**: сценарий материализуется целиком; следить за `--max-mb`, для длинных потоков — короткий `--loop`.
6. **hex 26 бит**: только файл, не play/raw/WAV; стерео делится на `_l`/`_r`.
7. **Маркер** нужен для выравнивания захвата; без него начало ищем корреляцией/по DC-участку.
8. **ready-file**: создаётся только после `stream.start()`; при `--dry-run` и ошибке до старта файла нет. Старый файл не удаляется — использовать уникальный путь на прогон.
9. **`--loop-gap-ms`** имеет смысл только с `--loop`; при `>0` без `--loop` — код 2. Gap — цифровые нули, без фейда; `sha256_payload`/`bytes` относятся к базовому сигналу, длина итерации — в `loop_period_frames`.
10. **`seq` без `--out`** разрешён только вместе с `--json` (отчёт без записи файла).
8. **`--cycles`** несовместим с `--dur/--samples`; частота должна быть > 0.
9. **DC и рампа** задаются в LSB/долях FS; `0.25` — это 0.25 FS, не 0.25 дБ.

## 9. Что нельзя делать

- Менять RTL/битстрим или прошивать ПЛИС, чтобы «посмотреть сигнал»: для этого есть echo-билд и ЛА.
- Считать `supported` в `caps` доказательством: доказательство — `verified` после `--probe`.
- Использовать `--shared` для эталонных измерений.
- Подставлять `--volume-ok`, не проверив громкость, если результат должен быть эталонным.
- Доверять имени устройства без индекса при нескольких совпадениях.
- Оставлять `PulseView` открытым во время захвата.

## 10. Пути

| Что | Путь |
|---|---|
| Генератор | `rtl/tools/siggen/siggen.py` |
| Сценарий-пример | `rtl/tools/siggen/seq_example.json` |
| Паспорт инструмента | `SIGGEN_PASSPORT.md` |
| Паспорт проекта | `PASSPORT.md` |
| Декодер I2S | `rtl/asrc/analyze_sr_i2s.py` |
| SLogic launcher | `C:\Users\HOME\Downloads\sigrok-cli-SLogic-2.3.2-windows-x86_64.exe` |
| Icarus | `C:\iverilog\bin\iverilog.exe`, `vvp.exe` |
| Стенд REFLEX | WASAPI endpoint с «REFLEX DAC», громкость 0.0 дБ |
