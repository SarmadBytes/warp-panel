@echo off
rem Opens WARP Panel without a console window.
rem conhost --headless: no window even when Windows Terminal is the default terminal
rem (Windows Terminal ignores -WindowStyle Hidden and keeps an empty tab open).
start "" conhost.exe --headless powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0WarpPanel.ps1"
