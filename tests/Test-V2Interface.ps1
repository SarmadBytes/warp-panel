# Runs the real WPF and WinForms UI handlers with a process-local daemon and OS double.
# Run in a fresh Windows PowerShell -STA process. -SaveScreenshots writes three PNGs in docs.
param([switch]$SaveScreenshots, [switch]$StartupOnly)
$ErrorActionPreference = 'Stop'
if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') { throw 'Run in Windows PowerShell with -STA.' }
$fixtureRepo = Split-Path $PSScriptRoot
$fixturePath = Join-Path $fixtureRepo ('.test-runs\interface-' + [guid]::NewGuid().ToString('N'))
$fixtureDriver = Join-Path $PSScriptRoot 'fixtures\InterfaceDriver.ps1'
$dataBefore = $env:WARP_PANEL_DATA_DIR
$yesBefore = $env:WARPPANEL_AUTOYES
$fixtureData = [hashtable]::Synchronized(@{
    State='Disconnected'; Protocol='WireGuard'; Mode='WarpWithDnsOverHttps'; Http='MASQUE (HTTP/2)'
    Endpoint='188.114.96.228:500'; Family='off'; ServiceDown=$true; DelayTransfer=$false; RejectEndpoint=''
    Commands=[Collections.Concurrent.ConcurrentQueue[string]]::new()
})
[AppDomain]::CurrentDomain.SetData('WarpPanelUiFixture',$fixtureData)

# These commands are resolved in the panel's main runspace. Network workers use the private module.
function Get-ScheduledTask { param($TaskName,$ErrorAction) $fixtureData.Task }
function New-ScheduledTaskAction { param($Execute,$Argument) [pscustomobject]@{ Execute=$Execute; Arguments=$Argument } }
function New-ScheduledTaskTrigger { param([switch]$Once,$At,$RepetitionInterval) 'trigger' }
function New-ScheduledTaskSettingsSet { param([switch]$AllowStartIfOnBatteries,[switch]$DontStopIfGoingOnBatteries,[switch]$StartWhenAvailable,$MultipleInstances,$ExecutionTimeLimit) [pscustomobject]@{ ExecutionTimeLimit=[Xml.XmlConvert]::ToString($ExecutionTimeLimit) } }
function Set-ScheduledTask { param($TaskName,$Settings,$ErrorAction) $fixtureData.Task.Settings=$Settings; $fixtureData.TaskUpdates++ }
function Register-ScheduledTask { param($TaskName,$Action,$Trigger,$Settings,$Description,$ErrorAction) $fixtureData.Task = [pscustomobject]@{ State='Ready'; Actions=@($Action); Settings=$Settings } }
function Unregister-ScheduledTask { param($TaskName,$Confirm,$ErrorAction) $fixtureData.Task = $null }
function Enable-ScheduledTask { param($TaskName,$ErrorAction) $fixtureData.Task.State='Ready' }
function Get-ItemProperty { param($Path,$Name,$ErrorAction) if ($fixtureData.Startup) { [pscustomobject]@{ WarpPanel=$fixtureData.Startup } } }
function Set-ItemProperty { param($Path,$Name,$Value,$ErrorAction) $fixtureData.Startup=$Value }
function Remove-ItemProperty { param($Path,$Name,$ErrorAction) $fixtureData.Startup=$null }

try {
    [void][IO.Directory]::CreateDirectory((Join-Path $fixturePath 'lib'))
    $env:WARP_PANEL_DATA_DIR = Join-Path $fixturePath 'data'
    $env:WARPPANEL_AUTOYES = '1'
    Copy-Item (Join-Path $fixtureRepo 'endpoints.json') $fixturePath
    Copy-Item (Join-Path $fixtureRepo 'watchdog.ps1') $fixturePath
    Copy-Item (Join-Path $fixtureRepo 'lib\WarpPanel.xaml') (Join-Path $fixturePath 'lib')
    [void][IO.Directory]::CreateDirectory($env:WARP_PANEL_DATA_DIR)
    '{"autoRetest":true,"firstRunDone":false,"connectOnStart":false}' | Set-Content (Join-Path $env:WARP_PANEL_DATA_DIR 'settings.json')
    '{"tested":"2026-12-01T12:00:00","results":[]}' | Set-Content (Join-Path $env:WARP_PANEL_DATA_DIR 'endpoint_results.json')
    $module = [IO.File]::ReadAllText((Join-Path $fixtureRepo 'lib\WarpPanel.psm1'))
    $backend = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'fixtures\InterfaceBackend.ps1'))
    [IO.File]::WriteAllText((Join-Path $fixturePath 'lib\WarpPanel.psm1'),$module + [Environment]::NewLine + $backend,[Text.Encoding]::UTF8)
    $source = [IO.File]::ReadAllText((Join-Path $fixtureRepo 'WarpPanel.ps1'))
    # Keep all event subscriptions and runtime code. Substitute process-external seams only.
    $substitutions = [ordered]@{
        'Local\WarpPanelSingleInstance' = ('Local\WarpPanelFixture' + [guid]::NewGuid().ToString('N'))
        '[System.Windows.Clipboard]::SetText($value)' = '$fixtureData.Clipboard = $value'
        '$Tray.Visible = $true' = '$Tray.Visible = $false'
        '[System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()' = '@()'
        '$Tray.ShowBalloonTip(6000, $Title, $Text, [System.Windows.Forms.ToolTipIcon]::Info)' = '$fixtureData.Notification = $Title'
        '[void]$App.Run()' = '. $fixtureDriver'
    }
    foreach ($key in $substitutions.Keys) {
        if (-not $source.Contains($key)) { throw "Missing fixture seam: $key" }
        $source = $source.Replace($key,$substitutions[$key])
    }
    $entry = Join-Path $fixturePath 'WarpPanel.ps1'
    [IO.File]::WriteAllText($entry,$source,[Text.Encoding]::UTF8)
    & $entry -Minimized
} finally {
    $env:WARP_PANEL_DATA_DIR = $dataBefore
    $env:WARPPANEL_AUTOYES = $yesBefore
    [AppDomain]::CurrentDomain.SetData('WarpPanelUiFixture',$null)
}
