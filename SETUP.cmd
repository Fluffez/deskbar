@echo off
title Deskbar - Setup
net session >nul 2>&1
if %errorlevel% neq 0 (
    echo Requesting Administrator privileges...
    powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "try { Start-Process -FilePath '%~f0' -Verb RunAs -ErrorAction Stop; exit 0 } catch { exit 1 }"
    if %errorlevel% equ 0 exit /b
    echo Continuing without Administrator privileges...
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0SETUP.ps1"
echo.
pause