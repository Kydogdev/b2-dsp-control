@echo off
rem ============================================================================
rem  Builds SixTen DSP Control for distribution:
rem    dist\SixTen\                                     the program folder
rem    dist\SixTen-DSP-Control-<version>-win64.zip        portable zip
rem    dist\SixTen-DSP-Control-<version>-setup.exe        installer (needs Inno Setup 6)
rem  Uses its own clean build environment (build\venv); your dev .venv is untouched.
rem  Personal files (tunes\, *.bat test scripts, RUNBOOK.md) are NOT included.
rem  The version comes from sixten\__init__.py.
rem ============================================================================
setlocal EnableExtensions
cd /d "%~dp0"

where uv >nul 2>&1 || (echo uv is required: https://docs.astral.sh/uv/ & exit /b 1)

set PY=build\venv\Scripts\python.exe
if not exist "%PY%" (
    echo == creating the build environment
    uv venv build\venv --python 3.13 || exit /b 1
)
echo == installing the app and PyInstaller into the build environment
uv pip install --quiet --python "%PY%" --reinstall-package sixten . pyinstaller || exit /b 1

"%PY%" -c "import sixten; print(sixten.__version__)" > build\version.txt || exit /b 1
set /p VER=<build\version.txt
echo == building SixTen DSP Control %VER%

"%PY%" packaging\make_assets.py || exit /b 1
if exist dist\SixTen rmdir /s /q dist\SixTen
"%PY%" -m PyInstaller --noconfirm --clean --log-level WARN --distpath dist --workpath build\pyinstaller packaging\sixten.spec || exit /b 1

copy /y LICENSE.txt dist\SixTen\ >nul
copy /y QUICKSTART.txt dist\SixTen\ >nul
"%PY%" packaging\collect_licenses.py dist\SixTen || exit /b 1

echo == smoke test of the built program
dist\SixTen\sixten.exe --version || (echo SMOKE TEST FAILED: --version & exit /b 1)
set SIXTEN_HOME=%CD%\build\smoke-home
dist\SixTen\sixten.exe --sim info || (echo SMOKE TEST FAILED: simulated DSP & exit /b 1)
set SIXTEN_HOME=

echo == portable zip
set ZIP=dist\SixTen-DSP-Control-%VER%-win64.zip
if exist "%ZIP%" del "%ZIP%"
powershell -NoProfile -Command "Compress-Archive -Path 'dist\SixTen' -DestinationPath '%ZIP%'" || exit /b 1

echo == installer
set ISCC=
for %%p in ("%ProgramFiles(x86)%\Inno Setup 6\ISCC.exe" "%ProgramFiles%\Inno Setup 6\ISCC.exe" "%LOCALAPPDATA%\Programs\Inno Setup 6\ISCC.exe") do if exist %%p set ISCC=%%~p
if "%ISCC%"=="" (
    echo Inno Setup 6 not found, so no installer was made. Install it with:
    echo     winget install -e --id JRSoftware.InnoSetup
    echo then run build.bat again. The zip above works without it.
) else (
    "%ISCC%" /Q /DAppVersion=%VER% packaging\installer.iss || exit /b 1
    echo installer: dist\SixTen-DSP-Control-%VER%-setup.exe
)

echo.
echo == done: SixTen DSP Control %VER%
dir /b dist
endlocal
