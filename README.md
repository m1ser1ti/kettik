<div align="center">

<img src="Resources/AppIcon.png" width="168" alt="Kettik icon">

# Kettik

**Play Windows games on Apple Silicon Macs — in one window, no virtual machines, no manual Wine tinkering.**

*"Kettik" means "let's go" in Kazakh.*

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?style=flat-square&logo=apple&logoColor=white)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-M1%E2%80%93M4-1d1d1f?style=flat-square)
![Swift 5.9](https://img.shields.io/badge/Swift-5.9-F05138?style=flat-square&logo=swift&logoColor=white)
![SwiftUI](https://img.shields.io/badge/SwiftUI-native%20app-0A84FF?style=flat-square)
![Tests](https://img.shields.io/badge/tests-112%20passing-34C759?style=flat-square)
![License](https://img.shields.io/badge/license-all%20rights%20reserved-8E8E93?style=flat-square)

</div>

---

## What it is

Kettik is a launcher that runs Windows games on a Mac. It doesn't emulate Windows itself — it orchestrates proven open components: **Wine**, **D3DMetal** from Apple's Game Porting Toolkit, and **DXVK**. Kettik picks the right stack for each game, keeps its settings, speeds up launches, and explains errors in plain language.

```mermaid
flowchart LR
    A["🎮 Windows game<br/>.exe"] --> B["Rosetta 2<br/>x86 → ARM"]
    B --> C["Wine<br/>Windows API"]
    C --> D{"Graphics"}
    D -->|DirectX 11/12| E["D3DMetal"]
    D -->|DirectX 10/11| F["DXVK + MoltenVK"]
    E --> G["Metal<br/>Apple GPU"]
    F --> G
```

## Features

| Feature | What you get |
|---|---|
| 🍾 **Bottles** | Every game lives in its own Windows environment with its own registry, files and logs. One bottle can host several games. |
| 🧠 **Automatic graphics choice** | Kettik reads the `.exe` import table (and the Unity or Unreal engine binaries), detects the DirectX version and bitness, and picks the right bottle — without launching the game. |
| ⚡ **Fast out of the box** | ESync is on by default: **+47 % FPS** under mixed load and **up to 2.3×** in thread-sync-heavy scenes. |
| 🎨 **Stutter-free shaders** | In DXVK bottles shaders compile in the background, and the shader cache lives in Kettik's folder — game files stay untouched. |
| 🎯 **FPS limit** | Frame cap for DXVK: smoother picture, less heat. |
| 📦 **Visual C++ in one click** | Official Visual C++ 2015–2022 installers are downloaded from Microsoft, verified by SHA-256 and installed silently in about 10 seconds. |
| 🩺 **Readable errors** | Kettik reads the log and tells you what went wrong: which DLLs are missing and where to get them, anti-cheat, graphics failures. "Copy report" gathers everything needed for troubleshooting. |
| ⌨️ **Command line** | Everything from the terminal, plus benchmarks: FPS, worst frames, CPU, memory, GPU and heat. |

## Which graphics backend to use

Usually you don't need to choose — Kettik does it for you. For the curious:

| Wine build | Graphics | Best for |
|---|---|---|
| **Game Porting Toolkit** (Wine 7.7) | D3DMetal | DirectX 11 and 12 — the default |
| **CrossOver** (Wine 8) | DXVK | DirectX 10 and 11, FPS limit supported |
| **Staging** (Wine 11) | DXVK | the same on the newest Wine, but no ESync |
| any | WineD3D | older games on DirectX 9 and below |

## Quick start

**Requirements:** a Mac with an M1 chip or newer, macOS 14+, Rosetta 2, Xcode or Command Line Tools with Swift 5.9+.

**Wine builds.** Kettik doesn't ship Wine. The easiest way is to install the builds once with [Heroic Games Launcher](https://heroicgameslauncher.com) (Game Porting Toolkit, Wine-Crossover, DXVK) and then copy them over:

```bash
kettik-cli runtimes import
```

**Build and run:**

```bash
bash scripts/check_env.sh     # check that everything is in place
bash scripts/make_app.sh      # build build/Kettik.app
open build/Kettik.app
```

**In the app:**

1. **Bottles** → create a bottle (about 30 seconds).
2. **＋** → choose the game's `.exe` — the bottle is picked automatically.
3. **Play.** The launch log is shown at the bottom, with error hints above it.

<details>
<summary><b>⌨️ Command line</b></summary>

<br>

The app bundle contains `Kettik.app/Contents/MacOS/kettik-cli`:

```bash
kettik-cli runtimes                          # detected Wine, D3DMetal and Mono builds
kettik-cli bottle create main                # a bottle on Game Porting Toolkit
kettik-cli bottle create dx --runtime crossover
kettik-cli bottle install main vcrun2022     # Visual C++ 2015–2022 from Microsoft
kettik-cli inspect /path/to/game.exe         # DirectX version, bitness, engine and suggested bottle
kettik-cli profile add MyGame --bottle main --exe /path/to/game.exe --fps 60
kettik-cli run MyGame
kettik-cli report MyGame                     # troubleshooting report
kettik-cli doctor main                       # what works in a bottle: .NET, services, Windows APIs
kettik-cli bench main --esync                # performance benchmark
kettik-cli help
```

Data lives in `~/Library/Application Support/Kettik` (or `$KETTIK_HOME`): bottles, game profiles, logs, shader cache and downloaded installers.

</details>

<details>
<summary><b>⚡ Performance and heat</b></summary>

<br>

- **ESync** removes extra round trips to the Wine server when threads synchronize. It's enabled automatically wherever the build supports it (Game Porting Toolkit and CrossOver).
- **MSync** (CrossOver) is faster on pure synchronization but caused stutter under mixed load, so it's opt-in.
- All programs in a bottle run in the same synchronization mode; Kettik keeps them consistent.
- **Heat.** A fanless MacBook Air loses about a third of its FPS after 5–6 minutes of heavy load. Games run most evenly with a frame cap.
- Wine renders at 1470×956 rather than full Retina — four times less work for the GPU.

</details>

<details>
<summary><b>🧪 Tests</b></summary>

<br>

```bash
bash scripts/test.sh                                              # 112 fast tests on a fake Wine
bash scripts/build_tests.sh                                       # Windows test programs (needs mingw-w64)
KETTIK_REAL_WINE=1 bash scripts/test.sh --filter RealWineTests    # end-to-end check on real Wine
```

Tests use Swift Testing. Custom Windows programs exercise the whole stack: `gfx_test` renders with Direct3D 11 and verifies pixels, `bench_test` generates load for benchmarks, `api_probe` checks .NET, services and Windows APIs.

</details>

## What not to expect

> ⚠️ **Important**
>
> **Games with kernel-level anti-cheat** (EasyAntiCheat, BattlEye, Vanguard, EA AntiCheat) don't run under Wine on macOS. Kettik does not bypass anti-cheat or copy protection and is intended only for legally purchased games.

- **Performance.** Games go through a double translation: x86 → ARM and DirectX → Metal. Demanding games run slower than on a comparable PC.
- **Launchers.** The EA app and Epic Games Launcher can't be installed inside Kettik yet.
- **macOS updates** sometimes break Wine — a newer build is then required.

## Project layout

```
Sources/
├── KettikCore   models, Wine discovery, bottles, launching, log analysis, component installs
├── KettikUI     app state and SwiftUI windows
├── KettikApp    app entry point
└── kettik       command-line tool
scripts/         environment check, app build, icon, test programs
tests/           tests and Windows test programs in C
```

## License

© 2026 Aldiyar Temirbek. All rights reserved — see [LICENSE](LICENSE).

Kettik does not include or distribute Wine, DXVK or D3DMetal: it uses copies already installed on the user's machine. Apple's Game Porting Toolkit has its own license. Visual C++ installers are downloaded directly from Microsoft.
