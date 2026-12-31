@echo off
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0Preview-Imports.ps1"
if errorlevel 1 pause
