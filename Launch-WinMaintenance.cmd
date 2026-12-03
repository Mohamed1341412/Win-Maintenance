@echo off
start "" pwsh.exe -STA -NoProfile -ExecutionPolicy Bypass -Command "Import-Module '%~dp0WinMaintenance.psd1' -Force; Start-WinMaintenance"