# Test-FirstStart.ps1 - live test of the window: start-up flow, Connect / Disconnect, Pause for gaming,
# Settings page (screenshot), and auto-reconnect by the watchdog after an unexpected drop.
# Usage   : powershell -STA -ExecutionPolicy Bypass -File tests\Test-FirstStart.ps1 [-Fresh] [-ShotDir <folder>]
#           -Fresh deletes %LOCALAPPDATA%\WarpPanel\endpoint_results.json + settings.json first (= first start on a new PC).
# Prereq  : WARP installed. Internet drops for several minutes. Leaves WARP Panel running and WARP connected.

param([switch]$Fresh, [string]$ShotDir)

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing
Add-Type @'
using System; using System.Runtime.InteropServices;
public class WinShot { [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr dc, uint f);
public struct RECT { public int L,T,R,B; } }
'@
[void][WinShot]::SetProcessDPIAware()
$Root = Split-Path $PSScriptRoot -Parent
$Data = Join-Path $env:LOCALAPPDATA 'WarpPanel'
if ($Fresh) { Remove-Item (Join-Path $Data 'endpoint_results.json'), (Join-Path $Data 'settings.json'), (Join-Path $Data 'paused.flag') -ErrorAction SilentlyContinue }
$Cli = Join-Path $env:ProgramFiles 'Cloudflare\Cloudflare WARP\warp-cli.exe'

Start-Process powershell.exe -ArgumentList @('-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', (Join-Path $Root 'WarpPanel.ps1')) | Out-Null
$A = [System.Windows.Automation.AutomationElement]
$Tree = [System.Windows.Automation.TreeScope]
function Win { $A::RootElement.FindFirst($Tree::Children, (New-Object System.Windows.Automation.PropertyCondition($A::NameProperty, 'WARP Panel'))) }
$win = $null
foreach ($i in 1..60) { Start-Sleep -Milliseconds 500; $win = Win; if ($win) { break } }
if (-not $win) { 'FAIL window did not open'; return }

function El([string]$Id) { (Win).FindFirst($Tree::Descendants, (New-Object System.Windows.Automation.PropertyCondition($A::AutomationIdProperty, $Id))) }
function Click([string]$Id) { $e = El $Id; if (-not $e) { throw "button $Id not found" }; $e.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke() }
function Txt([string]$Id) { $e = El $Id; if ($e) { $e.Current.Name } else { '' } }
function WaitHome([string[]]$Want, [int]$Sec) {
    $t0 = Get-Date
    while (((Get-Date) - $t0).TotalSeconds -lt $Sec) { $s = Txt 'HomeState'; if ($s -in $Want) { return $s }; Start-Sleep 2 }
    return (Txt 'HomeState')
}
function Shot([string]$Name) {
    if (-not $ShotDir) { return }
    Start-Sleep 2
    $h = [IntPtr](Win).Current.NativeWindowHandle
    $rc = New-Object WinShot+RECT; [void][WinShot]::GetWindowRect($h, [ref]$rc)
    $bmp = New-Object System.Drawing.Bitmap ($rc.R - $rc.L), ($rc.B - $rc.T); $g = [System.Drawing.Graphics]::FromImage($bmp); $dc = $g.GetHdc(); [void][WinShot]::PrintWindow($h, $dc, 2); $g.ReleaseHdc($dc)
    $bmp.Save((Join-Path $ShotDir $Name))
}
$res = @()
function Check($n, $ok, $d) { $script:res += [bool]$ok; '{0}  {1,-34} {2}' -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $n, $d }

try {
    $t0 = Get-Date
    Start-Sleep 6
    $s = WaitHome @('Connected') 600
    Start-Sleep 10
    $s = WaitHome @('Connected') 120
    Check 'Start-up ends Connected' ($s -eq 'Connected') ("{0:N0} s - '{1}'" -f ((Get-Date) - $t0).TotalSeconds, (Txt 'HomeSub'))
    Check 'Info rows' ((Txt 'InfoPing') -match 'ms') ('{0} | {1} | {2} | {3}' -f (Txt 'InfoServer'), (Txt 'InfoPing'), (Txt 'InfoLoc'), (Txt 'InfoFix'))
    Shot 'screenshot-home.png'

    Click 'BtnSettings'; Start-Sleep 3
    Check 'Settings page opens' ([bool](El 'ServerCombo')) ('server: ' + (El 'ServerCombo').Current.Name + ' / ' + (Txt 'TestedText'))
    Shot 'screenshot-settings.png'
    Click 'BtnBack'; Start-Sleep 2

    Click 'LinkGame'; $s = WaitHome @('Paused for gaming') 30
    Check 'Pause for gaming' ($s -eq 'Paused for gaming') $s
    Start-Sleep 70
    Check 'Stays paused 70 s (auto-fix)' ((Txt 'HomeState') -eq 'Paused for gaming') (Txt 'HomeState')
    Click 'LinkGame'; $s = WaitHome @('Connected') 150
    Check 'Resume WARP' ($s -eq 'Connected') $s

    Click 'BtnMain'; $s = WaitHome @('Disconnected') 30
    Check 'Disconnect button' ($s -eq 'Disconnected') $s
    Click 'BtnMain'; $s = WaitHome @('Connected') 150
    Check 'Connect button' ($s -eq 'Connected') $s

    & $Cli disconnect | Out-Null
    $t0 = Get-Date; $ok = $false
    while (((Get-Date) - $t0).TotalSeconds -lt 180) { Start-Sleep 5; if (((& $Cli status) -join ' ') -match 'Connected') { $ok = $true; break } }
    Check 'Auto-reconnect after a drop' $ok ("{0:N0} s" -f ((Get-Date) - $t0).TotalSeconds)
}
catch { Check 'Script error' $false $_.Exception.Message }

''
'{0} of {1} passed. WARP Panel left running.' -f @($res | Where-Object { $_ }).Count, $res.Count
