# Getting Started — SixTen DSP Control

A step-by-step guide to installing and using **SixTen DSP Control** on **Windows**, **macOS**, and **Android** with your **B2 Audio SixTen** (10-channel) or **Six Twelve** (12-channel) car audio DSP.

> **Safety first:** Wrong DSP settings (excessive gain, removing a tweeter high-pass filter, or removing a subsonic filter) can damage speakers, amplifiers, or your hearing. Always start at low volume, keep your automatic backups, and check changes carefully before turning up the volume.

---

## Before You Connect (All Platforms)

1. Turn your vehicle ignition ON and wait **~10 seconds** for the DSP to boot.
2. **Close / disconnect any other DSP app** (the official B2 app, another phone, or an M5Dial controller). The DSP only accepts **one Bluetooth LE connection at a time** — while anything else is connected, the DSP stops advertising and cannot be found.
3. Make sure **Bluetooth is enabled** on your laptop or phone.

---

## 1. Windows Setup (Windows 10 / 11)

### Install
1. Download **`SixTen-DSP-Control-*-setup.exe`** (or the portable **`win64.zip`**) from the GitHub **[Releases](../../releases)** page.
2. Run the installer (installs per-user without admin rights) and launch **SixTen DSP** from the Start menu or Desktop icon.
   - *Windows SmartScreen note:* Because this is an independent open-source app without a paid code-signing certificate, Windows may show *"Windows protected your PC"*. Click **More info → Run anyway**.

### First Connection
1. The app opens in its own window. Click **Scan for DSP** and select **`Car Music(BLE)`**. Its address is saved automatically for future connections.
2. Once connected, the status dot turns green, all DSP settings are read, and an automatic backup is saved to:
   `Documents\SixTen\backups\`

### Optional: Command-Line Tool (`sixten`)
The `sixten` CLI is installed alongside the GUI (great for scripting and quick checks):
```powershell
sixten --help
sixten scan
sixten backup my-backup.json
sixten shell
```

---

## 2. macOS Setup (macOS 11 Big Sur or Later)

### Install
1. Download **`SixTen-DSP-Control-*-macos-arm64.dmg`** from the GitHub **[Releases](../../releases)** page.
2. Open the `.dmg` and drag **SixTen DSP** into your **Applications** folder.
   - *Recommended:* Having **Google Chrome** or **Microsoft Edge** installed allows the app to open in a clean standalone window (otherwise it opens in a Safari tab, which works identically).
3. **First launch (unsigned app):** macOS may say it *"cannot verify the developer"*. Go to **System Settings → Privacy & Security**, scroll down, and click **Open Anyway** next to **SixTen DSP**. You only need to do this once.

### First Connection
1. Launch **SixTen DSP** from Applications or Launchpad.
2. Click **Allow** when macOS asks for Bluetooth permission. *(If you accidentally clicked Don't Allow, enable it under **System Settings → Privacy & Security → Bluetooth**.)*
3. Click **Scan for DSP** and pick **`Car Music(BLE)`**. *(Note: macOS assigns a Mac-specific Bluetooth UUID rather than showing the raw MAC address — that's normal.)*
4. Automatic backups and saved tunes are stored in `Documents/SixTen/`.

### Optional: Command-Line Tool on macOS
```bash
ln -s "/Applications/SixTen DSP.app/Contents/MacOS/sixten" /usr/local/bin/sixten
sixten --help
```

---

## 3. Android Setup (Android 5.0+)

### Install (Sideload APK)
1. Download **`SixTen-*.apk`** from the GitHub **[Releases](../../releases)** page onto your Android phone or tablet.
2. Tap the downloaded `.apk` file to install it. If prompted, allow **Install unknown apps** for your browser or file manager.

### First Connection
1. Open **SixTen** and grant the **Bluetooth** permission when asked *(on Android 11 and older, Android also requires Location permission/service enabled for BLE scanning)*.
2. Tap **Scan** / **Connect** and select **`Car Music(BLE)`**.
3. Rotate your phone to **landscape** for side-by-side L/R channel cards and larger EQ / crossover graphs!

---

## 4. How the Tuning Workflow Works

Both the Desktop and Android apps share the same safe, reliable workflow:

- **Drafts first:** Any change you make is highlighted in yellow and stays local until you press **Apply (N)**. Tap/hover **Apply** to review the exact change list before writing, or press **Discard / Undo all** to revert.
- **Read-back verification:** Every change sent to the DSP is acknowledged and read back to confirm it actually took effect.
- **Auto-apply (optional):** Toggle **Auto-apply** to send edits automatically after a short pause. As a safety guard, **gain increases over +6 dB** and **unmuting a channel** never auto-apply — they always wait for explicit confirmation.
- **MUTE ALL:** Always pinned in the top bar for instant emergency muting.
- **Link L/R Pairs:** Mirrors gain, mute, crossover, EQ, and limiter edits between L/R pairs (CH1+2, CH3+4, etc.) while keeping time-alignment delays and mixer routing independent.
- **Channel & Input Names:** Click/tap channel names to label your speakers (e.g., *Tweeter L*, *Midbass R*, *Sub*). Names are saved inside your tune files and travel with them between Windows, macOS, and Android.

---

## 5. Key Features Walkthrough

### Working Offline (Tune at Your Desk)
1. Open the app anywhere (no car or Bluetooth needed).
2. Open one of your automatic backups or saved tunes (or start from **New from factory defaults**).
3. Adjust crossovers, time alignment, EQ, gains, or mixer, then **Save** the tune file.
4. Next time you're in the car, connect to the DSP, open your saved tune, review the highlighted differences, and press **Apply**.

### DSP Memories & Genre Presets
- **Save / Load:** Use the **Memory** tab (or *Presets & more* on desktop) to switch between Memories 1–6 or save your live tune into a memory slot (up to 20-character name). The previous memory contents are backed up automatically before overwriting.
- **Genre Presets:** Generate **Rock**, **Rap**, **Pop**, and **Acoustic** presets in Memories 2–5 based on your Memory 1 reference tune. The app automatically calculates and applies the required headroom trim so boost curves never clip.

### REW Import & Auto-EQ
- **Desktop & Android (Filter Import):** Export peaking filters from REW (*Generic* equalizer → *Export filter settings as text*, or Equalizer APO format) and import them on the **EQ** tab with a live curve preview before applying.
- **Desktop Only (Auto-EQ from Measurement):** Measure a single speaker channel at the driver's seat in REW (*Export measurement as text*), load it under **EQ → Auto-EQ from REW**, choose a target curve (house curve, flat, or custom REW target), preview the predicted response, and apply the fitted peaking filters into your draft.

### DSP Password
The SixTen / Six Twelve hardware does not enforce its password over BLE (only the vendor phone app prompts for it). If you ever need to view, change, or reset it to `000000` for the vendor app, use **Presets & more → DSP password** (Desktop) or **Settings → DSP password** (Android).

---

## Troubleshooting

- **"DSP not found" / won't connect:**
  Make sure the ignition is on and **all other BLE devices/apps are disconnected** (close the vendor B2 app completely, and unplug or idle-disconnect any M5Dial controller).
- **Try without a car (Simulator Mode):**
  On Desktop, run `sixten-gui --sim` (or `SixTen.bat --sim` from source) to explore the full UI against a built-in simulated DSP.
- **"Output count differs (12 vs 10)":**
  The app detected that the tune file you opened was created for the other DSP model (SixTen vs. Six Twelve) and safely refused to apply it.
- **Logs for debugging:**
  - **Windows / macOS:** `Documents/SixTen/logs/`
  - **Android:** **More** tab → view or share the in-app session log.
