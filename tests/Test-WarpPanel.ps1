# Local regression entry point. Pass -Live to include the installed WARP client.
# Run: powershell -NoProfile -ExecutionPolicy Bypass -File tests\Test-WarpPanel.ps1
param([switch]$Live)
$ErrorActionPreference = 'Stop'
foreach ($file in 'Test-V2Core.ps1','Test-HistoryConcurrency.ps1','Test-V2Interface.ps1') {
    & powershell.exe -STA -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot $file)
    if ($LASTEXITCODE) { exit $LASTEXITCODE }
}
if ($Live) {
    & powershell.exe -STA -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Test-WarpPanelGui.ps1') -Live
    exit $LASTEXITCODE
}
