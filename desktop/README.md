# SixTen DSP Control — Desktop (Windows & macOS)

Python GUI + CLI for the **B2 Audio SixTen** (10 outputs, `0xF135`) and **Six Twelve** (12 outputs, `0xF137`) car audio DSPs over Bluetooth LE.

> Looking to just install and run the app? See **[GETTING_STARTED.md](../GETTING_STARTED.md)** and grab the Windows `.exe` or macOS `.dmg` from GitHub **Releases**.

## Running from Source

Requires **Python 3.11+** and [uv](https://docs.astral.sh/uv/) (plus Bluetooth LE on Windows 10/11 or macOS 11+).

```bash
cd desktop
uv venv
uv pip install -e .
```

- **Launch GUI (Windows):** `.venv\Scripts\sixten-gui` (or double-click `SixTen.bat`)
- **Launch GUI (macOS):** `.venv/bin/sixten-gui`
- **Simulator mode (no DSP needed):** `sixten-gui --sim` (or `--sim-awful` for fault injection)

## CLI Quick Reference

```bash
sixten scan                                    # find nearby SixTen / Six Twelve DSPs
sixten info                                    # connect & show firmware / model / voltage
sixten backup my-tune.json                     # read & save full DSP backup
sixten show                                    # summary of all settings
sixten show eq 3                               # 31-band EQ of CH3 (`eq in` for input EQ)
sixten diff my-tune.json                       # preview differences against live DSP
sixten apply my-tune.json                      # apply file with read-back verification
sixten shell                                   # interactive live tuning session
sixten preset list | load 2 | save 2 "Daily" | backup
sixten password show | set 1234 | reset
```

Shell / `set` commands (channels `1..10` on SixTen, `1..12` on Six Twelve; `1,2` edits pairs):

```text
gain <ch> <dB>           mute <ch|master> on|off     phase <ch> 0|180
delay <ch> <ms>          hpf/lpf <ch> <Hz> [LR24..] | off | on
eq <ch|in> <band> [f=Hz] [g=dB] [q=Q] [off|on]       eqflat <ch|in>
limit <ch> <dB> [atk rel]   mix <ch> <IN1..IN6|BT_L|BT_R> <0-100>
master <dB>              gate off | <dB>             srcatten <0-100>
```

## Building Installers

### Windows
Run `build.bat` (uses a clean `build\venv` and PyInstaller; optional Inno Setup 6 for the `.exe` installer):
- `dist\SixTen\` — standalone app folder (`SixTen DSP.exe` GUI + `sixten.exe` CLI)
- `dist\SixTen-DSP-Control-<version>-win64.zip` — portable build
- `dist\SixTen-DSP-Control-<version>-setup.exe` — per-user Windows installer

### macOS
Install `uv`, then run `bash build-mac.sh`:
- `dist/SixTen DSP.app` — macOS app bundle (with `sixten` CLI inside `Contents/MacOS`)
- `dist/SixTen-DSP-Control-<version>-macos-<arch>.dmg` — drag-to-Applications disk image

## Running Tests

```bash
uv pip install pytest pytest-asyncio
.venv\Scripts\python -m pytest -q     # Windows
.venv/bin/python -m pytest -q         # macOS / Linux
```
