@echo off
rem Removes the Farm Feed Check from this PC.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install-FarmAgent.ps1" -Uninstall
