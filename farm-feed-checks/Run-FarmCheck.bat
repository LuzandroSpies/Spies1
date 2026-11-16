@echo off
rem Double-click this on the farmer's PC (e.g. during the TeamViewer session).
rem Add "nopause" when running from a scheduled task so the window closes by itself.
setlocal
title Farm feed check
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0FarmCheck.ps1"
set RC=%ERRORLEVEL%
if /I not "%~1"=="nopause" pause
exit /b %RC%
