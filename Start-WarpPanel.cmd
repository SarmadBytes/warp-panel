@echo off
rem Opens WARP Panel without a console window.
start "" powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0WarpPanel.ps1"
