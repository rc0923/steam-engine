@echo off
rem Removes the PC side of Steam Engine: first shows what would happen, then asks.
rem Games, the Steam client and this folder stay. It takes no options.
title Steam Engine uninstall
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup\Uninstall-SteamEngine.ps1"
if errorlevel 1 goto end
echo.
set answer=
set /p answer=Really remove Steam Engine from this PC? Type yes to confirm:
if /i not "%answer%"=="yes" (
    echo Nothing was removed.
    goto end
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup\Uninstall-SteamEngine.ps1" -Yes
:end
echo.
pause
