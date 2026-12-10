# Render README screenshots using the real WPF controls and the privacy-safe test fixture.
# Run: powershell -NoProfile -STA -ExecutionPolicy Bypass -File tests\Save-Screenshots.ps1
# Requires a Windows desktop with WPF. Output: docs/screenshot-*.png.
$ErrorActionPreference = 'Stop'
& powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Test-V2Interface.ps1') -SaveScreenshots
exit $LASTEXITCODE
