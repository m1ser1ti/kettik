# Kettik

Лаунчер Windows-игр для Mac на Apple Silicon. Сам Windows не эмулирует: управляет готовыми открытыми компонентами (Wine, D3DMetal из Apple Game Porting Toolkit, DXVK) и хранит настройки запуска каждой игры.

Состояние: ранняя версия. Тестовая программа на Direct3D 11 запускается и рисует правильно; настоящие игры ещё не проверялись. Лаунчеры Epic Games и EA app на доступных открытых сборках Wine не устанавливаются (причины — в PLAN.md, раздел «Инженерный отчёт»). Подробности по этапам — в [PLAN.md](PLAN.md).

## Что нужно

- Mac с чипом Apple (M1 и новее), macOS 14 или новее, Rosetta 2.
- Xcode с Swift 5.9 или новее — для сборки.
- Сборки Wine. Сейчас Kettik ищет их в двух местах:
  1. `~/Library/Application Support/Kettik/runtimes` — собственный каталог (или `$KETTIK_HOME/runtimes`, если задана `KETTIK_HOME`);
  2. `~/Library/Application Support/heroic/tools` — то, что скачал Heroic Games Launcher.

  Сам Kettik сборки пока не скачивает. Проще всего один раз поставить их через Heroic (Game Porting Toolkit, Wine-Crossover, DXVK), а потом скопировать к себе командой `kettik-cli runtimes import`, чтобы не зависеть от Heroic.

Проверить машину: `bash scripts/check_env.sh`.

## Сборка и запуск

```bash
bash scripts/make_app.sh
open build/Kettik.app
```

В окне:

1. Кнопка «Бутылки» → создать бутылку. Бутылка — отдельное Windows-окружение; в одной может жить несколько игр. Создание занимает около 30 секунд.
2. Кнопка «+» → выбрать `.exe` игры и бутылку.
3. Кнопка «Играть». Лог запуска показывается внизу; если в нём найдена типичная проблема, над логом появится подсказка.

## Какую графику выбирать

| Сборка | Графика | Для чего |
|---|---|---|
| Game Porting Toolkit | D3DMetal | Игры на DirectX 11 и 12. Вариант по умолчанию. |
| Wine CrossOver | DXVK | Игры на DirectX 10 и 11. Работает ограничение FPS. |
| Wine Staging | DXVK | То же на более новой версии Wine. |
| любая | wined3d | Только старые игры (DirectX 9 и ниже). DirectX 11 через него на macOS не работает. |

## Скорость

- **ESync** — главный ускоритель: он убирает лишние обращения к серверу Wine при работе потоков. По замерам на тестовой сцене Kettik это +47 % FPS в смешанной нагрузке и до 2,3 раза в сцене с тяжёлой синхронизацией. Он включается сам, если сборка Wine бутылки его умеет (Game Porting Toolkit и CrossOver умеют, Staging нет): у новых игр сразу, у добавленных раньше — один раз при первом запуске обновлённого Kettik. Выключить его для отдельной игры можно переключателем в её окне.
- **MSync** (только CrossOver) быстрее ESync на чистой синхронизации, но в смешанной нагрузке давал рывки. Включается вручную.
- Все игры одной бутылки работают в одном режиме. Если в бутылке уже запущена программа с другими настройками, новая запустится в её режиме, и об этом будет строка в начале лога.
- **Нагрев.** У MacBook Air нет вентилятора: за 5–6 минут тяжёлой нагрузки FPS падает примерно на треть и затем держится на четверть ниже стартового. Ровнее всего игра идёт с ограничением кадров в её собственных настройках (вертикальная синхронизация или лимит).
- Режим Retina у Wine выключен, игры рисуются в 1470×956, а не в 2560×1664. Включать его не нужно: нагрузка на видеоядро вырастет вчетверо.

