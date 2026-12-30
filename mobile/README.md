# SixTen DSP Control — Mobile (Android B4A & iOS B4i)

Phone/tablet remote for the **B2 Audio SixTen** (ProId `0xF135`, 10 outputs) and **Six Twelve** (ProId `0xF137`, 12 outputs) car audio DSPs over Bluetooth LE, built with **B4X** (B4A for Android, B4i for iOS, plus B4J desktop test & UI screenshot harnesses).

> Looking to install the Android app? Download the APK from GitHub **Releases** and see **[GETTING_STARTED.md](../GETTING_STARTED.md)**.

## Project Layout

```text
mobile/SixTen/
  B4A/SixTen.b4a             Android project (package: com.kydogdev.sixten; Main + Starter)
  B4i/SixTen.b4i             iOS project (package: com.kydogdev.sixten; Main only)
  B4J-Tests/SixTenTests.b4j  PC console test runner (135 pure-logic + 73 link/device tests)
    BleTransport.bas         Simulated BLE transport (used by both B4J projects)
    SimDsp.bas, SimTests.bas Simulated DSP & fault-injection test suite
  B4J-UI/SixTenUI.b4j        Desktop UI harness (renders real shared UI against SimDsp)
    run-shots.sh             Captures portrait, landscape & small-screen verification PNGs
  Shared Files/              Copied into B4A/Files and B4i/Files at build time
    sample-fixture.json      Sample DSP settings fixture for self-tests & UI harness
    capture-readall.txt      Real read-all BLE chunk capture for parser/decoder tests
    capture-expected.json    Expected decoded JSON for capture-readall.txt
  Proto.bas                  Wire framing, checksum, byte helpers
  FrameParser.bas            Stream reassembly with resync & zero-padding skip
  Model.bas                  State types, decoders/encoders, diff, validation, JSON sixten-settings/1
  DspLink.bas                Reliable BLE session: single in-flight, strict matching, retries, reconnect
  DspDevice.bas              Read all, coalesced pending queue, apply + read-back verify, memories, password
  Edits.bas                  Draft paths, L/R linking, clamping, change list & safety guards
  Genres.bas                 Genre presets (Rock, Rap, Pop, Acoustic) with automatic boost-trim
  EqMath.bas                 Biquad/crossover response curves & REW filter-file parser
  GraphView.bas              B4XCanvas log-frequency graph with draggable EQ dots
  BleTransport.bas           Real GATT layer: BLE2 (#If B4A) / iBLE (#If B4i), AE30/AE01/AE02 only
  AppFiles.bas               Settings, backups, exports, channel & input names
  AppLog.bas                 In-app session log (shareable from the More tab)
  SelfTest.bas               Pure-logic self-test suite (runnable on phone via More > Run self tests)
  B4XMainPage.bas            Full responsive UI built in code (portrait + landscape)
```

## Building

### Android (B4A 13.1+)
Open `SixTen/B4A/SixTen.b4a` in B4A, or build via CLI:

```powershell
"C:\Program Files\Anywhere Software\B4A\B4ABuilder.exe" -Task=Build
```

- Output: `SixTen/B4A/Objects/SixTen.apk`
- Libraries: `B4XPages`, `BLE2`, `Core`, `JavaObject`, `JSON`, `Phone`, `RuntimePermissions`, `XUI`, `XUI Views` (`+ androidx.core:core`)
- Min SDK 21, Target SDK 33, Package: `com.kydogdev.sixten`

### iOS (B4i)
Open `SixTen/B4i/SixTen.b4i` with a Mac builder. Note: the B4i target has not been compiled/tested on a real iOS device yet — see the checklist below before publishing an iOS build:
1. Libraries: `B4XPages`, `iBLE`, `iCore`, `iJSON` (omit if bundled in `iCore`), `iPhone`, `iXUI`, `XUI Views`.
2. Verify `#If B4i` BLE event/method signatures in `BleTransport.bas` (`iBLE` `BleManager` scan/connect/notify/write).
3. Verify `#If B4i` file picker / share sheet code in `B4XMainPage.bas` (`DocumentPickerViewController` & `ActivityViewController`).
4. Verify `GraphView.bas` drag gestures inside `ScrollView` (toggle `ScrollEnabled` during drag if needed).
5. Run **More → Run self tests** (should pass all 135 pure-logic checks).

## Running PC Tests (B4J)

In `SixTen/B4J-Tests`:

```powershell
"C:\Program Files\Anywhere Software\B4J\B4JBuilder.exe" -Task=Build
java -jar Objects\SixTenTests.jar
```

In `SixTen/B4J-UI`: build with `B4JBuilder.exe`, then run `sh run-shots.sh` (and `sh run-shots.sh s12` for Six Twelve) to render UI verification screenshots into `B4J-UI/shots/`.
