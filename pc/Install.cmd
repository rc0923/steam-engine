@echo off
rem Sets up the PC side of Steam Engine, or updates it with the scripts of this folder.
rem Double-click it. Options of Install-SteamEngine.ps1 can be added on the command line,
rem e.g. Install.cmd -Update -MqttLogin (without -Update it runs the whole setup again)
title Steam Engine setup
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup\Install-SteamEngine.ps1" %*
if errorlevel 1 (
    echo.
    echo The setup stopped with an error, see the red text above. Fix the cause and run it again.
)
echo.
pause
