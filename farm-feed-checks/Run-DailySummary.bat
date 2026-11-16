@echo off
rem Office: double-click to check every farm and open the summary in your browser.
rem Add "nopause" when running from a scheduled task.
setlocal
title Farm feed checks - daily summary
if /I "%~1"=="nopause" (
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Build-DailySummary.ps1"
) else (
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Build-DailySummary.ps1" -Open
  pause
)
