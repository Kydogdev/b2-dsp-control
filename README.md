# SixTen DSP Control (Windows, macOS, Android & iOS)

A reliable, open-source suite of tuning apps for the **B2 Audio SixTen** (10-channel, ProId `0xF135`) and **Six Twelve / Six12** (12-channel, ProId `0xF137`) car audio DSPs over Bluetooth LE.

Distributed with the permission of B2 Audio. *"B2 Audio"* and *"SixTen"* are names of their respective owner. This software is **not** an official B2 Audio product and is not supported by B2 Audio. **Use at your own risk** — see [LICENSE.txt](LICENSE.txt).

> **New here?** Read **[GETTING_STARTED.md](GETTING_STARTED.md)** for step-by-step installation, Bluetooth pairing, tuning workflow, Auto-EQ, and troubleshooting for Windows, macOS, and Android.
>
> **Looking for a physical rotary volume/sub/preset knob for your dash?** Check out the companion hardware project: **[m5stack-dsp-dial](https://github.com/Kydogdev/m5stack-dsp-dial)**.

---

## Why Use This Instead of the Vendor App?

| Vendor App | SixTen DSP Control |
|---|---|
| Frequently fails or hangs while connecting | Automatic bounded timeouts and retries |
| Sends commands before notifications are ready | Subscribes & verifies CCCD before transmitting |
| Treats any incoming frame as the current reply | Strict command/reply matching |
| Silently drops changes after a missed packet | Automatic whole-frame resends & BLE link rebuilds; lists anything unconfirmed |
| Assumes every write succeeded | **Read-back verification** confirms every change actually landed on the DSP |
| No offline editing | Full offline tune editing, JSON backups, and cross-platform tune sharing |

---

## Platforms & Downloads

Prebuilt installers and APKs are published on the **[Releases](../../releases)** page:

| Platform | Folder | Package | Highlights |
|---|---|---|---|
| **Windows 10/11** | [`desktop/`](desktop/) | `SixTen-DSP-Control-*-setup.exe` or portable `.zip` | Full GUI + CLI (`sixten`), REW Auto-EQ, crossover/EQ graphs, genre presets, auto-backups |
| **macOS 11+** | [`desktop/`](desktop/) | `SixTen-DSP-Control-*-macos-arm64.dmg` | Native macOS app bundle + CLI, shares exact same tune files with Windows & Android |
| **Android 5+** | [`mobile/`](mobile/) | `SixTen-*.apk` (sideload) | Full mobile tuning UI (portrait & landscape), draggable EQ/xover graphs, REW filter import, genre presets |
| **iOS 13+** | [`mobile/`](mobile/) | Build from source with B4i | Shared B4X codebase (`mobile/SixTen/B4i/SixTen.b4i`) |

---

## Shared Features Across Desktop & Mobile

- **Automatic Model Detection:** Reads the DSP's ProId on connect (`0xF135` → SixTen 10 ch, `0xF137` → Six Twelve 12 ch) and adapts all channel cards, mixer matrices, crossovers, limiters, and presets automatically. Refuses to write a tune meant for a different model.
- **Draft & Verify Workflow:** All edits stay as highlighted drafts until you press **Apply** (or enable **Auto-apply** with countdown). Every write is acknowledged and read back from the DSP.
- **Safety Guards:** Large volume jumps (> 6 dB) and unmutes always require explicit confirmation; **MUTE ALL** is always one tap away; automatic JSON backups are saved on every connection and before overwriting any DSP memory.
- **Full DSP Tuning:** Per-channel gain, mute, phase, time alignment (distance → delay calculator), HPF/LPF crossovers (Butterworth, Linkwitz-Riley, Bessel) with live response graphs, 31-band parametric output + input EQ with draggable points, 8×10 / 8×12 input mixer, noise gate, per-channel limiters, source attenuation, and DSP password viewer/editor.
- **Memories & Genre Presets:** Recall, name, back up, and save all 6 DSP memories — plus one-click **Genre Presets** (Rock, Rap, Pop, Acoustic) generated from Memory 1 with automatic boost-trim headroom protection.
- **REW Integration:** Import REW / Equalizer APO filter files on both Desktop and Android, plus full measurement-based **Auto-EQ** fitting with customizable house curves on Windows & macOS.
- **Portable Tune Files (`sixten-settings/1`):** Plain JSON tune and backup files (including your custom channel and input names) move seamlessly between Windows, macOS, and Android.

---

## Repository Layout

```text
sixten-dsp-control/
├── desktop/                # Windows & macOS GUI + CLI (Python, Bleak, aiohttp, PyInstaller)
│   ├── sixten/             # Core BLE protocol, link, device, model, Auto-EQ, GUI, CLI
│   ├── packaging/          # PyInstaller specs & Inno Setup installer script
│   ├── tests/              # pytest unit & simulated-DSP fault-injection tests
│   ├── build.bat           # Build Windows .exe installer & portable .zip
│   ├── build-mac.sh        # Build macOS .app & .dmg
│   └── README.md           # Desktop developer & CLI reference
├── mobile/                 # Android (B4A) & iOS (B4i) app (shared B4X modules)
│   ├── SixTen/             # Shared .bas modules, B4A/, B4i/, B4J-Tests/, B4J-UI/
│   └── README.md           # Mobile build, B4i checklist & test harness reference
├── GETTING_STARTED.md      # End-user installation & tuning guide (Windows, macOS, Android)
└── LICENSE.txt             # MIT License + B2 Audio permission & safety warning
```

---

## Building from Source

- **Desktop (Windows / macOS):** See [`desktop/README.md`](desktop/README.md) — uses Python 3.11+ and `uv`.
- **Mobile (Android / iOS):** See [`mobile/README.md`](mobile/README.md) — uses B4A (Android), B4i (iOS), and B4J (PC unit/UI test harnesses).

---

## License

MIT License — see [LICENSE.txt](LICENSE.txt) for full terms and safety notice.
