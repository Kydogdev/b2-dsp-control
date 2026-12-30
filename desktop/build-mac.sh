#!/bin/bash
# ============================================================================
#  Builds SixTen DSP Control for macOS (run this on a Mac):
#    dist/SixTen DSP.app                                  the app
#    dist/SixTen-DSP-Control-<version>-macos-<arch>.dmg   disk image to hand out
#  Uses its own clean build environment (build/venv-mac); your dev .venv is untouched.
#  Personal files (tunes/, *.bat test scripts, RUNBOOK.md) are NOT included.
#  The version comes from sixten/__init__.py. The app is built for this Mac's chip
#  (arm64 = Apple Silicon, x86_64 = Intel).
# ============================================================================
set -euo pipefail
cd "$(dirname "$0")"

command -v uv >/dev/null || { echo "uv is required: curl -LsSf https://astral.sh/uv/install.sh | sh"; exit 1; }

PY=build/venv-mac/bin/python
if [ ! -x "$PY" ]; then
    echo "== creating the build environment"
    uv venv build/venv-mac --python 3.13
fi
echo "== installing the app and PyInstaller into the build environment"
uv pip install --quiet --python "$PY" --reinstall-package sixten . pyinstaller

VER=$("$PY" -c "import sixten; print(sixten.__version__)")
ARCH=$(uname -m)
APP="dist/SixTen DSP.app"
echo "== building SixTen DSP Control $VER for $ARCH"

"$PY" packaging/make_assets.py
rm -rf dist/SixTen "$APP"
"$PY" -m PyInstaller --noconfirm --clean --log-level WARN --distpath dist --workpath build/pyinstaller-mac \
    packaging/sixten-mac.spec
rm -rf dist/SixTen  # the plain folder; everything is inside the .app

"$PY" packaging/collect_licenses.py "$APP/Contents/Resources"

echo "== smoke test of the built program"
CLI="$APP/Contents/MacOS/sixten"
"$CLI" --version || { echo "SMOKE TEST FAILED: --version"; exit 1; }
SIXTEN_HOME="$PWD/build/smoke-home" "$CLI" --sim info || { echo "SMOKE TEST FAILED: simulated DSP"; exit 1; }

echo "== signing (ad hoc: fine on this Mac; other Macs will warn, see QUICKSTART-mac.txt)"
codesign --force --deep --sign - "$APP"
codesign --verify --deep "$APP"

echo "== disk image"
DMG="dist/SixTen-DSP-Control-$VER-macos-$ARCH.dmg"
STAGE=build/dmg
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cp LICENSE.txt "$STAGE/"
cp QUICKSTART-mac.txt "$STAGE/QUICKSTART.txt"
hdiutil create -quiet -volname "SixTen DSP Control $VER" -srcfolder "$STAGE" -ov -format UDZO "$DMG"

echo
echo "== done: SixTen DSP Control $VER"
ls -1 dist
