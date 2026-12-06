# Test-WarpPanelGui.ps1 - opens the real panel and clicks its buttons through Windows UI Automation.
# Usage   : powershell -STA -ExecutionPolicy Bypass -File tests\Test-WarpPanelGui.ps1
# Prereq  : WARP installed, WARP Panel closed. Internet drops on and off for about 8-10 minutes. Leaves WARP disconnected.
# Checks  : no auto-connect on open, Stop while connecting, details card, Test speed, Next server,
#           Stop test (puts back the previous server), full server test (every server: down, up, ping, loss).

param([int]$From = 1)   # -From 5 runs only the server-test checks (5-7)

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$Root = Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $Root 'lib\WarpPanel.psm1') -Force
$env:WARPPANEL_AUTOYES = '1'   # the panel answers its own Yes/No boxes, so no clicks on dialogs are needed
$p = Start-Process powershell.exe -ArgumentList @('-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', (Join-Path $Root 'WarpPanel.ps1')) -PassThru
$A = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]
$win = $null
$byPid = New-Object System.Windows.Automation.AndCondition(
    (New-Object System.Windows.Automation.PropertyCondition($A::ProcessIdProperty, $p.Id)),
    (New-Object System.Windows.Automation.PropertyCondition($A::NameProperty, 'WARP Panel')))
foreach ($i in 1..60) { Start-Sleep -Milliseconds 500; $win = $A::RootElement.FindFirst($TS::Children, $byPid); if ($win) { break } }
if (-not $win) { 'FAIL window did not open'; Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue; return }

function El([string]$Id) { $win.FindFirst($TS::Descendants, (New-Object System.Windows.Automation.PropertyCondition($A::AutomationIdProperty, $Id))) }
function Click([string]$Id) { (El $Id).GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke() }
function Text([string]$Id) {
    $e = El $Id
    if (-not $e) { return '' }
    $vp = $null
    if ($e.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vp)) { return $vp.Current.Value }
    return $e.Current.Name
}
function WaitText([string]$Id, [scriptblock]$Ok, [int]$Sec) {
    $t0 = Get-Date
    while (((Get-Date) - $t0).TotalSeconds -lt $Sec) { $v = Text $Id; if (& $Ok $v) { return $v }; Start-Sleep -Milliseconds 400 }
    return (Text $Id)
}
$res = @()
function Check($n, $ok, $d) { $script:res += [bool]$ok; '{0}  {1,-36} {2}' -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $n, $d }

