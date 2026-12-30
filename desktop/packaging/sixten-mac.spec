# PyInstaller spec for macOS: one app bundle "SixTen DSP.app" holding two programs that share
# their libraries, both in Contents/MacOS:
#   "SixTen DSP"  the GUI (the bundle's main program)
#   "sixten"      the command-line tool
# Build with build-mac.sh on a Mac; don't run this directly unless the build venv is ready.
import os

from PyInstaller.utils.hooks import collect_submodules

import sixten

ROOT = os.path.abspath(os.path.join(SPECPATH, ".."))
BUILD = os.path.join(SPECPATH, "build")

NOT_MAC = ("winrt", "bluezdbus", "p4android")  # bleak's Windows/Linux/Android backends
hidden = (collect_submodules("bleak", filter=lambda n: not any(x in n for x in NOT_MAC))
          + collect_submodules("sixten") + ["aiohttp", "scipy.optimize"])
datas = [(os.path.join(ROOT, "sixten", "web"), os.path.join("sixten", "web"))]
excludes = ["tkinter", "matplotlib", "pytest", "IPython", "PIL", "pandas"]


def analysis(script):
    return Analysis([os.path.join(SPECPATH, script)], pathex=[ROOT], hiddenimports=hidden,
                    datas=datas, excludes=excludes, noarchive=False)


a_gui = analysis("gui_main.py")
a_cli = analysis("cli_main.py")

exe_gui = EXE(PYZ(a_gui.pure), a_gui.scripts, [], exclude_binaries=True, name="SixTen DSP",
              console=False)
exe_cli = EXE(PYZ(a_cli.pure), a_cli.scripts, [], exclude_binaries=True, name="sixten",
              console=True)

# exe_gui comes first, so it becomes the bundle's main program.
coll = COLLECT(exe_gui, a_gui.binaries, a_gui.datas, exe_cli, a_cli.binaries, a_cli.datas,
               name="SixTen")

app = BUNDLE(
    coll,
    name="SixTen DSP.app",
    icon=os.path.join(BUILD, "sixten.icns"),
    bundle_identifier="io.github.sixten-dsp-control",
    version=sixten.__version__,
    info_plist={
        "CFBundleDisplayName": sixten.APP_NAME,
        "CFBundleShortVersionString": sixten.__version__,
        "NSHumanReadableCopyright": "MIT licence; use at your own risk. "
                                    "Distributed with the permission of B2 Audio.",
        # Without this text macOS kills the app the moment it touches Bluetooth.
        "NSBluetoothAlwaysUsageDescription": "SixTen DSP Control talks to your DSP over Bluetooth LE.",
        "NSDocumentsFolderUsageDescription": "Backups, tunes and logs are kept in Documents/SixTen.",
        # The app is a background server; its window is a Chrome/Edge app window or a browser
        # tab. No Dock icon, and it quits by itself 15 s after the window closes.
        "LSUIElement": True,
        "LSMinimumSystemVersion": "11.0",
    },
)
