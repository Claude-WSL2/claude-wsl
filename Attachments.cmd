@echo off
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0outputs\Preview-Imports.ps1"
if errorlevel 1 pause
