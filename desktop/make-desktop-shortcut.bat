@echo off
rem Creates a "SixTen DSP" shortcut on your desktop that opens the GUI.
powershell -NoProfile -Command "$s=(New-Object -ComObject WScript.Shell).CreateShortcut([Environment]::GetFolderPath('Desktop')+'\SixTen DSP.lnk'); $s.TargetPath='%~dp0.venv\Scripts\sixten-gui.exe'; $s.WorkingDirectory='%~dp0'; $s.Description='SixTen DSP control'; $s.Save()"
echo Shortcut "SixTen DSP" created on your desktop.
pause
