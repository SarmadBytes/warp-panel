# Test-WarpPanelGui.ps1 - opens the real panel and clicks its buttons through Windows UI Automation.
# Usage   : powershell -STA -ExecutionPolicy Bypass -File tests\Test-WarpPanelGui.ps1
# Prereq  : WARP installed. Internet drops briefly (Disconnect / Connect). Leaves WARP connected.

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$Root = Split-Path $PSScriptRoot -Parent
$p = Start-Process powershell.exe -ArgumentList @('-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $Root 'WarpPanel.ps1')) -PassThru
$A = [System.Windows.Automation.AutomationElement]
$win = $null
foreach ($i in 1..40) { Start-Sleep -Milliseconds 500; $p.Refresh(); if ($p.MainWindowHandle -ne 0) { $win = $A::FromHandle($p.MainWindowHandle); break } }
if (-not $win) { 'FAIL window did not open'; return }

function El([string]$Id) { $win.FindFirst([System.Windows.Automation.TreeScope]::Descendants, (New-Object System.Windows.Automation.PropertyCondition($A::AutomationIdProperty, $Id))) }
function Click([string]$Id) { (El $Id).GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke() }
function Text([string]$Id) {
    $e = El $Id
    $vp = $null
    if ($e.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vp)) { return $vp.Current.Value }
    return $e.Current.Name
}
function WaitState([string[]]$Want, [int]$Sec) {
    $t0 = Get-Date
    while (((Get-Date) - $t0).TotalSeconds -lt $Sec) { $s = Text 'StateText'; if ($s -in $Want) { return $s }; Start-Sleep 1 }
    return (Text 'StateText')
}
$res = @()
function Check($n, $ok, $d) { $script:res += $ok; '{0}  {1,-28} {2}' -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $n, $d }

$s = WaitState @('Connected', 'Disconnected', 'Connecting', 'Unable') 15
Check 'Opens and reads status' ($s -ne 'Reading...') "state=$s endpoint=$(Text 'EpText')"

Click 'BtnDisconnect'; $s = WaitState @('Disconnected') 20
Check 'Disconnect button' ($s -eq 'Disconnected') $s

Click 'BtnConnect'; $s = WaitState @('Connected') 90
Check 'Connect button' ($s -eq 'Connected') $s

Start-Sleep 6; Click 'BtnRefresh'; Start-Sleep 12
$w = Text 'WarpText'; Check 'Traffic via WARP shown' ($w -like 'yes*') $w

Click 'BtnSpeed'; Start-Sleep 30
$log = Text 'LogBox'; $m = [regex]::Matches($log, 'Download [\d.]+ Mbps[^\r\n]*')
Check 'Speed test button' ($m.Count -gt 0) $(if ($m.Count) { $m[$m.Count - 1].Value } else { 'no result in log' })

(El 'CmdBox').GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue('tunnel stats')
Click 'BtnRun'; Start-Sleep 5
$log = Text 'LogBox'
Check 'Run warp-cli box' ($log -match 'Tunnel Protocol') 'tunnel stats output in log'

Click 'BtnGame'; $s = WaitState @('Disconnected') 20
Check 'Game mode on' ($s -eq 'Disconnected') $s
Start-Sleep 6
Click 'BtnGame'; $s = WaitState @('Connected') 90
Check 'Game mode off (reconnect)' ($s -eq 'Connected') $s

Set-Content (Join-Path $env:TEMP 'warppanel_gui_log.txt') (Text 'LogBox')
Stop-Process -Id $p.Id -Force
''
'{0} of {1} passed. Panel log: {2}' -f @($res | Where-Object { $_ }).Count, $res.Count, (Join-Path $env:TEMP 'warppanel_gui_log.txt')
