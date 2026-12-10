# Live integration test for the Windows WPF panel. Run from an interactive Windows desktop:
# powershell -NoProfile -STA -ExecutionPolicy Bypass -File tests\Test-WarpPanelGui.ps1 -Live
# Requires a registered client in a stable state. The full run switches the real tunnel
# and restores the configuration and connection state it found.
[CmdletBinding()]
param([switch]$Live, [ValidateSet('Full','Startup','Controls','Sweep')][string]$Suite = 'Full')

$ErrorActionPreference = 'Stop'
if (-not $Live) { throw 'Pass -Live to allow this test to change the WARP connection.' }
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
$root = Split-Path $PSScriptRoot -Parent
$runName = 'live-ui-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0,8)
$working = Join-Path $root ('.test-runs\' + $runName)
$reportDir = Join-Path $root 'validation'
$report = Join-Path $reportDir ($runName + '.json')
[void][IO.Directory]::CreateDirectory($working)
[void][IO.Directory]::CreateDirectory($reportDir)
$oldData = $env:WARP_PANEL_DATA_DIR
$oldAuto = $env:WARPPANEL_AUTOYES
$env:WARP_PANEL_DATA_DIR = $working
$env:WARPPANEL_AUTOYES = '1'
Import-Module (Join-Path $root 'lib\WarpPanel.psm1') -Force -DisableNameChecking
$checks = [Collections.Generic.List[object]]::new()
$ae = [System.Windows.Automation.AutomationElement]
$tree = [System.Windows.Automation.TreeScope]
$window = $null
$panel = $null
$original = $null
$touched = $false
$script:phase = 'Preflight'

function Record([string]$name,[bool]$ok,[string]$detail = '') {
    $checks.Add([pscustomobject]@{name=$name; pass=$ok; detail=$detail; time=(Get-Date -Format o)})
    [IO.File]::WriteAllText($report, (ConvertTo-Json -InputObject $checks.ToArray() -Depth 4))
    Write-Host ('{0}  {1}  {2}' -f $(if ($ok) {'PASS'} else {'FAIL'}), $name, $detail)
}
function Require([bool]$ok,[string]$detail) {
    if (-not $ok) { throw $detail }
}
function Wait-For([scriptblock]$condition,[int]$seconds,[string]$message) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        if ($panel -and $panel.HasExited) { throw "Panel exited unexpectedly, code $($panel.ExitCode)." }
        if (& $condition) { return }
        Start-Sleep -Milliseconds 300
    } while ($clock.Elapsed.TotalSeconds -lt $seconds)
    throw $message
}
function Control([string]$id) {
    $window.FindFirst($tree::Descendants,[System.Windows.Automation.PropertyCondition]::new($ae::AutomationIdProperty,$id))
}
function Label([string]$id) {
    $element = Control $id
    if ($element) { return $element.Current.Name }
    return ''
}
function Click([string]$id) {
    $element = Control $id
    Require ([bool]$element -and $element.Current.IsEnabled) "Control $id unavailable."
    $element.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
}
function Wait-State([string]$state,[int]$seconds=80) {
    Wait-For { (Label 'HomeState') -eq $state -and -not (Test-WarpTestLock) } $seconds "Home never reached $state."
}
function Do-Check([string]$name,[scriptblock]$action) {
    $script:phase = $name
    $detail = & $action
    Record $name $true ($detail -join ' ')
}
function Same-Config($a,$b) {
    foreach ($key in 'Mode','Protocol','MasqueHttp','Endpoint','ProtocolDefault','HttpDefault') {
        if ($a.$key -ne $b.$key) { return $false }
    }
    return $true
}
function Run-Watchdog {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'watchdog.ps1')
    if ($LASTEXITCODE -ne 0) { throw "Watchdog exited $LASTEXITCODE." }
}
function Pick-Server([string]$address) {
    $grid = Control 'ServerGrid'
    $itemCond = [System.Windows.Automation.PropertyCondition]::new($ae::ControlTypeProperty,[System.Windows.Automation.ControlType]::DataItem)
    $item = $grid.FindAll($tree::Descendants,$itemCond) | Where-Object {
        $_.Current.Name.Contains($address) -or
        @($_.FindAll($tree::Descendants,[System.Windows.Automation.Condition]::TrueCondition) |
            Where-Object { $_.Current.Name.Contains($address) }).Count -gt 0
    } | Select-Object -First 1
    Require ([bool]$item) 'Requested catalog row missing from server table.'
    $item.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
    Click 'BtnUseServer'
}
try {
    $guard = [Threading.Mutex]::new($false,'Local\WarpPanelSingleInstance')
    try {
        try { $free = $guard.WaitOne(0) } catch [Threading.AbandonedMutexException] { $free = $true }
        Require $free 'Another WARP Panel is running. Close it manually before starting live validation.'
    } finally { if ($free) { $guard.ReleaseMutex() }; $guard.Dispose() }
    $originalState = (Get-WarpStatus).State
    Require ($originalState -in 'Connected','Disconnected') 'WARP must be in a stable state for a reversible test.'
    Require (Test-WarpRegistered) 'WARP must already be registered for this live test.'
    $original = Get-WarpConfig
    Require ([bool](Get-WarpHttpOption $original.MasqueHttp) -or $original.HttpDefault) 'Unrecognized starting MASQUE settings.'
    [void](Get-WarpModeOption $original.Mode)
    $catalog = @(Get-WarpEndpointList -RepoRoot $root)
    $panelFile = Join-Path $root 'WarpPanel.ps1'
    $touched = $true
    if ($originalState -eq 'Connected') {
        Invoke-WarpCliChecked -Arguments @('disconnect') | Out-Null
        Wait-For { (Get-WarpStatus).State -eq 'Disconnected' } 20 'Could not prepare a disconnected test session.'
    }
    $panel = Start-Process powershell.exe -WindowStyle Hidden -PassThru -ArgumentList ('-NoProfile -STA -ExecutionPolicy Bypass -File "{0}"' -f $panelFile)
    $pidCond = [System.Windows.Automation.PropertyCondition]::new($ae::ProcessIdProperty,$panel.Id)
    $nameCond = [System.Windows.Automation.PropertyCondition]::new($ae::NameProperty,'WARP Panel')
    $windowCond = [System.Windows.Automation.AndCondition]::new($pidCond,$nameCond)
    Do-Check 'Fresh start stays disconnected' {
        Wait-For { $script:window = $ae::RootElement.FindFirst($tree::Children,$windowCond); [bool]$script:window } 40 'Could not locate the test process window.'
        Wait-State 'Disconnected' 40
        Require ([bool](Control 'BtnDismissWelcome')) 'First-start guidance is missing.'
        Click 'BtnDismissWelcome'
        $settingsPath = Join-Path $working 'settings.json'
        Wait-For { (Test-Path -LiteralPath $settingsPath) -and (Get-Content -Raw -LiteralPath $settingsPath | ConvertFrom-Json).firstRunDone } 20 'First start never completed.'
        Require ((Get-WarpStatus).State -eq 'Disconnected' -and -not (Test-WarpTestLock)) 'Unexpected startup tunnel activity.'
    }
    Do-Check 'Settings navigation and catalog' {
        Click 'BtnSettings'
        Wait-For { [bool](Control 'WatchdogBox') } 12 'Settings did not open.'
        Click 'BtnServers'
        Wait-For { [bool](Control 'ServerGrid') } 12 'Server table did not open.'
        Require ([bool](Control 'StartupBox') -and [bool](Control 'WatchdogBox')) 'Startup controls missing.'
        Click 'BtnBack'
        Wait-For { (Label 'BtnMain') -eq 'Connect' } 12 'Home did not reopen.'
        "$($catalog.Count) configured rows."
    }
    if ($Suite -ne 'Startup') {
        Do-Check 'Stop an in-flight connect' {
            Click 'BtnMain'
            Wait-For { (Label 'BtnMain') -eq 'Stop' } 8 'Main button did not offer Stop.'
            Click 'BtnMain'
            Wait-State 'Disconnected' 40
            Require ((Get-WarpStatus).State -eq 'Disconnected' -and (Same-Config (Get-WarpConfig) $original) -and (Test-WarpPause)) 'Stop did not restore starting settings and pause.'
        }
        Do-Check 'Stop a running server test' {
            Click 'LinkFix'
            Wait-For { (Test-WarpTestLock) -and [bool](Control 'BtnStopTest') } 15 'Full test did not start.'
            Wait-For { @((Get-WarpEndpointResults).results | Where-Object Endpoint).Count -ge 1 } 110 'First server result never appeared.'
            Click 'BtnStopTest'
            Wait-State 'Disconnected' 50
            Require ((Get-WarpStatus).State -eq 'Disconnected' -and (Same-Config (Get-WarpConfig) $original)) 'Stopped sweep left a different route.'
            $partial = Get-WarpEndpointResults
            Require ($partial.results.Count -gt 0 -and -not $partial.fullTested) 'Stopping the sweep discarded results or marked it complete.'
        }
    }
    if ($Suite -in 'Full','Sweep') {
        Do-Check 'Full sweep covers shipped catalog and connects a verified winner' {
            Click 'LinkFix'
            Wait-For { Test-WarpTestLock } 15 'Full test did not start.'
            Wait-For { -not (Test-WarpTestLock) -and (Label 'HomeState') -eq 'Connected' } (120 + 95*$catalog.Count) 'Full sweep did not finish connected.'
            $cache = Get-WarpEndpointResults
            Require ([bool]$cache.fullTested) 'Completed sweep lacks a completion timestamp.'
            $results = @($cache.results)
            $publishedRows = @($results | Select-Object Endpoint,Ok,Colo,PingMs,LossPct,Mbps,UpMbps,Tested)
            [IO.File]::WriteAllText((Join-Path $reportDir ($runName + '-servers.json')), (ConvertTo-Json -InputObject $publishedRows))
            $missing = @($catalog | Where-Object { $_ -notin $results.Endpoint })
            Require ($missing.Count -eq 0 -and $results.Count -eq $catalog.Count) 'Missing or duplicate catalog results.'
            $ranked = @(Get-WarpSortedEndpoints -RepoRoot $root)
            $winner = Get-WarpCurrentServer
            Require ($winner -eq $ranked[0].Endpoint -and $ranked[0].Ok -and (Get-WarpTrace).Ok) 'Connection differs from the first verified result.'
            Require (@($results | Where-Object { $_.Ok -and $_.Mbps -gt 0 -and $_.UpMbps -gt 0 -and $null -ne $_.PingMs -and $null -ne $_.LossPct }).Count -gt 0) 'No complete live measurement.'
            "$($results.Count) measured, $(@($results | Where-Object Ok).Count) verified; winner $winner."
        }
    }
    if ($Suite -in 'Full','Controls') {
        if ((Get-WarpStatus).State -ne 'Connected') { Click 'BtnMain'; Wait-State 'Connected' }
        Do-Check 'Connection details and live speed' {
            Wait-For { (Label 'DetIp') -match 'WARP' -and (Label 'DetPing') -match 'ms' -and (Label 'DetLive') -match 'Mbps' -and (Label 'DetSession') -match 'B' } 35 'Route details or counters missing.'
        }
        Do-Check 'Download speed test' {
            Click 'LinkSpeed'
            Wait-For { (Label 'DetSpeed') -match 'Mbps' -and -not (Test-WarpTestLock) } 50 'Speed test did not record a measurement.'
            Wait-State 'Connected'
        }
        Do-Check 'Next server' {
            $prior = Get-WarpCurrentServer
            Click 'LinkNext'
            Wait-For { (Get-WarpCurrentServer) -ne $prior -and (Label 'HomeState') -eq 'Connected' -and -not (Test-WarpTestLock) } 110 'Next server did not change the verified connection.'
            Require (Get-WarpTrace).Ok 'New server has no WARP trace.'
        }
        Do-Check 'Server picker switches to selected route' {
            $prior = Get-WarpCurrentServer
            $rows = @(Get-WarpSortedEndpoints -RepoRoot $root)
            $selection = $rows | Where-Object { $_.Endpoint -ne $prior -and ($_.Ok -or -not $_.Tested) } | Select-Object -First 1
            Click 'BtnServers'
            Wait-For { [bool](Control 'ServerGrid') } 10 'Server table unavailable.'
            Pick-Server (Split-WarpServer $selection.Endpoint).Endpoint
            Wait-For { (Get-WarpCurrentServer) -eq $selection.Endpoint -and -not (Test-WarpTestLock) } 110 'Selected route was not applied.'
            Click 'BtnBack'
            Wait-State 'Connected'
            Require (Get-WarpTrace).Ok 'Selected server has no WARP trace.'
        }
        Do-Check 'Gaming pause survives watchdog check' {
            Click 'LinkGame'
            Wait-State 'Paused for gaming'
            Run-Watchdog
            Require ((Test-WarpPause) -and (Get-WarpStatus).State -eq 'Disconnected') 'Watchdog reconnected during pause.'
        }
        Do-Check 'Resume reconnects through WARP' {
            Click 'LinkGame'
            Wait-State 'Connected'
            Require ((Get-WarpTrace).Ok -and -not (Test-WarpPause)) 'Resume failed.'
        }
        Do-Check 'Watchdog reconnects after unexpected drop' {
            Invoke-WarpCliChecked -Arguments @('disconnect') | Out-Null
            Wait-For { (Get-WarpStatus).State -eq 'Disconnected' } 10 'Unexpected drop could not be induced.'
            Run-Watchdog
            Wait-State 'Connected'
            Require (Get-WarpTrace).Ok 'Watchdog did not restore traffic.'
        }
        Do-Check 'Main Disconnect persists' {
            Click 'BtnMain'
            Wait-State 'Disconnected'
            Require ((Test-WarpPause) -and (Get-WarpStatus).State -eq 'Disconnected') 'Disconnect did not persist.'
        }
    }
} catch {
    Record $script:phase $false $_.Exception.Message
} finally {
    if ($panel -and -not $panel.HasExited) { $panel.Kill(); [void]$panel.WaitForExit(10000) }
    if ($touched -and $original) {
        try {
            if ((Get-WarpStatus).State -ne 'Disconnected' -or -not (Same-Config (Get-WarpConfig) $original)) {
                Restore-WarpConfig -Config $original -RestoreMode
            }
            if ($originalState -eq 'Connected') {
                Invoke-WarpCliChecked -Arguments @('connect') | Out-Null
                $confirmed = Wait-WarpConnected -TimeoutSec 60
                Require $confirmed.Ok 'Starting tunnel did not resume carrying traffic.'
            }
            $ok = ((Get-WarpStatus).State -eq $originalState -and (Same-Config (Get-WarpConfig) $original))
            Record 'Starting configuration and connection state restored' $ok $originalState
        } catch { Record 'Starting configuration and connection state restored' $false $_.Exception.Message }
    }
    $env:WARP_PANEL_DATA_DIR = $oldData
    $env:WARPPANEL_AUTOYES = $oldAuto
}
Write-Host "Report: $report"
if (@($checks | Where-Object { -not $_.pass }).Count) { exit 1 }
