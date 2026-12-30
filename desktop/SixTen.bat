@echo off
rem Starts the SixTen GUI (opens its own window; close the window to quit).
start "" "%~dp0.venv\Scripts\sixten-gui.exe" %*