try {
    [void](WaitText 'HomeState' { param($v) $v -and $v -ne 'Reading...' } 20)
    Start-Sleep 4
    if ($From -le 1) {
    # 1. Opens without connecting by itself
    $s = Text 'HomeState'
    Check 'Opens, no auto-connect' ($s -in @('Disconnected', 'Paused for gaming')) "state=$s"
    Check 'Details card filled' ((Text 'DetServer') -ne '-') ('server=' + (Text 'DetServer'))

    # 2. Connect, then Stop while it is still connecting
    Click 'BtnMain'
    $b = WaitText 'BtnMain' { param($v) $v -eq 'Stop' } 6
    Check 'Main button becomes Stop' ($b -eq 'Stop') "button=$b"
    Click 'BtnMain'
    $s = WaitText 'HomeState' { param($v) $v -eq 'Disconnected' } 40
    Check 'Stop ends connect, WARP off' ($s -eq 'Disconnected' -and (Get-WarpStatus).State -eq 'Disconnected') "panel=$s warp=$((Get-WarpStatus).State)"

    # 3. Connect fully: details, live speed, Test speed
    Start-Sleep 2
    Click 'BtnMain'
    $s = WaitText 'HomeState' { param($v) $v -eq 'Connected' } 70
    Check 'Connect' ($s -eq 'Connected') "state=$s"
    $ip = WaitText 'DetIp' { param($v) $v -match '\(WARP\)' } 25
    Check 'Sites see = WARP IP' ($ip -match '\(WARP\)') $ip
    $ping = WaitText 'DetPing' { param($v) $v -match 'ms' } 15
    Check 'Ping / loss shown' ($ping -match 'ms') $ping
    Click 'LinkSpeed'
    $sp = WaitText 'DetSpeed' { param($v) $v -match 'via WARP' } 45
    Check 'Test speed' ($sp -match 'Mbps') $sp
    Start-Sleep 6
    $live = Text 'DetLive'; $sess = Text 'DetSession'
    Check 'Live speed + session data' (($live -match 'Mbps') -and ($sess -match 'B')) "live=$live | session=$sess"

    # 4. Next server
    $srv1 = Text 'DetServer'
    Click 'LinkNext'
    Start-Sleep 2
    $s = WaitText 'HomeState' { param($v) $v -in @('Connected', 'Not working') } 70
    $srv2 = WaitText 'DetServer' { param($v) $v -ne $srv1 } 15
    Check 'Next server' ($s -eq 'Connected' -and $srv2 -ne $srv1) "state=$s now=$srv2"
    }

    # 5. Fix my connection -> Stop test after a few seconds: WARP off + previous server back
    Start-Sleep 3
    $before = Get-WarpCurrentServer
    Click 'LinkFix'
    $b = WaitText 'BtnMain' { param($v) $v -eq 'Stop' } 10
    Check 'Server test starts' ($b -eq 'Stop') "button=$b"
    Start-Sleep 12
    Click 'BtnStopTest'
    $s = WaitText 'HomeState' { param($v) $v -eq 'Disconnected' } 60
    Start-Sleep 6
    $after = Get-WarpCurrentServer
    Check 'Stop test: WARP off' ($s -eq 'Disconnected' -and (Get-WarpStatus).State -eq 'Disconnected') "panel=$s warp=$((Get-WarpStatus).State)"
    Check 'Stop test: previous server back' ($after -eq $before) "before=$before after=$after"

    # 6. Full server test (every server: download, upload, ping, loss), then the fastest is applied
    Click 'LinkFix'
    Start-Sleep 5
    $s = WaitText 'HomeState' { param($v) $v -in @('Connected', 'Disconnected', 'Not working') -and (Text 'BtnMain') -ne 'Stop' } 600
    $srv = Text 'DetServer'
    $r = Get-WarpEndpointResults
    $wg = @($r.results | Where-Object { $_.Endpoint -like 'wg:*' -and $_.Mbps -and $null -ne $_.UpMbps -and $null -ne $_.LossPct })
    $list = @(Get-WarpEndpointList -RepoRoot $Root)
    $fresh = @($r.results | Where-Object { $list -contains $_.Endpoint -and $_.Tested -and ((Get-Date) - [datetime]$_.Tested).TotalMinutes -lt 15 })
    Check 'Full test connects to the fastest' ($s -eq 'Connected') "state=$s server=$srv"
    Check 'Results have down/up/ping/loss' ($wg.Count -ge 1) (($wg | Select-Object -First 3 | ForEach-Object { '{0}={1}/{2} Mbps {3} ms {4}%' -f $_.Endpoint, $_.Mbps, $_.UpMbps, $_.PingMs, $_.LossPct }) -join ', ')
    Check 'Every server tested' ($fresh.Count -eq $list.Count) ('{0} of {1} servers tested in this run' -f $fresh.Count, $list.Count)

    # 7. Disconnect
    Click 'BtnMain'
    $s = WaitText 'HomeState' { param($v) $v -eq 'Disconnected' } 30
    Check 'Disconnect' ($s -eq 'Disconnected') "state=$s"
}
finally {
    Set-Content (Join-Path $env:TEMP 'warppanel_gui_log.txt') (Text 'LogBox')
    Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
    if ((Get-WarpStatus).State -ne 'Disconnected') { Invoke-WarpCli -Arguments @('disconnect') | Out-Null }
}
''
'{0} of {1} passed. Panel log: {2}' -f @($res | Where-Object { $_ }).Count, $res.Count, (Join-Path $env:TEMP 'warppanel_gui_log.txt')
