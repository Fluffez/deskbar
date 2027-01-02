@echo off
title Deskbar - Setup
set "SELF_DIR=%~dp0"

REM Block running directly from inside WinRAR / 7-Zip / Windows ZIP Explorer temp folder
echo %SELF_DIR% | findstr /I /C:"\Rar$" /C:"\7zO" /C:"\7zE" /C:"\Temp1_" /C:".zip\" /C:".rar\" >nul
if %errorlevel% equ 0 (
    echo.
    echo ==============================================================
    echo  ERROR: You opened SETUP.cmd from inside a ZIP / RAR archive!
    echo.
    echo  Please EXTRACT all files to a normal folder first
    echo  ^(for example: Desktop\Deskbar^), then run SETUP.cmd there.
    echo ==============================================================
    echo.
    pause
    exit /b 1
)

if not exist "%SELF_DIR%SETUP.ps1" (
    echo.
    echo ==============================================================
    echo  ERROR: SETUP.ps1 was not found next to SETUP.cmd!
    echo.
    echo  Make sure you EXTRACTED the entire Deskbar.zip archive to a
    echo  normal folder ^(do not run SETUP.cmd inside WinRAR / 7-Zip^).
    echo ==============================================================
    echo.
    pause
    exit /b 1
)

net session >nul 2>&1
if not errorlevel 1 goto :run
echo Requesting Administrator privileges...
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "try { Start-Process -FilePath '%~f0' -Verb RunAs -ErrorAction Stop; exit 0 } catch { exit 1 }"
if not errorlevel 1 exit /b 0
echo Continuing without Administrator privileges...

:run
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0SETUP.ps1"
echo.
pause