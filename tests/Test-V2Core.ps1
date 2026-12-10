# Offline V2 regression checks for the module, approved catalog and data migration.
# Run: powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Test-V2Core.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$scratch = Join-Path $root ('.test-runs\core-' + [guid]::NewGuid().ToString('N'))
$priorData = $env:WARP_PANEL_DATA_DIR
$priorCulture = [Threading.Thread]::CurrentThread.CurrentCulture

function Assert-Core([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
    Write-Host "PASS $Message"
}

try {
    $env:WARP_PANEL_DATA_DIR = $scratch
    $module = Import-Module (Join-Path $root 'lib\WarpPanel.psm1') -DisableNameChecking -Force -PassThru
    $cli = Join-Path $PSScriptRoot 'fixtures\warp-cli.cmd'
    if (-not (Test-Path -LiteralPath $cli)) { throw 'Offline CLI double is missing.' }
    & $module { param($stub) $script:CliPath = $stub } $cli
    Assert-Core ((Get-WarpStatus).State -eq 'Connected') 'Status comes from the fake CLI'
    $cfg = Get-WarpConfig
    Assert-Core ($cfg.Mode -eq 'WarpWithDnsOverHttps' -and $cfg.Endpoint -eq '188.114.96.228:500') 'Configuration parses long mode and endpoint'
    $message = try { Invoke-WarpCliChecked -Arguments @('fixture-reject') | Out-Null; '' } catch { $_.Exception.Message }
    Assert-Core ($message -match '\(13\).*Fixture rejected command') 'Nonzero CLI exit becomes an error with the original text'
    $modes = [ordered]@{ Warp='warp'; WarpWithDnsOverHttps='warp+doh'; WarpWithDnsOverTls='warp+dot'; DnsOverHttps='doh'; DnsOverTls='dot'; WarpProxy='proxy'; TunnelOnly='tunnel_only' }
    foreach ($key in $modes.Keys) { Assert-Core ((Get-WarpModeOption $key) -eq $modes[$key]) "Mode alias $key resolves" }
    Assert-Core ((Test-WarpTunnelMode 'WarpWithDnsOverHttps') -and -not (Test-WarpTunnelMode 'DnsOverTls') -and -not (Test-WarpTunnelMode 'WarpProxy')) 'DNS and proxy modes are excluded from tunnel failover'
    $briefPath = Join-Path $root 'V2_SERVER_LIST_FROM_CLAUDE.md'
    if (Test-Path -LiteralPath $briefPath) {
        $source = [IO.File]::ReadAllText($briefPath)
        $block = [regex]::Match($source, '(?ms)^\x60{3}json\r?\n(.*?)^\x60{3}')
        $catalogText = [IO.File]::ReadAllText((Join-Path $root 'endpoints.json'))
        Assert-Core ($block.Success -and (($catalogText -replace "\r","") -ceq ($block.Groups[1].Value -replace "\r",""))) 'Approved catalog note and server order match exactly'
    }
    $list = @(Get-WarpEndpointList -RepoRoot $root)
    Assert-Core ($list.Count -eq 13 -and @($list -like 'wg:*').Count -eq 13) 'Catalog loads the 13 WireGuard Karachi routes tested on 10 Dec 2026'
    $override = Join-Path (Get-WarpPanelDataDir) 'endpoints.json'
    Write-WarpJson -Path $override -Value @{endpoints=@('invalid','wg:192.0.2.1:2408','wg:192.0.2.1:2408','[2001:db8::1]:443')}
    $valid = @(Get-WarpEndpointList -RepoRoot $root -WarningAction SilentlyContinue)
    Assert-Core (($valid -join ',') -eq 'wg:192.0.2.1:2408,[2001:db8::1]:443') 'Custom catalog keeps valid unique rows despite an invalid row'
    Write-WarpJson -Path $override -Value @{endpoints=@('invalid')}
    Assert-Core (@(Get-WarpEndpointList -RepoRoot $root -WarningAction SilentlyContinue).Count -eq 13) 'An all-invalid override falls back to the shipped catalog'
    $now = Get-Date
    $legacy = @{tested=$now.AddDays(-5).ToString('o'); results=@()}
    Write-WarpJson -Path (Get-WarpResultsFile) -Value $legacy
    Assert-Core (-not (Test-WarpDailyDue -Enabled $true -Now $now)) 'Missing full-sweep timestamp cannot trigger an immediate sweep'
    Assert-Core (-not (Test-WarpDailyDue -Enabled $true -LegacyBaseline $now.AddHours(-23).ToString('o') -Now $now)) 'Migrated baseline enforces 24 hours'
    Assert-Core (Test-WarpDailyDue -Enabled $true -LegacyBaseline $now.AddHours(-25).ToString('o') -Now $now) 'Legacy schedule becomes eligible after 24 hours'
    Save-WarpEndpointResults -Results @([pscustomobject]@{Endpoint=$list[0]; Ok=$true})
    Assert-Core (-not (Get-WarpEndpointResults).fullTested) 'Partial measurements do not advance a sweep timestamp'
    Save-WarpEndpointResults -Results @([pscustomobject]@{Endpoint=$list[1]; Ok=$true}) -Complete
    Assert-Core ([bool](Get-WarpEndpointResults).fullTested -and @(Get-WarpEndpointResults | ForEach-Object results).Count -eq 2) 'Completed sweep preserves checkpoint rows and stores a timestamp'
    # v3: direct-line result, night window and multi-stream speed math
    Save-WarpEndpointResults -Results @() -Direct ([pscustomobject]@{ Mbps = 34.2; UpMbps = 25.4; PingMs = 12; LossPct = 0 })
    Save-WarpEndpointResults -Results @([pscustomobject]@{Endpoint=$list[2]; Ok=$true})
    Assert-Core ((Get-WarpDirectResult).Mbps -eq 34.2) 'A later save keeps the stored without-WARP result'
    $night = Get-Date -Year 2026 -Month 12 -Day 20 -Hour 3 -Minute 0 -Second 0
    $day = $night.AddHours(9)
    Assert-Core (Test-WarpDailyDue -Enabled $true -Now $night.AddDays(3) -MinHours 18 -NightOnly) 'Nightly test runs at 3 AM when due'
    Assert-Core (-not (Test-WarpDailyDue -Enabled $true -Now $day.AddDays(3) -MinHours 18 -NightOnly)) 'Nightly test never runs at noon'
    $rows = @([pscustomobject]@{Down=5e6;Up=0;Pre=0.1;First=0.3;Total=6.0;Code=200}, [pscustomobject]@{Down=5e6;Up=0;Pre=0.1;First=0.4;Total=6.0;Code=200}, [pscustomobject]@{Down=0;Up=0;Pre=0;First=0;Total=6.0;Code=0})
    Assert-Core ((Get-WarpTransferMbps -Rows $rows -Direction Down) -eq 14.0) 'Download Mbps = bytes of good streams / time from the first byte'
    $up = @([pscustomobject]@{Down=0;Up=4.5e6;Pre=0.5;First=0;Total=6.5;Code=100})
    Assert-Core ((Get-WarpTransferMbps -Rows $up -Direction Up) -eq 6.0) 'A time-capped upload still counts'
    Assert-Core ($null -eq (Get-WarpTransferMbps -Rows @() -Direction Down)) 'No transfer gives no speed'
    Set-WarpPause
    Assert-Core (-not (Test-WarpDailyDue -Enabled $true -Now $now.AddDays(2))) 'A manual pause blocks the daily test'
    foreach ($culture in 'ar-SA','th-TH') {
        [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::new($culture)
        Add-WarpHistory ok
        Assert-Core ((Get-WarpHistorySlots).Slots -contains 'ok') "History round-trips under $culture"
    }
    $historyPath = Join-Path $scratch 'history.csv'
    $restrictiveReader = [IO.File]::Open($historyPath,'Open','Read','Read')
    $writer = [powershell]::Create()
    try {
        [void]$writer.AddScript({
            param($path)
            $ErrorActionPreference = 'Stop'
            Import-Module $path -DisableNameChecking
            Add-WarpHistory fix
        }).AddArgument($module.Path)
        $handle = $writer.BeginInvoke()
        Start-Sleep -Milliseconds 350
        $restrictiveReader.Dispose()
        [void]$writer.EndInvoke($handle)
        Assert-Core ((Get-WarpHistorySlots).Fixes -eq 1) 'History writer waits for an old reader without duplicating its event'
    } finally { $restrictiveReader.Dispose(); $writer.Dispose() }
} finally {
    [Threading.Thread]::CurrentThread.CurrentCulture = $priorCulture
    $env:WARP_PANEL_DATA_DIR = $priorData
}
