@echo off
rem Offline warp-cli double. Called only by Test-V2Core.ps1.
if "%*"=="status" (
    echo Status update: Connected
    exit /b 0
)
if "%*"=="settings" (
    echo (consumer overrides^) Mode: WarpWithDnsOverHttps
    echo (consumer overrides^) WARP tunnel protocol: WireGuard
    echo (user set^) MASQUE Protocol Settings:
    echo   HTTP Version: MASQUE (HTTP/2^)
    echo (user set^) Override WARP endpoint: 188.114.96.228:500
    exit /b 0
)
echo Fixture rejected command 1>&2
exit /b 13
