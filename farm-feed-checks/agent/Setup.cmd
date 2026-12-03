@echo off
rem Double-click to install the Farm Feed Check on this PC (no admin rights needed).
setlocal
title Farm Feed Check setup
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install-FarmAgent.ps1"
if errorlevel 1 (
  echo Setup failed. Take a screenshot of this window and send it to support.
  pause
)
