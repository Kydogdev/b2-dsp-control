# PyInstaller spec: one folder "SixTen" holding two programs that share their libraries:
#   "SixTen DSP.exe"  the GUI (no console window)
#   "sixten.exe"      the command-line tool
# Build with build.bat; don't run this directly unless you know the build venv is ready.
import os

from PyInstaller.utils.hooks import collect_submodules

ROOT = os.path.abspath(os.path.join(SPECPATH, ".."))
BUILD = os.path.join(SPECPATH, "build")

NOT_WINDOWS = ("corebluetooth", "bluezdbus", "p4android")  # bleak's macOS/Linux/Android backends
hidden = (collect_submodules("bleak", filter=lambda n: not any(x in n for x in NOT_WINDOWS))
          + collect_submodules("winrt")
          + collect_submodules("sixten") + ["aiohttp", "scipy.optimize"])
datas = [(os.path.join(ROOT, "sixten", "web"), os.path.join("sixten", "web"))]
excludes = ["tkinter", "matplotlib", "pytest", "IPython", "PIL", "pandas"]


def analysis(script):
    return Analysis([os.path.join(SPECPATH, script)], pathex=[ROOT], hiddenimports=hidden,
                    datas=datas, excludes=excludes, noarchive=False)


a_gui = analysis("gui_main.py")
a_cli = analysis("cli_main.py")

exe_gui = EXE(PYZ(a_gui.pure), a_gui.scripts, [], exclude_binaries=True, name="SixTen DSP",
              console=False, icon=os.path.join(BUILD, "sixten.ico"),
              version=os.path.join(BUILD, "version_info.txt"))
exe_cli = EXE(PYZ(a_cli.pure), a_cli.scripts, [], exclude_binaries=True, name="sixten",
              console=True, icon=os.path.join(BUILD, "sixten.ico"),
              version=os.path.join(BUILD, "version_info.txt"))

coll = COLLECT(exe_gui, a_gui.binaries, a_gui.datas, exe_cli, a_cli.binaries, a_cli.datas,
               name="SixTen")
