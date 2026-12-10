# First-start smoke. Default uses the offline UI fixture. -Live uses the installed client.
# Run: powershell -STA -File tests\Test-FirstStart.ps1
param([switch]$Live)
if ($Live) {
    & powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Test-WarpPanelGui.ps1') -Suite Startup -Live
} else {
    & powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Test-V2Interface.ps1') -StartupOnly
}
exit $LASTEXITCODE
