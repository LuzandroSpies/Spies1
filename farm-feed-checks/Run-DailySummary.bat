@echo off
rem Office: double-click to check every farm and open the summary in your browser.
rem Add "nopause" when running from a scheduled task.
setlocal
title Farm feed checks - daily summary
set OPEN=-Open
if /I "%~1"=="nopause" set OPEN=
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Build-DailySummary.ps1" %OPEN%
set RC=%ERRORLEVEL%
if /I not "%~1"=="nopause" pause
exit /b %RC%
