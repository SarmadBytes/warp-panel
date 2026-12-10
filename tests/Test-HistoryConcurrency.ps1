# Exercises append, retention and reads from independent Windows PowerShell processes.
# Run with powershell -NoProfile -File tests/Test-HistoryConcurrency.ps1. No WARP needed.
param([ValidateSet('main','ok','fix','fail','off')][string]$Role = 'main')
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
if ($Role -ne 'main') {
    Import-Module (Join-Path $root 'lib/WarpPanel.psm1') -DisableNameChecking -Force
    for ($i = 0; $i -lt 80; $i++) {
        Add-WarpHistory $Role
        if (($i % 20) -eq 0) { [void](Get-WarpHistorySlots) }
    }
    exit 0
}
$scratch = Join-Path $root ('.history-test-' + [guid]::NewGuid().ToString('N'))
$previous = $env:WARP_PANEL_DATA_DIR
$children = @()
try {
    [void][IO.Directory]::CreateDirectory($scratch)
    $env:WARP_PANEL_DATA_DIR = $scratch
    $csv = Join-Path $scratch 'history.csv'
    [IO.File]::WriteAllLines($csv, [string[]](@('2000-01-01T00:00,test') * 8000))
    foreach ($kind in 'ok','fix','fail','off') {
        $start = @{ FilePath='powershell.exe'; ArgumentList=('-NoProfile -ExecutionPolicy Bypass -File "{0}" -Role {1}' -f $PSCommandPath,$kind)
            WindowStyle='Hidden'; PassThru=$true; RedirectStandardError=(Join-Path $scratch "$kind.err") }
        $process = Start-Process @start
        [void]$process.Handle
        $children += $process
    }
    foreach ($child in $children) { $child.WaitForExit() }
    foreach ($child in $children) {
        if ($child.ExitCode -ne 0) { throw ('Concurrent writer error: ' + ((Get-Content "$scratch/*.err") -join ' ')) }
    }
    $lines = [IO.File]::ReadAllLines($csv)
    foreach ($kind in 'ok','fix','fail','off') {
        $count = @($lines -match (',' + $kind + '$')).Count
        if ($count -ne 80) { throw "Lost $kind events: found $count of 80." }
    }
    if ($lines.Count -gt 4720 -or $lines.Count -lt 4400) { throw "Unexpected retained length: $($lines.Count)." }
    'PASS 4 concurrent writers, 320 appended events, concurrent readers and retention.'
} finally {
    foreach ($child in $children) { $child.WaitForExit(); $child.Dispose() }
    $env:WARP_PANEL_DATA_DIR = $previous
    if ((Split-Path $scratch) -eq $root -and (Split-Path $scratch -Leaf) -match '^\.history-test-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $scratch -Recurse -Force
    }
}
