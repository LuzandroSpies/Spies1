@echo off
rem One-time READ-ONLY scan: finds where AfiControl / DelPro keep their import results and sends it to the website.
title Farm Feed Check - find import data
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Find-ImportData.ps1"
pause
