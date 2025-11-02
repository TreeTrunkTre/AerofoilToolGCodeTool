@echo off
setlocal
set PS="%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
%PS% -NoProfile -ExecutionPolicy Bypass -File "%~dp0gcode-tools-gui.ps1"
exit /b
