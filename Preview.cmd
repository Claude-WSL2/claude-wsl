@echo off
if /i "%~1"=="-Check" goto check
start "" /min "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -WindowStyle Hidden -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0outputs\Start-Preview.ps1" -Interactive %*
exit /b
:check
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0outputs\Start-Preview.ps1" %*
