# Save-Screenshots.ps1 - makes the README screenshots (home, settings, server list open). Does not connect or disconnect.
# Usage   : powershell -STA -ExecutionPolicy Bypass -File tests\Save-Screenshots.ps1 [-ShotDir docs]
# Prereq  : WARP Panel closed (one copy only). Run after a server test so the server list has results.
#           Leaves WARP Panel running (minimized to tray is up to you).

param([string]$ShotDir = (Join-Path (Split-Path $PSScriptRoot -Parent) 'docs'))

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing
Add-Type @'
using System; using System.Runtime.InteropServices;
public class WinShot2 { [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr dc, uint f);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
public struct RECT { public int L,T,R,B; } }
'@
[void][WinShot2]::SetProcessDPIAware()
$Root = Split-Path $PSScriptRoot -Parent
$p = Start-Process powershell.exe -ArgumentList @('-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', (Join-Path $Root 'WarpPanel.ps1')) -PassThru
$A = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]
$byPid = New-Object System.Windows.Automation.AndCondition(
    (New-Object System.Windows.Automation.PropertyCondition($A::ProcessIdProperty, $p.Id)),
    (New-Object System.Windows.Automation.PropertyCondition($A::NameProperty, 'WARP Panel')))
$win = $null
foreach ($i in 1..60) { Start-Sleep -Milliseconds 500; $win = $A::RootElement.FindFirst($TS::Children, $byPid); if ($win) { break } }
if (-not $win) { 'FAIL window did not open'; return }
function El([string]$Id) { $win.FindFirst($TS::Descendants, (New-Object System.Windows.Automation.PropertyCondition($A::AutomationIdProperty, $Id))) }
function Click([string]$Id) { (El $Id).GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke() }
function Rect { $h = [IntPtr]$win.Current.NativeWindowHandle; $rc = New-Object WinShot2+RECT; [void][WinShot2]::GetWindowRect($h, [ref]$rc); return @($h, $rc) }
function Shot([string]$Name) {
    Start-Sleep 2
    $h, $rc = Rect
    $bmp = New-Object System.Drawing.Bitmap ($rc.R - $rc.L), ($rc.B - $rc.T)
    $g = [System.Drawing.Graphics]::FromImage($bmp); $dc = $g.GetHdc(); [void][WinShot2]::PrintWindow($h, $dc, 2); $g.ReleaseHdc($dc)
    $bmp.Save((Join-Path $ShotDir $Name)); "saved $Name"
}
function ShotWithList([string]$Name) {
    # The open drop-down list is its own pop-up window (wider than the panel): draw the panel (PrintWindow),
    # then copy only the list's screen area on top, on a white canvas - no desktop around it.
    Start-Sleep 2
    $h, $rc = Rect
    # Open list = union of the visible list items (children of the combo while it is expanded).
    $items = $combo.FindAll($TS::Descendants, (New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, [System.Windows.Automation.ControlType]::ListItem)))
    $vis = @($items | ForEach-Object { $_.Current.BoundingRectangle } | Where-Object { -not $_.IsEmpty -and $_.Width -gt 0 })
    if (-not $vis.Count) { 'list not found - plain shot'; Shot $Name; return }
    $l = ($vis | Measure-Object Left -Minimum).Minimum; $t = ($vis | Measure-Object Top -Minimum).Minimum
    $r = ($vis | Measure-Object Right -Maximum).Maximum; $b = ($vis | Measure-Object Bottom -Maximum).Maximum
    $lr = New-Object System.Windows.Rect ($l - 2), ($t - 2), ($r - $l + 4), ($b - $t + 4)
    $right = [math]::Max($rc.R, [int]$lr.Right + 8); $bottom = [math]::Max($rc.B, [int]$lr.Bottom + 8)
    $bmp = New-Object System.Drawing.Bitmap ($right - $rc.L), ($bottom - $rc.T)
    $g = [System.Drawing.Graphics]::FromImage($bmp); $g.Clear([System.Drawing.Color]::White)
    $win2 = New-Object System.Drawing.Bitmap ($rc.R - $rc.L), ($rc.B - $rc.T)
    $g2 = [System.Drawing.Graphics]::FromImage($win2); $dc = $g2.GetHdc(); [void][WinShot2]::PrintWindow($h, $dc, 2); $g2.ReleaseHdc($dc)
    $g.DrawImage($win2, 0, 0)
    $pop = New-Object System.Drawing.Bitmap ([int]$lr.Width + 4), ([int]$lr.Height + 4)
    $g3 = [System.Drawing.Graphics]::FromImage($pop); $g3.CopyFromScreen([int]$lr.Left - 2, [int]$lr.Top - 2, 0, 0, $pop.Size)
    $g.DrawImage($pop, [int]$lr.Left - 2 - $rc.L, [int]$lr.Top - 2 - $rc.T)
    $bmp.Save((Join-Path $ShotDir $Name)); "saved $Name"
}

Start-Sleep 8
Shot 'screenshot-home.png'
Click 'BtnSettings'; Start-Sleep 3
Shot 'screenshot-settings.png'
$h, $rc = Rect; [void][WinShot2]::SetForegroundWindow($h); Start-Sleep 1
$combo = El 'ServerCombo'
$combo.GetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
ShotWithList 'screenshot-servers.png'
$combo.GetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern).Collapse()
Click 'BtnBack'
'Done. WARP Panel left running (pid {0}).' -f $p.Id
