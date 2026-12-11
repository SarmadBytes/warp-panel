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
    $hang = Join-Path $PSScriptRoot 'fixtures\warp-cli-hang.cmd'
    if (-not (Test-Path $hang)) { throw 'Timeout fixture missing.' }
    & $module { param($stub) $script:CliPath = $stub } $hang
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $timeout = Invoke-WarpCli -Arguments status -TimeoutSec 2
    Assert-Core ($timeout.ExitCode -eq 124 -and $timer.Elapsed.TotalSeconds -lt 6 -and $timeout.Output -eq 'warp-cli did not answer within 2 s.') 'Hung CLI returns 124 within six seconds'
    & $module { param($stub) $script:CliPath = $stub } $cli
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
    $routes = @('wg:192.0.2.1:500','wg:192.0.2.1:443','wg:192.0.2.2:500')
    Assert-Core (((Get-WarpFailoverOrder $routes) -join ',') -eq ($routes[0,2,1] -join ',')) 'Distinct IPs lead the round'
    Assert-Core (((1..6 | ForEach-Object { Get-WarpBackoffMinutes $_ }) -join ',') -eq '1,2,5,10,10,10') 'Round delays cap at ten minutes'
    $nic = [pscustomobject]@{ Id='wifi'; OperationalStatus='Up'; NetworkInterfaceType='Wireless80211'; Description='Wireless'; Gateways=@('192.0.2.1') }
    $sig = Get-WarpNetworkSignature @($nic)
    $nic.Gateways = @('192.0.2.2')
    Assert-Core ($sig -and $sig -ne (Get-WarpNetworkSignature @($nic))) 'Gateway changes reset the network signature'
    $nic.Description = 'Cloudflare WARP'
    Assert-Core (-not (Get-WarpNetworkSignature @($nic))) 'Tunnel adapters do not count'
    $nic.Description = 'Ethernet'
    $nic.Gateways = @('::1')
    Assert-Core (-not (Get-WarpNetworkSignature @($nic))) 'IPv4 gateway required'
    & $module {
        param($routes)
        $calls = [Collections.Generic.List[string]]::new()
        function Connect-WarpFailover { param($Endpoints,[switch]$Watchdog,[switch]$NoRetry,$TimeoutSec,$LogFile)
            if (-not $NoRetry -or $TimeoutSec -ne 20) { throw 'Wrong route timeout' }
            $calls.Add($Endpoints[0])
        }
        $state = Get-WarpWatchdogState
        $result = Invoke-WarpRound $state $routes -Remaining { if ($calls.Count) { 10 } else { 30 } }
        if ($result -ne 'partial' -or $state.nextAfter -ne $routes[0] -or $state.round) { throw 'Wrong checkpoint' }
        Write-WarpJson (Join-Path (Get-WarpPanelDataDir) 'watchdog.json') $state
        $state = Get-WarpWatchdogState
        $result = Invoke-WarpRound $state $routes[1,2,0]
        if ($result -ne 'fail' -or $state.round -ne 1 -or -not $state.nextTry -or ($calls -join ',') -ne ($routes[0,2,1] -join ',')) { throw 'Wrong continuation' }
        Write-Host 'PASS Budget saves progress and resumes once per route before back-off'
    } $routes
    & $module {
        param($cfg)
        $calls = [Collections.Generic.List[string]]::new()
        function Invoke-WarpCliChecked { param($Arguments,$Queue)
            $calls.Add($Arguments[0])
            if ($Arguments[1] -eq 'protocol') { throw 'Protocol rejected' }
        }
        function Wait-WarpConnected { param($TimeoutSec) @{ Ok=$false; Reason='No traffic' } }
        function Connect-WarpFailover { param($Endpoints,$TimeoutSec,[switch]$NoRetry,$Queue)
            if ($Endpoints.Count -eq 3 -and $NoRetry -and $TimeoutSec -eq 20) { 'backup' }
        }
        $result = Restore-WarpConfig $cfg -Reconnect
        if ($calls[-1] -ne 'connect' -or $result.Endpoint -ne 'backup' -or $result.Reason -notmatch 'Protocol rejected') { throw 'Restore did not recover' }
        Write-Host 'PASS Restore reconnects after an error and falls back on missing traffic'
    } $cfg
    $override = Join-Path (Get-WarpPanelDataDir) 'endpoints.json'
    Write-WarpJson -Path $override -Value @{endpoints=@('invalid','wg:192.0.2.1:2408','wg:192.0.2.1:2408','[2001:db8::1]:443')}
    $valid = @(Get-WarpEndpointList -RepoRoot $root -WarningAction SilentlyContinue)
    Assert-Core (($valid -join ',') -eq 'wg:192.0.2.1:2408,[2001:db8::1]:443') 'Custom catalog keeps valid unique rows despite an invalid row'
    Write-WarpJson -Path $override -Value @{endpoints=@('invalid')}
    Assert-Core (@(Get-WarpEndpointList -RepoRoot $root -WarningAction SilentlyContinue).Count -eq 13) 'An all-invalid override falls back to the shipped catalog'
    $now = Get-Date
    Update-WarpRouteHealth $list[2] $true 4 $now.AddMinutes(-8)
    Update-WarpRouteHealth $list[3] $true 2 $now.AddMinutes(-2)
    Update-WarpRouteHealth $list[3] $true -HealthyCheck
    Update-WarpRouteHealth $list[0] $false 20 $now.AddMinutes(-15)
    Update-WarpRouteHealth $list[1] $false 20 $now.AddMinutes(-65)
    $ranked = @(Get-WarpSortedEndpoints $root -WarningAction SilentlyContinue)
    Assert-Core ($ranked[0].Endpoint -eq $list[3] -and $ranked[1].Endpoint -eq $list[2]) 'Newest working routes come first'
    Assert-Core ($ranked[-1].Endpoint -eq $list[0] -and $ranked[-1].Rank -eq 2) 'Recent failures cool down last'
    Assert-Core ($ranked[2].Endpoint -eq $list[1] -and $ranked[2].Rank -eq 1) 'Old failures return with untested routes'
    Assert-Core ((Get-WarpRouteHealth $list[3]).okCount -eq 1) 'Healthy checks are throttled'
    Write-WarpJson -Path (Get-WarpResultsFile) -Value @{ tested=$now.ToString('o'); results=@(
        @{ Endpoint=$list[2]; Ok=$true; Mbps=40; Tested=$now.AddMinutes(-8).ToString('o') },
        @{ Endpoint=$list[3]; Ok=$true; Mbps=20; Tested=$now.AddMinutes(-2).ToString('o') }) }
    $ranked = @(Get-WarpSortedEndpoints $root -WarningAction SilentlyContinue)
    Assert-Core ($ranked[0].Endpoint -eq $list[2] -and $ranked[1].Endpoint -eq $list[3]) 'Among recent routes the faster one leads, not the last tested'
    $writers = foreach ($i in 1..3) {
        $ps = [powershell]::Create()
        [void]$ps.AddScript({
            param($modulePath,$endpoint)
            $ErrorActionPreference = 'Stop'
            Import-Module $modulePath -DisableNameChecking
            1..6 | ForEach-Object { Update-WarpRouteHealth $endpoint $true 3 }
        }).AddArgument($module.Path).AddArgument($list[4])
        @{ Ps=$ps; Handle=$ps.BeginInvoke() }
    }
    foreach ($writer in $writers) {
        try { [void]$writer.Ps.EndInvoke($writer.Handle) } finally { $writer.Ps.Dispose() }
    }
    Assert-Core ((Get-WarpRouteHealth $list[4]).okCount -eq 18) 'Concurrent health writes preserve JSON and all increments'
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
    Add-WarpHistory offline
    Assert-Core ((Get-WarpHistorySlots).Slots -contains 'off') 'Offline history uses the grey off slot'
    Set-WarpPause
    Assert-Core (-not (Test-WarpDailyDue -Enabled $true -Now $now.AddDays(2))) 'A manual pause blocks the daily test'
    foreach ($culture in 'ar-SA','th-TH') {
        [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::new($culture)
        Add-WarpHistory ok
        Assert-Core ((Get-WarpHistorySlots).Slots -contains 'ok') "History round-trips under $culture"
    }
    1..22 | ForEach-Object {
        $file = Join-Path $scratch ('endpoint_test_{0:D2}.csv' -f $_)
        [IO.File]::WriteAllText($file,'fixture')
        [IO.File]::SetLastWriteTimeUtc($file,[datetime]::UtcNow.AddMinutes($_))
    }
    Limit-WarpTestReports
    $reports = @(Get-ChildItem -LiteralPath $scratch -Filter 'endpoint_test_*.csv')
    Assert-Core ($reports.Count -eq 20 -and $reports.Name -contains 'endpoint_test_22.csv' -and $reports.Name -notcontains 'endpoint_test_02.csv') 'Only newest twenty test reports remain'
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