Свои замеры: `kettik-cli bench <бутылка>`, сводка — `python3 scripts/bench_report.py`. Цифры и методика — в ENGINEERING-LOG.md.

## Командная строка

Внутри приложения лежит `build/Kettik.app/Contents/MacOS/kettik-cli`:

```bash
kettik-cli runtimes                          # найденные сборки Wine с версиями Wine, D3DMetal и Mono
kettik-cli runtimes import                   # скопировать сборки из Heroic в свой каталог
kettik-cli bottle create main                # бутылка на Game Porting Toolkit
kettik-cli bottle create dx --runtime crossover
kettik-cli profile add MyGame --bottle main --exe /путь/к/game.exe --hud
kettik-cli run MyGame
kettik-cli report MyGame                     # отчёт для разбора проблем
kettik-cli doctor main                       # что в бутылке работает, а что нет (.NET, службы, функции Windows)
kettik-cli bench main --esync                # измерить скорость: FPS, худшие кадры, процессор, память, нагрев
kettik-cli bottle dotnet old                 # подключить .NET в бутылке, созданной старой версией Kettik
kettik-cli help
```

Данные лежат в `~/Library/Application Support/Kettik` (или в каталоге из переменной `KETTIK_HOME`): `bottles/<имя>/` с Windows-окружением и логами, `profiles/` с настройками игр.

## Тесты

```bash
bash scripts/test.sh                                              # быстрые тесты на поддельном Wine
bash scripts/build_tests.sh                                       # собрать тестовые Windows-программы (нужен mingw-w64)
KETTIK_REAL_WINE=1 bash scripts/test.sh --filter RealWineTests    # сквозная проверка на настоящем Wine, около минуты
KETTIK_SNAPSHOT_DIR=build/snapshots bash scripts/test.sh --filter SnapshotTests   # снимки окон в PNG
```

Тесты написаны на Swift Testing. Xcode для них не нужен: хватает Command Line Tools (`xcode-select --install`), `scripts/test.sh` сам подставляет путь к библиотеке. С установленным Xcode скрипт работает так же.

Тестовые Windows-программы:

- `tests/gfx_test.c` рисует треугольник через Direct3D 11, сверяет цвета пикселей, проигрывает звук и опрашивает XInput. Ею проверяется, что связка «сборка Wine + графика» рабочая.
- `tests/bench_test.c` — нагрузочная сцена Direct3D 11 с отдельными ручками для вызовов отрисовки, заполнения экрана и синхронизации потоков. Её запускает `kettik-cli bench`.
- `tests/api_probe.c` проверяет то, на чём ломаются установщики лаунчеров: .NET, функцию `TreeSetNamedSecurityInfoW` и полный цикл Windows-службы. Её запускает команда `kettik-cli doctor <бутылка>`.

## Чего ждать не стоит

- **Игры с античитом** (EasyAntiCheat, BattlEye, Vanguard) под Wine на Mac, как правило, не запускаются. Kettik не обходит ни античит, ни защиту от копирования.
- **Скорость.** Игра проходит двойной перевод: команды процессора x86 → ARM (Rosetta) и DirectX → Metal. Тяжёлые игры будут идти заметно медленнее, чем на сопоставимом ПК.
- **Обновления macOS** иногда ломают Wine; тогда нужна более новая сборка.

## Устройство

- `Sources/KettikCore` — модели, поиск сборок Wine, бутылки, запуск процессов, разбор логов.
- `Sources/KettikUI` — состояние приложения и окна SwiftUI.
- `Sources/KettikApp` — точка входа приложения.
- `Sources/kettik` — командная строка.
- `scripts/` — проверка окружения, сборка приложения и тестовой программы.

## Права на компоненты

Kettik не содержит и не распространяет Wine, DXVK и D3DMetal: он использует копии, которые уже лежат на машине пользователя. У Apple Game Porting Toolkit собственная лицензия, которая ограничивает его раздачу. Игры нужны свои, легально приобретённые.
