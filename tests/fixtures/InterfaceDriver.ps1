# Exercises the real native controls against the process-local interface fixture.
# Loaded by Test-V2Interface.ps1. Never run directly or with the installed client.
$ErrorActionPreference = 'Stop'

function Assert-Ui([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
    Write-Host "PASS $Message"
}

function Pump-Ui {
    $frame = [Windows.Threading.DispatcherFrame]::new()
    $wake = [Windows.Threading.DispatcherTimer]::new()
    $wake.Interval = [TimeSpan]::FromMilliseconds(35)
    $wake.Tag = $frame
    $wake.Add_Tick({ $this.Stop(); $this.Tag.Continue = $false })
    $wake.Start()
    [Windows.Threading.Dispatcher]::PushFrame($frame)
}

function Wait-Ui([scriptblock]$Condition, [string]$Message, [int]$Seconds = 15) {
    $deadline = [datetime]::UtcNow.AddSeconds($Seconds)
    do {
        Pump-Ui
        if (& $Condition) { Write-Host "PASS $Message"; return }
    } while ([datetime]::UtcNow -lt $deadline)
    throw "$Message Timed out. $($ui.LogBox.Text)"
}

function Click-Ui([string]$Name) {
    if (-not $ui[$Name].IsEnabled) { throw "$Name is disabled." }
    $ui[$Name].RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    Pump-Ui
}

function Save-FixtureImage([string]$File) {
    $Window.UpdateLayout()
    Pump-Ui
    $client = $Window.Content
    $target = [Windows.Media.Imaging.RenderTargetBitmap]::new(
        [int]$client.ActualWidth, [int]$client.ActualHeight, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
    $target.Render($client)
    $encoder = [Windows.Media.Imaging.PngBitmapEncoder]::new()
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($target))
    $stream = [IO.File]::Create((Join-Path $fixtureRepo "docs\$File"))
    try { $encoder.Save($stream) } finally { $stream.Dispose() }
}

try {
    Show-Window
    Wait-Ui { $ui.HomeState.Text -eq 'Waiting for WARP' } 'Service outage leaves the window alive'
    Assert-Ui ($ui.WelcomeCard.Visibility -eq 'Visible') 'First start shows setup guidance'
    Assert-Ui (-not (Test-DailyDue)) 'Migrated v4 data does not trigger a sweep'
    Assert-Ui ([bool]$Settings.dailyBaseline) 'Migration stores its 24-hour baseline'
    Click-Ui BtnDismissWelcome
    Assert-Ui ($Settings.firstRunDone -and $ui.WelcomeCard.Visibility -eq 'Collapsed') 'Welcome dismissal is saved'
    $fixtureData.ServiceDown = $false
    Update-Status -WithTrace
    Wait-Ui { $script:ClientReady -and $ui.HomeState.Text -eq 'Disconnected' } 'Service recovery is detected in the same window'
    Assert-Ui (-not ($fixtureData.Commands.ToArray() -match '^(connect|disconnect|mode |tunnel .* set )')) 'Startup does not mutate WARP'
    if ($StartupOnly) { return }
    Click-Ui BtnSettings
    Assert-Ui ($ui.SettingsView.Visibility -eq 'Visible' -and $ui.ModeCombo.SelectedItem.Content -eq 'warp+doh') 'Settings shows the long client mode correctly'
    $ui.WatchdogBox.IsChecked = $true
    Assert-Ui ($fixtureData.Task.Settings.ExecutionTimeLimit -eq 'PT10M') 'Auto-fix has a ten minute limit'
    Assert-Ui ($fixtureData.Task.Actions[0].Arguments.EndsWith('"' + $env:WARP_PANEL_DATA_DIR + '"')) 'Watchdog action carries the isolated profile'
    $fixtureData.Task.Settings.ExecutionTimeLimit = 'PT72H'
    Update-WatchdogLimit
    Update-WatchdogLimit
    Assert-Ui ($fixtureData.Task.Settings.ExecutionTimeLimit -eq 'PT10M' -and $fixtureData.TaskUpdates -eq 1) 'Owned task is upgraded only once'
    $ui.WatchdogBox.IsChecked = $false
    Assert-Ui (-not $fixtureData.Task) 'Auto-fix toggle removes the owned fixture task'
    $fixtureData.Task = [pscustomobject]@{ State='Ready'; Actions=@([pscustomobject]@{ Execute='wscript.exe'; Arguments='"other\watchdog-hidden.vbs"' }) }
    Update-Footer
    Update-WatchdogLimit
    Assert-Ui ($fixtureData.TaskUpdates -eq 1) 'A foreign task is never upgraded'
    Assert-Ui (-not $ui.WatchdogBox.IsEnabled) 'Another installation keeps ownership of its watchdog'
    $fixtureData.Task = $null
    Update-Footer
    $ui.FamilyCombo.SelectedIndex = 1
    Wait-Ui { -not $script:Busy -and -not $script:Polling -and $fixtureData.Family -eq 'malware' } 'Content filter completes through its real handler'
    $ui.DiagnosticsPanel.IsExpanded = $true
    $ui.CmdBox.Text = 'status'
    Click-Ui BtnRun
    Wait-Ui { -not $script:Busy -and -not $script:Polling -and $ui.LogBox.Text -match '> warp-cli status' } 'Diagnostics logs command output'
    Click-Ui BtnCopy
    Assert-Ui ($fixtureData.Clipboard -match '> warp-cli status') 'Copy log captures diagnostics'
    $ui.DiagnosticsPanel.IsExpanded = $false
    Click-Ui BtnServers
    Assert-Ui ($ui.ServerGrid.Items.Count -eq 13) 'Servers shows all 13 approved rows'
    $before = $fixtureData.Endpoint
    $ui.ServerGrid.SelectedIndex = 1
    Assert-Ui ($fixtureData.Endpoint -eq $before) 'Selecting a row does not switch WARP'
    Click-Ui BtnUseServer
    Wait-Ui { -not $script:Busy -and $ui.HomeState.Text -eq 'Connected' } 'Using a server connects'
    Assert-Ui ($fixtureData.Endpoint -ne $before -and $fixtureData.Mode -eq 'WarpWithDnsOverHttps') 'Server switch preserves tunnel mode'
    $chosen = $fixtureData.Endpoint
    $bad = $ui.ServerGrid.Items | Where-Object { $_.Endpoint -ne $script:CurrentServer -and $_.Endpoint -like 'wg:*' } | Select-Object -First 1
    $fixtureData.RejectEndpoint = (Split-WarpServer $bad.Endpoint).Endpoint
    $ui.ServerGrid.SelectedItem = $bad
    Click-Ui BtnUseServer
    Wait-Ui { -not $script:Busy -and -not $script:Polling } 'Failed switch finishes rollback'
    Assert-Ui ($fixtureData.State -eq 'Connected' -and $fixtureData.Endpoint -eq $chosen -and $ui.ActionNotice.Visibility -eq 'Visible') 'Failed switch restores the connected route and reports the failure'
    $fixtureData.RejectEndpoint = ''
    $MiOpen.PerformClick()
    $MiServers.PerformClick()
    Assert-Ui ($ui.ServersView.Visibility -eq 'Visible') 'Tray opens Servers directly'
    Click-Ui BtnBack
    Click-Ui LinkCopy
    Assert-Ui ($fixtureData.Clipboard -match 'Tunnel estimate:') 'Copy details includes the tunnel estimate'
    $fixtureData.DelayTransfer = $true
    $beforeCancel = $fixtureData.Commands.Count
    Click-Ui LinkSpeed
    Wait-Ui { $script:Busy -and $script:ActionState.Before -and $ui.BtnStopTest.Content -eq 'Cancel' } 'Speed test offers Cancel'
    Click-Ui BtnStopTest
    Wait-Ui { -not $script:Busy -and -not $script:Polling } 'Speed test cancellation completes'
    $calls = $fixtureData.Commands.ToArray() | Select-Object -Skip $beforeCancel
    Assert-Ui (($calls -contains "tunnel endpoint set $chosen") -and ($calls -contains 'connect') -and $fixtureData.State -eq 'Connected' -and -not (Test-WarpPause)) 'Cancel restores and reconnects without pausing'
    $fixtureData.DelayTransfer = $false
    Click-Ui LinkSpeed
    Wait-Ui { -not $script:Busy -and -not $script:Polling -and $Settings.lastSpeed -gt 0 } 'Speed panel saves fixture rates'
    Click-Ui LinkGame
    Wait-Ui { -not $script:Busy -and $ui.HomeState.Text -eq 'Paused for gaming' } 'Gaming pause disconnects and persists'
    $MiGame.PerformClick()
    Wait-Ui { -not $script:Busy -and $ui.HomeState.Text -eq 'Connected' } 'Tray resumes gaming pause'
    Click-Ui BtnServers
    $fixtureData.DelayTransfer = $true
    Click-Ui LinkRetest
    Wait-Ui { $script:Busy -and $ui.Overlay.Visibility -eq 'Visible' -and $ui.OverlayLine.Text -match '^1 of 13' } 'Sweep progress stays visible from Servers'
    Click-Ui BtnSettings
    Click-Ui BtnStopTest
    Wait-Ui { -not $script:Busy -and $fixtureData.State -eq 'Connected' -and -not (Test-WarpPause) } 'Cancel from Settings reconnects WARP'
    Assert-Ui ($fixtureData.Endpoint -eq $chosen -and $fixtureData.Mode -eq 'WarpWithDnsOverHttps') 'Stop restores the original server and preserves mode'
    Assert-Ui (-not (Get-WarpEndpointResults).fullTested) 'Interrupted sweep does not claim completion'
    $fixtureData.DelayTransfer = $false
    $fixtureData.State = 'Disconnected'
    $fixtureData.Mode = 'DnsOverHttps'
    Update-Status -WithTrace
    Wait-Ui { -not $script:Polling -and $script:Config.Mode -eq 'DnsOverHttps' } 'DNS-only mode can be read'
    Click-Ui BtnBack
    Click-Ui BtnMain
    Wait-Ui { -not $script:Busy -and $ui.HomeState.Text -eq 'Connected' } 'Connect is usable in DNS-only mode'
    Assert-Ui ($fixtureData.Mode -eq 'DnsOverHttps') 'Connect keeps DNS-only mode'
    $fixtureData.Mode = 'WarpWithDnsOverHttps'
    Update-Status -WithTrace
    Wait-Ui { -not $script:Polling -and $script:Config.Mode -eq 'WarpWithDnsOverHttps' } 'Tunnel mode can be read again'
    $workingRoute = $fixtureData.Endpoint
    $fixtureData.RejectEndpoint = '188.114.96.1:2408'
    $custom = Join-Path $env:WARP_PANEL_DATA_DIR 'endpoints.json'
    Write-WarpJson -Path $custom -Value @{ endpoints=@("wg:$($fixtureData.RejectEndpoint)") }
    Click-Ui BtnServers
    Click-Ui LinkRetest
    Wait-Ui { -not $script:Busy -and -not $script:Polling -and $ui.ActionNoticeText.Text -match 'No server passed' } 'Repair surfaces a no-winner result'
    Assert-Ui ($fixtureData.State -eq 'Connected' -and $fixtureData.Endpoint -eq $workingRoute) 'No-winner repair reconnects the route it started on'
    $fixtureData.RejectEndpoint = ''
    Remove-Item -LiteralPath $custom
    Update-ServerList
    Click-Ui BtnServers
    Click-Ui LinkRetest
    Wait-Ui { -not $script:Busy -and -not $script:Polling -and [bool](Get-WarpEndpointResults).fullTested } 'Full simulated sweep saves a verified winner' 35
    Assert-Ui (@((Get-WarpEndpointResults).results).Count -eq 13) 'Full sweep writes one row per approved server'
    Assert-Ui ($fixtureData.Mode -eq 'WarpWithDnsOverHttps') 'Full sweep keeps the original tunnel mode'
    Assert-Ui (@($ui.ServerGrid.Items | Where-Object Result -match 'fastest|Fastest').Count -eq 1) 'Fastest measured route is visible'
    Assert-Ui (@($ui.ServerGrid.Items | Where-Object { $_.Result -match '^Current' -and $_.LastWorked -ne '-' }).Count -eq 1) 'Current route shows when it worked'
    $testedBefore = (Get-WarpEndpointResults).fullTested
    Click-Ui BtnBack
    Click-Ui LinkFix
    Wait-Ui { -not $script:Busy -and -not $script:Polling -and $ui.ActionNoticeText.Text -like 'Connected to *' } 'Repair now reconnects'
    Assert-Ui ((Get-WarpEndpointResults).fullTested -eq $testedBefore) 'Repair does not run a sweep'
    $watchdog = Join-Path $Root 'watchdog.ps1'
    $fixtureData.State = 'Disconnected'
    Set-WarpPause
    & $watchdog
    Assert-Ui ($fixtureData.State -eq 'Disconnected') 'Watchdog respects the fixture pause'
    Set-WarpPause -Clear
    & $watchdog
    Assert-Ui ($fixtureData.State -eq 'Connected' -and $fixtureData.Mode -eq 'WarpWithDnsOverHttps') 'Watchdog reconnects through the existing tunnel mode'
    $Window.Width = $Window.MinWidth
    $Window.Height = $Window.MinHeight
    Click-Ui BtnSettings
    $Window.UpdateLayout()
    Assert-Ui ($ui.SettingsView.ScrollableHeight -gt 0) 'Settings scrolls at the minimum window size'
    if ($SaveScreenshots) {
        $Timer.Stop()
        $Window.Width = 820; $Window.Height = 760
        $ui.ActionNotice.Visibility = 'Collapsed'
        $ui.DetLive.Text = ('{0} 2.6 Mbps   {1} 0.4 Mbps' -f [char]0x2193, [char]0x2191)
        Show-Page 'Home'; Save-FixtureImage 'screenshot-home.png'
        Show-Page 'Settings'; Save-FixtureImage 'screenshot-settings.png'
        $Window.Height = 850
        Show-Page 'Servers'; Save-FixtureImage 'screenshot-servers.png'
    }
} finally {
    if ($script:Busy) {
        Stop-CurrentAction
        Wait-Ui { -not $script:Busy } 'Pending fixture action cleaned up'
    }
    $script:Quitting = $true
    $Window.Close()
}
