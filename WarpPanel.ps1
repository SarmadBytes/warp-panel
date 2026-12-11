# WarpPanel.ps1 - WARP Panel 3.0, a small Windows GUI for the official Cloudflare WARP client.
# Home, Servers and Settings stay in one native WPF window with a shared action bar.
# Tray     : coloured dot + menu; notifications when auto-fix switches server. Closing the window keeps it in the tray.
# Servers  : the full test measures your line without WARP, then each configured route (4 parallel streams,
#            6 s down + 6 s up, 10 pings), and reconnects to a verified winner.
# First start leaves the connection as found. Repair now tries recent routes without measuring speed.
#
# Usage   : double-click Start-WarpPanel.cmd   (or: powershell -STA -ExecutionPolicy Bypass -File WarpPanel.ps1 [-Minimized])
# Prereq  : Windows 10/11, Windows PowerShell 5.1 and the official Cloudflare WARP client.

param([switch]$Minimized)

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing

$Root = $PSScriptRoot
$ModulePath = Join-Path $Root 'lib\WarpPanel.psm1'
Import-Module $ModulePath -Force
$AppVersion = '3.1'
$TaskName = 'WarpPanel-Watchdog'
$RunKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'

# ---------- one copy only ----------
$script:Mutex = New-Object System.Threading.Mutex($false, 'Local\WarpPanelSingleInstance')
try { $ownsMutex = $script:Mutex.WaitOne(0) }
catch [System.Threading.AbandonedMutexException] { $ownsMutex = $true }
if (-not $ownsMutex) { $script:Mutex.Dispose(); [System.Windows.MessageBox]::Show('WARP Panel is already running (see the tray icon).', 'WARP Panel') | Out-Null; return }
try {

# ---------- panel settings ----------
$SettingsFile = Join-Path (Get-WarpPanelDataDir) 'settings.json'
$Settings = @{ autoRetest = $false; firstRunDone = $false; gaming = $false; lastSpeed = $null; lastSpeedUp = $null; lastDirect = $null; lastDirectUp = $null; lastSpeedAt = $null; lastSpeedNote = ''; trayHintShown = $false; connectOnStart = $false; dailyBaseline = $null; dailyAttempt = $null }
if (Test-Path $SettingsFile) {
    try {
        $j = Get-Content $SettingsFile -Raw | ConvertFrom-Json
        foreach ($k in @($Settings.Keys)) { if ($j.PSObject.Properties[$k]) { $Settings[$k] = $j.$k } }
    } catch { }
}
function Save-Settings { Write-WarpJson -Path $SettingsFile -Value $Settings }

[xml]$Xaml = Get-Content -LiteralPath (Join-Path $Root 'lib\WarpPanel.xaml') -Raw
$Window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $Xaml))
$ui = @{}
$Xaml.SelectNodes('//*[@*[local-name()="Name"]]') | ForEach-Object {
    $name = $_.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml')
    $control = $Window.FindName($name)
    if ($control) { $ui[$name] = $control }
}

# ---------- colours ----------
$BrushConv = New-Object System.Windows.Media.BrushConverter
function To-Brush([string]$c) { $BrushConv.ConvertFromString($c) }
$C = @{ Green = '#57DFC5'; Amber = '#F8CA74'; Red = '#FFA3A6'; Gray = '#AFC5DC' }
$Glyph = @{ Shield = [string][char]0xEA18; Game = [string][char]0xE7FC; Sync = [string][char]0xE895; Warn = [string][char]0xE7BA; Off = [string][char]0xE7E8 }
$ColoNames = @{ SIN = 'Singapore'; KHI = 'Karachi'; LHE = 'Lahore'; ISB = 'Islamabad'; DXB = 'Dubai'; FRA = 'Frankfurt'; AMS = 'Amsterdam'; LHR = 'London'; BOM = 'Mumbai'; DEL = 'Delhi'; MCT = 'Muscat'; RUH = 'Riyadh'; JED = 'Jeddah'; DOH = 'Doha'; BAH = 'Bahrain'; HKG = 'Hong Kong'; NRT = 'Tokyo' }
$CountryNames = @{ PK = 'Pakistan'; SA = 'Saudi Arabia'; AE = 'UAE'; GB = 'the UK'; US = 'the US'; IN = 'India'; QA = 'Qatar' }

# ---------- tray icon ----------
function New-DotIcon([string]$hex) {
    $bmp = New-Object System.Drawing.Bitmap 16, 16
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $brush = New-Object System.Drawing.SolidBrush ([System.Drawing.ColorTranslator]::FromHtml($hex))
    try {
        $g.SmoothingMode = 'AntiAlias'
        $g.FillEllipse($brush, 1, 1, 14, 14)
        [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
    } finally { $brush.Dispose(); $g.Dispose(); $bmp.Dispose() }
}
$TrayIcons = @{ Green = New-DotIcon $C.Green; Amber = New-DotIcon $C.Amber; Red = New-DotIcon $C.Red; Gray = New-DotIcon $C.Gray }
$Tray = New-Object System.Windows.Forms.NotifyIcon
$Tray.Icon = $TrayIcons.Gray
$Tray.Text = 'WARP Panel'
$Tray.Visible = $true
$TrayMenu = New-Object System.Windows.Forms.ContextMenuStrip
$MiStatus = $TrayMenu.Items.Add('Reading...'); $MiStatus.Enabled = $false
$MiRoute = $TrayMenu.Items.Add('Reading the WARP client'); $MiRoute.Enabled = $false
[void]$TrayMenu.Items.Add('-')
$MiOpen = $TrayMenu.Items.Add('Open WARP Panel')
$MiServers = $TrayMenu.Items.Add('Servers')
$MiToggle = $TrayMenu.Items.Add('Please wait'); $MiToggle.Enabled = $false
$MiGame = $TrayMenu.Items.Add('Pause for gaming')
$MiFix = $TrayMenu.Items.Add('Repair now')
[void]$TrayMenu.Items.Add('-')
$MiQuit = $TrayMenu.Items.Add('Quit')
$Tray.ContextMenuStrip = $TrayMenu

function Copy-PanelText([string]$value) {
    try { [System.Windows.Clipboard]::SetText($value); return $true }
    catch { Add-Log 'Clipboard is in use. Try Copy again.'; return $false }
}

function Show-Window { $Window.Show(); if ($Window.WindowState -eq 'Minimized') { $Window.WindowState = 'Normal' }; [void]$Window.Activate() }
function Notify([string]$Title, [string]$Text) { $Tray.ShowBalloonTip(6000, $Title, $Text, [System.Windows.Forms.ToolTipIcon]::Info) }

# ---------- background runner (keeps the window responsive) ----------
$Queue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
$iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
$iss.ImportPSModule(@($ModulePath))
$Pool = [runspacefactory]::CreateRunspacePool(1, 4, $iss, $Host)
$Pool.Open()
$Jobs = New-Object System.Collections.ArrayList
$script:Busy = $false
$script:Polling = $false
$script:LastTrace = [datetime]::MinValue
$script:TraceOk = $null
$script:TraceLoc = ''
$script:Quitting = $false
$script:Sync = $false
$script:CurrentServer = ''
$script:LastState = $null
$script:ConnectedSince = $null
$script:TraceIp = ''
$script:TraceIpWarp = $false
$script:ActionJob = $null
$ActionControls = 'LinkGame','LinkFix','LinkSpeed','LinkNext','LinkRetest','FamilyCombo','ProtoCombo','HttpCombo','ModeCombo','BtnReset','BtnRun'
$script:ClientReady = $false
$script:ClientPhase = ''
$script:Config = $null
$script:StartupConnect = $false
$script:QuitPending = $false
$script:TraceColo = ''
$script:StopMode = 'None'
$script:NicPrev = $null
$script:AutoFixOn = $false
$script:ServerRows = @()
$script:WdLogSize = 0
$WdLog = Join-Path (Get-WarpPanelDataDir) 'watchdog.log'
if (Test-Path $WdLog) { $script:WdLogSize = (Get-Item $WdLog).Length }

function Add-Log([string]$m) {
    if ($ui.LogBox.Text.Length -gt 64000) { $ui.LogBox.Text = $ui.LogBox.Text.Substring(32000) }
    $ui.LogBox.AppendText(('{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $m) + "`r`n")
    $ui.LogBox.ScrollToEnd()
}

function Set-Home([string]$State, [string]$Sub, [string]$Tone, [string]$Icon, [string]$Button) {
    # Tone = Green / Amber / Red / Gray
    $ui.HomeState.Text = $State
    $ui.HomeSub.Text = $Sub
    $ui.Ring.BorderBrush = To-Brush ($C[$Tone])
    $ui.RingIcon.Foreground = To-Brush ($C[$Tone])
    $ui.RingIcon.Text = $Glyph[$Icon]
    if ($Button) { $ui.BtnMain.Content = $Button; $MiToggle.Text = $Button }
    $ui.BtnMain.IsEnabled = $Button -ne 'Please wait'
    $MiToggle.Enabled = $ui.BtnMain.IsEnabled
    $Tray.Icon = $TrayIcons[$Tone]
    $t = "WARP Panel - $State"; if ($t.Length -gt 63) { $t = $t.Substring(0, 63) }
    $Tray.Text = $t
    $MiStatus.Text = $State
}

function Show-Page([string]$Page) {
    foreach ($name in 'Home','Servers','Settings') {
        $active = $name -eq $Page
        $ui[$name + 'View'].Visibility = if ($active) { 'Visible' } else { 'Collapsed' }
        $button = switch ($name) { Home { $ui.BtnBack } Servers { $ui.BtnServers } Settings { $ui.BtnSettings } }
        $button.Background = To-Brush $(if ($active) { '#DFECFC' } else { '#FFFFFF' })
        $button.Foreground = To-Brush $(if ($active) { '#124A94' } else { '#173D67' })
        [System.Windows.Automation.AutomationProperties]::SetHelpText($button, $(if ($active) { 'Current page' } else { '' }))
    }
    if ($Page -eq 'Servers') { Update-ServerList }
}

function Update-ActionControls {
    $enabled = $script:ClientReady -and -not $script:Busy
    foreach ($name in $ActionControls) { $ui[$name].IsEnabled = $enabled }
    $ui.HttpCombo.IsEnabled = $enabled -and $script:Config.Protocol -eq 'MASQUE'
    $ui.BtnUseServer.IsEnabled = $enabled -and [bool]$ui.ServerGrid.SelectedItem
    $ui.BtnSetup.IsEnabled = -not $script:Busy
    $MiFix.Enabled = $enabled
    $MiGame.Enabled = $enabled
}

function Start-Background {
    param([scriptblock]$Work, [object[]]$ArgList = @(), [scriptblock]$OnDone = {})
    $ps = [powershell]::Create()
    $ps.RunspacePool = $Pool
    [void]$ps.AddScript($Work)
    foreach ($a in $ArgList) { [void]$ps.AddArgument($a) }
    $job = [pscustomobject]@{ PS = $ps; Handle = $ps.BeginInvoke(); OnDone = $OnDone; Stopped = $false }
    [void]$Jobs.Add($job)
    return $job
}

function Start-Action {
    param([string]$Title, [scriptblock]$Work, [object[]]$ArgList = @(),
        [string]$HomeText = 'Working', [string]$HomeSub = 'Click Stop to cancel.',
        [scriptblock]$Done = {}, [ValidateSet('Disconnect', 'Restore', 'None')][string]$StopMode = 'Disconnect',
        [switch]$Resume, [switch]$RestoreMode)
    if ($script:Busy) { Add-Log 'Busy - wait for the current action to finish, or click Stop.'; return }
    $script:Busy = $true
    $script:ActionDone = $Done
    $script:ActionTitle = $Title
    $script:StopMode = $StopMode
    $script:RestoreMode = [bool]$RestoreMode
    $script:ActionState = [hashtable]::Synchronized(@{ Before = $null; WasConnected = $false; WasPaused = (Test-WarpPause); WasGaming = $Settings.gaming; Failed = $false; Cancelled = $false })
    Set-WarpTestLock
    Update-ActionControls
    $button = 'Stop'
    if ($StopMode -eq 'Restore') {
        $button = 'Cancel'
        $HomeSub = 'Click Cancel to stop and reconnect.'
    }
    $ui.BtnStopTest.Content = $button
    Set-Home $HomeText $HomeSub 'Amber' 'Sync' $button
    $ui.TestProgress.Value = 0
    $ui.TestProgress.IsIndeterminate = $true
    $ui.OverlayLine.Text = $Title
    $ui.BtnStopTest.IsEnabled = $true
    $ui.Overlay.Visibility = 'Visible'
    $ui.ActionNotice.Visibility = 'Collapsed'
    Add-Log "--- $Title"
    $script:ActionJob = Start-Background -ArgList @($Work.ToString(), $Queue, $ArgList, $script:ActionState, $StopMode, [bool]$Resume) -Work {
        param($source, $queue, $jobArgs, $state, $stopMode, $resume)
        $ErrorActionPreference = 'Stop'
        $lease = $null
        try {
            $lease = Open-WarpFileLease (Join-Path (Get-WarpPanelDataDir) 'watchdog.run') -TimeoutMs 25000
            if ($state.Cancelled) { return }
            if ($stopMode -ne 'None') {
                $state.WasConnected = (Get-WarpStatus).State -eq 'Connected'
                $state.Before = Get-WarpConfig
            }
            if ($resume -and $stopMode -ne 'Restore' -and -not $state.Cancelled) { Set-WarpPause -Clear }
            if (-not $state.Cancelled) { & ([scriptblock]::Create($source)) $queue @jobArgs }
        } catch {
            $state.Failed = $true
            Write-PanelLog -Queue $queue -Message ('Error: ' + $_.Exception.Message)
        } finally { if ($lease) { $lease.Dispose() } }
    } -OnDone {
        param($val)
        $stopped = [bool]($script:ActionJob -and $script:ActionJob.Stopped)
        $state = $script:ActionState
        $script:ActionJob = $null
        if ($stopped) {
            Add-Log "--- Stopped: $($script:ActionTitle)"
            if ($script:StopMode -eq 'Disconnect') { Set-WarpPause; $Settings.gaming = $false; Save-Settings }
        }
        elseif ($state.Failed) { Show-ActionNotice "$($script:ActionTitle) failed. See Settings > Diagnostics." }
        if (($stopped -or $state.Failed) -and $state.Before) {
            if (-not $stopped -and $state.WasPaused -and $script:StopMode -eq 'Disconnect') { Set-WarpPause }
            $reconnect = $state.WasConnected -and -not $state.WasPaused -and (-not $stopped -or $script:StopMode -eq 'Restore')
            $ui.OverlayLine.Text = 'Restoring the previous WARP settings...'
            [void](Start-Background -ArgList @($state.Before, $Queue, $reconnect, $script:RestoreMode) -Work {
                param($restore, $q, $reconnect, $restoreMode)
                try {
                    $result = Restore-WarpConfig -Config $restore -Queue $q -Reconnect:$reconnect -RestoreMode:$restoreMode
                    $result.Ok
                } catch { Write-PanelLog -Queue $q -Message ('Restore failed: ' + $_.Exception.Message); $false }
            } -OnDone {
                param($restored)
                if (-not $restored) { Show-ActionNotice 'Could not restore WARP settings. See Settings > Diagnostics.' }
                Complete-Action
            })
            return
        }
        if (-not $stopped -and -not $state.Failed) {
            try {
                if ($script:ActionResume) { Set-WarpPause -Clear; $Settings.gaming = $false; Save-Settings }
                & $script:ActionDone $val
            } catch { Add-Log ('UI error: ' + $_) }
        }
        Complete-Action
    }
    $script:ActionResume = [bool]$Resume
}

function Show-ActionNotice([string]$Message) {
    $ui.ActionNoticeText.Text = $Message
    $ui.ActionNotice.Visibility = 'Visible'
}

function Complete-Action {
    Set-WarpTestLock -Clear
    $script:Busy = $false
    $script:LastTrace = [datetime]::MinValue
    $ui.Overlay.Visibility = 'Collapsed'
    Update-ActionControls
    if ($script:QuitPending) { $script:Quitting = $true; $Window.Close(); return }
    Update-ServerList; Update-Footer
    Update-Status -WithTrace
}

function Stop-CurrentAction {
    # Only an explicit Stop on a connection change should leave WARP off.
    $j = $script:ActionJob
    if (-not $script:Busy) { Start-Disconnect 'Stop connecting'; return }
    if (-not $j) { return }
    if ($j.Stopped) { return }
    $j.Stopped = $true
    $script:ActionState.Cancelled = $true
    if ($script:StopMode -eq 'Disconnect') { Set-WarpPause }
    Add-Log 'Stopping...'
    Set-Home 'Stopping' 'Ending the job...' 'Amber' 'Sync' 'Please wait'
    $ui.BtnStopTest.IsEnabled = $false
    try { [void]$j.PS.BeginStop($null, $null) } catch { Add-Log ('Stop: ' + $_.Exception.Message) }
}

function Format-Elapsed($Time) {
    if (-not $Time) { return '-' }
    $age = (Get-Date) - [datetime]$Time
    if ($age.TotalMinutes -lt 1) { return 'just now' }
    if ($age.TotalHours -lt 1) { return "$($age.Minutes) min ago" }
    if ($age.TotalDays -lt 1) { return "$($age.Hours) h ago" }
    "$($age.Days) d ago"
}

function Show-CheckTimes($History, $NextTry) {
    $parts = @()
    if ($History.Checked) { $parts += 'Checked ' + (Format-Elapsed $History.Checked) }
    if ($History.LastFix) { $parts += 'Last auto-fix ' + $History.LastFix.ToString('h:mm tt') }
    if ($NextTry -and [datetime]$NextTry -gt (Get-Date)) { $parts += 'Next try ' + ([datetime]$NextTry).ToString('h:mm tt') }
    $ui.CheckTimes.Text = $parts -join "  $([char]183)  "
    $colors = @{ ok='#13816A'; warn='#D08C22'; fail='#BB3846'; off='#8E9CAB'; none='#D9E2ED' }
    $ui.HistoryStrip.Children.Clear()
    foreach ($slot in $History.Slots) {
        $bar = [Windows.Controls.Border]::new()
        $bar.Margin = [Windows.Thickness]::new(1,0,1,0)
        $bar.Background = To-Brush $colors[$slot]
        [void]$ui.HistoryStrip.Children.Add($bar)
    }
}

function Update-Status {
    param([switch]$WithTrace)
    if ($script:Polling) { return }
    $script:Polling = $true
    $doTrace = $WithTrace -or (((Get-Date) - $script:LastTrace).TotalSeconds -ge 30)
    [void](Start-Background -ArgList @($doTrace,$script:LastState,$script:CurrentServer,$script:ClientReady) -Work {
        param($doTrace,$previousState,$previousServer,$wasReady)
        try { [void](Get-WarpCliPath -ErrorAction Stop) }
        catch { return [pscustomobject]@{ Phase = 'Install' } }
        $r = [ordered]@{ Phase = 'Ready'; Status = $null; Config = $null; Stats = $null; Trace = $null; Paused = (Test-WarpPause); Family = $null }
        try {
            $r.Status = Get-WarpStatus -ErrorAction Stop
            if ($r.Status.Raw -match '(?i)missing registration|not registered|registration is missing') {
                return [pscustomobject]@{ Phase = 'Register' }
            }
            if (-not $wasReady -and $r.Status.State -in 'Unable','Disconnected','Unknown') {
                $registration = Invoke-WarpCli -Arguments @('registration','show')
                if ($registration.Output -match '(?i)missing registration|not registered|registration is missing|no registration') {
                    return [pscustomobject]@{ Phase = 'Register' }
                }
            }
            $r.Config = Get-WarpConfig -ErrorAction Stop
            if ($r.Status.State -eq 'Unknown') { throw 'Waiting for the WARP client service.' }
        } catch { return [pscustomobject]@{ Phase = 'Waiting'; Reason = $_.Exception.Message } }
        if (-not $wasReady -or $doTrace) { $r.Family = Get-WarpFamilies }
        if ($r.Status.State -eq 'Connected' -and (Test-WarpTunnelMode $r.Config.Mode)) { $r.Stats = Get-WarpTunnelStats }
        $id = ConvertTo-WarpServerId -Protocol $r.Config.Protocol -Endpoint $r.Config.Endpoint -MasqueHttp $r.Config.MasqueHttp
        if ($r.Status.State -in 'Connected','Disconnected' -and ($doTrace -or $previousState -ne $r.Status.State -or $previousServer -ne $id)) {
            $r.Trace = Get-WarpTrace -TimeoutSec 6
        }
        if ($doTrace) {
            try {
                $r.History = Get-WarpHistorySlots
                $r.NextTry = (Get-WarpWatchdogState).nextTry
            } catch {}
        }
        [pscustomobject]$r
    } -OnDone {
        param($res)
        $script:Polling = $false
        if (-not $res -or $script:Busy) { return }
        if ($res.History) { Show-CheckTimes $res.History $res.NextTry }
        $script:ClientPhase = $res.Phase
        $script:ClientReady = $res.Phase -eq 'Ready'
        $ui.BtnSetup.Visibility = if ($res.Phase -in 'Install','Register') { 'Visible' } else { 'Collapsed' }
        $ui.BtnSetup.Content = if ($res.Phase -eq 'Register') { 'Register device' } else { 'Install WARP' }
        if (-not $script:ClientReady) {
            $script:Config = $null
            $script:LastState = $null
            $script:CurrentServer = ''
            $script:TraceOk = $null
            $script:TraceIp = ''
            $MiRoute.Text = 'WARP client unavailable'
            $ui.ActiveServerText.Text = 'WARP client unavailable'
            foreach ($name in 'DetServer','DetIp','DetPing','DetSession') { $ui[$name].Text = '-' }
            switch ($res.Phase) {
                Install { Set-Home 'Install WARP' 'Install the official Cloudflare client to connect from this panel.' 'Gray' 'Off' 'Please wait' }
                Register { Set-Home 'Register this device' 'Cloudflare needs to register this device before it can connect.' 'Gray' 'Off' 'Please wait' }
                default { Set-Home 'Waiting for WARP' 'The client service is unavailable. The panel will check again shortly.' 'Amber' 'Sync' 'Please wait' }
            }
            $ui.BtnMain.Visibility = 'Collapsed'
            Update-ActionControls
            return
        }
        $ui.BtnMain.Visibility = 'Visible'
        $s = $res.Status; $conf = $res.Config
        $script:Config = $conf
        Sync-ExpertCombos -Config $conf -Family $res.Family
        if ($res.Trace) {
            $script:LastTrace = Get-Date; $script:TraceOk = $res.Trace.Ok
            $script:TraceLoc = $res.Trace.Loc; $script:TraceColo = $res.Trace.Colo
            if ($res.Trace.Ip) { $script:TraceIp = $res.Trace.Ip; $script:TraceIpWarp = [bool]$res.Trace.Ok } else { $script:TraceIp = '' }
        } elseif ($s.State -ne $script:LastState) {
            $script:TraceOk = $null
            $script:TraceIp = ''
        }
        $previous = $script:CurrentServer
        $script:CurrentServer = ConvertTo-WarpServerId -Protocol $conf.Protocol -Endpoint $conf.Endpoint -MasqueHttp $conf.MasqueHttp
        if ($previous -ne $script:CurrentServer -or ($res.History -and $ui.ServersView.IsVisible)) { Update-ServerList }
        $route = if ($script:CurrentServer) { Format-WarpServer $script:CurrentServer } else { 'Automatic server' }
        $MiRoute.Text = $route
        $ui.ActiveServerText.Text = "Configured route: $route"
        if ($s.State -eq 'Connected' -and $script:LastState -and $script:LastState -ne 'Connected') { $script:ConnectedSince = Get-Date }
        if ($s.State -ne 'Connected') { $script:ConnectedSince = $null }
        $script:LastState = $s.State
        Update-Details -Status $s -Config $conf -Stats $res.Stats

        Update-ActionControls
        $gaming = ($Settings.gaming -and $res.Paused)
        $ui.LinkGame.Content = if ($gaming) { 'Resume WARP' } else { 'Pause for gaming' }
        $MiGame.Text = $ui.LinkGame.Content
        $help = if ($script:AutoFixOn) { 'Auto-fix is on it.' } else { 'Try Next server or Repair now.' }
        switch ($s.State) {
            'Connected' {
                if (-not (Test-WarpTunnelMode $conf.Mode)) { Set-Home 'Connected' "Client mode: $($conf.Mode)." 'Green' 'Shield' 'Disconnect' }
                elseif ($null -eq $script:TraceOk) { Set-Home 'Checking traffic' 'Waiting for the Cloudflare route check.' 'Amber' 'Sync' 'Disconnect' }
                elseif (-not $script:TraceOk) { Set-Home 'Route unverified' "Cloudflare did not confirm this tunnel. $help" 'Amber' 'Warn' 'Disconnect' }
                else { Set-Home 'Connected' "Cloudflare confirmed WARP traffic." 'Green' 'Shield' 'Disconnect' }
            }
            'Connecting' { Set-Home 'Connecting' 'WARP is trying to connect. Click Stop to cancel.' 'Amber' 'Sync' 'Stop' }
            'Disconnected' {
                if ($gaming) { Set-Home 'Paused for gaming' 'WARP is off for low ping.' 'Gray' 'Game' 'Connect' }
                else { Set-Home 'Disconnected' 'WARP is off.' 'Gray' 'Off' 'Connect' }
            }
            default { Set-Home 'Not working' $(if ($s.Reason) { "$($s.Reason). $help" } else { $help }) 'Red' 'Warn' 'Disconnect' }
        }
        if ($script:StartupConnect) {
            $script:StartupConnect = $false
            if ($Settings.connectOnStart -and -not $res.Paused -and $s.State -eq 'Disconnected') { Start-Connect 'Start-up: connect' }
        }
    })
}

# ---------- details card ----------
function Format-Mbps([double]$v) { if ($v -ge 10) { '{0:n0} Mbps' -f $v } else { '{0:n1} Mbps' -f $v } }

function Format-Duration([timespan]$t) {
    if ($t.TotalHours -ge 1) { return ('{0} h {1} min' -f [int][math]::Floor($t.TotalHours), $t.Minutes) }
    if ($t.TotalMinutes -ge 1) { return ('{0} min' -f [int][math]::Floor($t.TotalMinutes)) }
    return ('{0} s' -f [int]$t.TotalSeconds)
}

function Update-Details {
    # Fills the details card from the last status poll (warp-cli settings, tunnel stats, Cloudflare trace).
    param($Status, $Config, $Stats)
    $up = $Status.State -eq 'Connected'
    $colo = if ($up -and $Stats -and $Stats.Colo) { $Stats.Colo } elseif ($up -and $script:TraceOk) { $script:TraceColo } else { '' }
    $city = if ($colo -and $ColoNames[$colo]) { $ColoNames[$colo] } else { $colo }
    $name = if ($script:CurrentServer) { Format-WarpServer $script:CurrentServer } else { "$($Config.Protocol) - automatic server" }
    $ui.DetServer.Text = if ($city) { "$name - $city" } else { $name }
    $ui.DetServer.ToolTip = $ui.DetServer.Text
    $country = if ($script:TraceLoc -and $CountryNames[$script:TraceLoc]) { $CountryNames[$script:TraceLoc] } elseif ($script:TraceLoc) { $script:TraceLoc } else { '' }
    $ui.DetIp.Text = if ($script:TraceIp) { '{0} - {1} {2}' -f $country, $script:TraceIp, $(if ($script:TraceIpWarp) { '(WARP)' } else { '(direct)' }) } else { '-' }
    $ui.DetPing.Text = if ($up -and $Stats -and $Stats.Latency) { '{0} - {1} loss' -f ($Stats.Latency -replace 'ms', ' ms'), $(if ($Stats.Loss) { $Stats.Loss } else { '?' }) } else { '-' }
    $ui.DetSession.Text = if ($up -and $Stats -and $Stats.Received) {
        '{0} {1}   {2} {3}{4}' -f [char]0x2193, $Stats.Received, [char]0x2191, $Stats.Sent, $(if ($script:ConnectedSince) { '   - ' + (Format-Duration ((Get-Date) - $script:ConnectedSince)) } else { '' })
    } else { '-' }
}

function Update-LiveSpeed {
    # Live speed from the WARP adapter counters, once a second. Sends no traffic.
    if ($script:LastState -ne 'Connected') { $script:NicPrev = $null; if ($ui.DetLive.Text -ne '-') { $ui.DetLive.Text = '-' }; return }
    $nic = $null
    try { $nic = [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object { $_.Name -eq 'CloudflareWARP' } | Select-Object -First 1 } catch { }
    if (-not $nic) { $ui.DetLive.Text = '-'; return }
    $st = $nic.GetIPStatistics(); $now = [datetime]::Now
    if ($script:NicPrev) {
        $sec = ($now - $script:NicPrev.T).TotalSeconds
        if ($sec -gt 0.2) {
            $down = [math]::Max(0, $st.BytesReceived - $script:NicPrev.R) * 8 / 1e6 / $sec
            $upl = [math]::Max(0, $st.BytesSent - $script:NicPrev.S) * 8 / 1e6 / $sec
            $ui.DetLive.Text = '{0} {1}   {2} {3}' -f [char]0x2193, (Format-Mbps $down), [char]0x2191, (Format-Mbps $upl)
        }
    }
    $script:NicPrev = @{ T = $now; R = $st.BytesReceived; S = $st.BytesSent }
}

function Format-Pair($Down, $Up) {
    # "31 / 25 Mbps" (down / up). Up may be missing on old results.
    if ($null -eq $Down -or "$Down" -eq '') { return '-' }
    if ($null -eq $Up -or "$Up" -eq '') { return (Format-Mbps ([double]$Down)) }
    '{0} / {1}' -f ((Format-Mbps ([double]$Down)) -replace ' Mbps$', ''), (Format-Mbps ([double]$Up))
}

function Show-SpeedText {
    $legacyDirect = $Settings.lastSpeedNote -in @('direct', 'WARP off') -and $null -eq $Settings.lastDirect
    $warp = if (-not $legacyDirect -and $Settings.lastSpeed) { Format-Pair $Settings.lastSpeed $Settings.lastSpeedUp }
    $direct = if ($Settings.lastDirect) { Format-Pair $Settings.lastDirect $Settings.lastDirectUp } elseif ($legacyDirect) { Format-Mbps ([double]$Settings.lastSpeed) }
    if (-not $warp -and -not $direct) { $ui.DetSpeed.Text = 'not run yet'; return }
    $parts = @()
    if ($warp) { $parts += "WARP $warp" }
    if ($direct) { $parts += "no WARP $direct" }
    $txt = $parts -join '  |  '
    if ($Settings.lastSpeedAt) {
        try { $t = [datetime]$Settings.lastSpeedAt; $txt += ' - ' + $(if ($t.Date -eq (Get-Date).Date) { $t.ToString('HH:mm') } else { $t.ToString('dd MMM HH:mm') }) } catch { }
    }
    $ui.DetSpeed.Text = $txt
}

function Save-SpeedResult($Result) {
    $Settings.lastSpeed = if ($Result.Warp) { $Result.Warp.Mbps } else { $null }
    $Settings.lastSpeedUp = if ($Result.Warp) { $Result.Warp.UpMbps } else { $null }
    $Settings.lastDirect = if ($Result.Direct) { $Result.Direct.Mbps } else { $null }
    $Settings.lastDirectUp = if ($Result.Direct) { $Result.Direct.UpMbps } else { $null }
    $Settings.lastSpeedAt = (Get-Date).ToString('o')
    $Settings.lastSpeedNote = if ($Result.Warp) { 'via WARP' } else { 'direct' }
    Save-Settings
    Show-SpeedText
}

# ---------- server list, footer ----------
function Update-ServerList {
    $catalogWarnings = @()
    try { $rows = @(Get-WarpSortedEndpoints -RepoRoot $Root -WarningVariable catalogWarnings -WarningAction SilentlyContinue) }
    catch { $ui.TestedText.Text = $_.Exception.Message; return }
    $script:ServerRows = $rows
    $script:BestEndpoint = $rows | Where-Object { $_.Ok -and $null -ne $_.Mbps } |
        Sort-Object Mbps -Descending | Select-Object -First 1 -ExpandProperty Endpoint
    $selected = $ui.ServerGrid.SelectedItem.Endpoint
    $direct = Get-WarpDirectResult
    $directDown = if ($direct -and $null -ne $direct.Mbps -and "$($direct.Mbps)" -ne '') { [double]$direct.Mbps } else { $null }
    $ui.DirectText.Text = if ($direct -and ($null -ne $directDown -or $direct.PingMs)) {
        $when = try { $t = [datetime]$direct.Tested; if ($t.Date -eq (Get-Date).Date) { $t.ToString('HH:mm') } else { $t.ToString('dd MMM HH:mm') } } catch { '' }
        'Without WARP: {0}, ping {1} ms ({2}). "vs direct" = download through WARP as a share of this.' -f (Format-Pair $direct.Mbps $direct.UpMbps), $direct.PingMs, $when
    } else { 'Without WARP: not measured yet. "Re-test all servers" and "Test speed" measure it.' }
    $display = @(foreach ($r in $rows) {
        [pscustomobject]@{
            Endpoint = $r.Endpoint
            Route = (Format-WarpServer $r.Endpoint) -replace '^WireGuard ', 'WG '
            LastWorked = Format-Elapsed $r.LastOk
            City = if ($r.Colo -and $ColoNames[$r.Colo]) { $ColoNames[$r.Colo] } elseif ($r.Colo) { $r.Colo } else { '-' }
            # "Fastest" = fastest download in the last full test (header line shows its time).
            Result = $(
                $fastest = $r.Endpoint -eq $script:BestEndpoint
                if ($r.Endpoint -eq $script:CurrentServer) { if ($fastest) { 'Current, fastest' } else { 'Current' } }
                elseif ($fastest) { 'Fastest' } elseif ($r.Ok) { 'Verified' } elseif ($r.Tested) { 'Failed' } else { 'Untested' })
            Ping = if ($null -ne $r.PingMs) { "$($r.PingMs) ms" } else { '-' }
            Loss = if ($null -ne $r.LossPct) { "$($r.LossPct)%" } else { '-' }
            Down = if ($null -ne $r.Mbps) { "$($r.Mbps)" } else { '-' }
            Up = if ($null -ne $r.UpMbps) { "$($r.UpMbps)" } else { '-' }
            Share = if ($null -ne $r.Mbps -and $directDown -gt 0) { '{0}%' -f [int][math]::Round(100 * $r.Mbps / $directDown) } else { '-' }
        }
    })
    $ui.ServerGrid.ItemsSource = $display
    $ui.ServerGrid.SelectedItem = $display | Where-Object Endpoint -eq $selected | Select-Object -First 1
    Update-ActionControls
    $age = Get-WarpResultsAgeHours
    $ok = @($rows | Where-Object Ok).Count
    $tested = @($rows | Where-Object Tested).Count
    $ui.TestedText.Text = if ($null -eq $age) { "$($rows.Count) servers  |  $tested tested  |  $ok verified" } else {
        $t = [datetime](Get-WarpEndpointResults).fullTested
        $when = if ($t.Date -eq (Get-Date).Date) { $t.ToString('HH:mm') } else { $t.ToString('dd MMM') }
        "Full test $when  |  $ok of $($rows.Count) verified"
    }
    $ui.TestedText.ToolTip = $null
    if ($catalogWarnings.Count) {
        $ui.TestedText.Text += '  |  Check your custom server list'
        $ui.TestedText.ToolTip = $catalogWarnings -join "`n"
    }
}

function Test-OwnWatchdog($task) {
    return ($task -and $task.Actions.Count -eq 1 -and $task.Actions[0].Execute -match '(?i)(^|\\)wscript(\.exe)?$' -and $task.Actions[0].Arguments -eq $WatchdogArgs)
}

function Update-Footer {
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    $owned = Test-OwnWatchdog $task
    $script:AutoFixOn = $owned -and $task.State -ne 'Disabled'
    $script:Sync = $true
    $ui.WatchdogBox.IsEnabled = (-not $task -or $owned)
    $ui.WatchdogBox.IsChecked = $script:AutoFixOn
    $otherTask = if ($task -and -not $owned) { Get-EntryFolder ([string]$task.Actions[0].Arguments) } else { $null }
    $ui.InfoFix.Text = if ($otherTask) { 'Auto-fix belongs to another panel copy' } elseif ($script:AutoFixOn) { 'Auto-fix on' } else { 'Auto-fix off' }
    $ui.AutoFixDetail.Text = if ($otherTask) { "Locked: the Windows task runs another copy ($otherTask). Click the button below to use this copy." } else { 'Recover the connection when WARP fails (checks every minute).' }
    $ui.WatchdogBox.ToolTip = $ui.InfoFix.Text
    $saved = (Get-ItemProperty $RunKey -Name 'WarpPanel' -ErrorAction SilentlyContinue).WarpPanel
    $otherStart = if ($saved -and $saved -ne $StartCmd) { Get-EntryFolder ([string]$saved) } else { $null }
    $ui.StartupBox.IsEnabled = -not $otherStart
    $ui.StartupBox.IsChecked = $saved -eq $StartCmd
    $ui.StartupBox.ToolTip = if ($otherStart) { 'Another panel copy owns the Windows startup entry' } else { 'Launch this copy at sign-in' }
    $ui.StartupDetail.Text = if ($otherStart) { "Locked: Windows starts another copy at sign-in ($otherStart). Click the button below to use this copy." } else { 'Open in the system tray at sign-in.' }
    $ui.BtnTakeOver.Visibility = if ($otherTask -or $otherStart) { 'Visible' } else { 'Collapsed' }
    $script:Sync = $false
}

function Get-EntryFolder([string]$CommandLine) {
    # Folder of the .vbs a startup entry or task points to, for the "another copy" message.
    if ($CommandLine -match '"([^"]+\.vbs)"') { return (Split-Path -Parent $Matches[1]) }
    return $CommandLine
}

function Invoke-TakeOver {
    # Moves the Windows startup entry and the Auto-fix task from another panel copy (e.g. an older version) to this one.
    # Keeps their on/off state: a disabled task stays disabled.
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    $saved = (Get-ItemProperty $RunKey -Name 'WarpPanel' -ErrorAction SilentlyContinue).WarpPanel
    $ans = Confirm-Panel -Title 'Use this copy' -Text "Windows starts or repairs WARP with another WARP Panel copy.`n`nUse this copy ($Root) for start-up and Auto-fix instead? The other copy is not deleted, it just stops starting by itself."
    if ($ans -ne 'Yes') { return }
    try {
        if ($task -and -not (Test-OwnWatchdog $task)) {
            $wasOn = $task.State -ne 'Disabled'
            Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop
            if ($wasOn) { Install-Watchdog; Add-Log "Auto-fix now runs this copy (task '$TaskName')." }
            else { Add-Log 'Removed the other copy''s Auto-fix task (it was off).' }
        }
        if ($saved -and $saved -ne $StartCmd) {
            Set-ItemProperty $RunKey -Name 'WarpPanel' -Value $StartCmd -ErrorAction Stop
            Add-Log 'Windows now starts this copy at sign-in.'
        }
    } catch { Add-Log ('Could not take over: ' + $_.Exception.Message); Show-ActionNotice 'Could not move start-up or Auto-fix to this copy. See Settings > Diagnostics.' }
    Update-Footer
}

# ---------- actions ----------
function Start-FullTest([string]$Title) {
    if ($script:Busy) { return }
    if (-not (Confirm-TunnelMode)) { return }
    $list = @($script:ServerRows.Endpoint)
    if (-not $list.Count) { Show-ActionNotice 'No servers are available to test.'; return }
    Start-Action $Title {
        param($q, $l)
        $best = Find-WarpBestEndpoint -Endpoints $l -Queue $q
        if ($best) { $best } else { $false }
    } @(, $list) -Resume -StopMode Restore -HomeText 'Testing servers' -Done {
        param($winner)
        if ($winner) { Show-ActionNotice ("Connected to " + (Format-WarpServer $winner) + '. See Servers for results.') }
        else {
            if ($script:ActionState.WasPaused) { Set-WarpPause; $Settings.gaming = $script:ActionState.WasGaming; Save-Settings }
            Show-ActionNotice 'No server passed final verification. See Servers for results.'
        }
    }
}

function Start-Connect([string]$Title = 'Connect') {
    if ($script:Busy) { return }
    # Connect on the current server. If it carries no traffic within 25 s, try the next best servers (up to 6).
    $list = @(Get-WarpSortedEndpoints -RepoRoot $Root | Select-Object -First 6 | ForEach-Object { $_.Endpoint })
    Start-Action $Title {
        param($q, $l)
        # Start-Action holds watchdog.run while both processes share this file.
        $state = Get-WarpWatchdogState
        Reset-WarpBackoff $state
        Write-WarpJson (Join-Path (Get-WarpPanelDataDir) 'watchdog.json') $state
        $current = Get-WarpCurrentServer
        $mode = (Get-WarpConfig).Mode
        try {
            Invoke-WarpCliChecked -Arguments @('connect') -Queue $q | Out-Null
            if (-not (Test-WarpTunnelMode $mode)) { return }
            $w = Wait-WarpConnected -TimeoutSec 25
        } catch {
            if (-not (Test-WarpTunnelMode $mode)) { throw }
            $w = @{ Ok=$false; Reason=$_.Exception.Message }
        }
        Save-WarpAttempt $current $w $q
        if ($w.Ok) { Write-PanelLog -Queue $q -Message "OK: warp=$($w.Trace.Warp) colo=$($w.Trace.Colo) loc=$($w.Trace.Loc)"; return }
        if (-not $l.Count) { throw "Current server failed ($($w.Reason))." }
        Write-PanelLog -Queue $q -Message "Current server failed ($($w.Reason)). Trying the next best servers - click Stop to give up."
        # Skip the route that just failed. Short waits keep a manual Connect under about 2 minutes.
        $others = @($l | Where-Object { $_ -ne $current })
        if (-not $others.Count) { throw "Current server failed ($($w.Reason))." }
        if (-not (Connect-WarpFailover -Endpoints $others -Queue $q -TimeoutSec 20 -NoRetry)) { throw 'No server connected.' }
    } @(, $list) -Resume -HomeText 'Connecting' -HomeSub 'Click Stop to cancel.'
}

function Start-Disconnect([string]$Title = 'Disconnect', [switch]$Gaming) {
    if ($script:Busy) { return }
    Set-WarpPause
    $Settings.gaming = [bool]$Gaming; Save-Settings
    $txt = if ($Gaming) { 'Pausing for gaming' } else { 'Disconnecting' }
    Start-Action $Title { param($q) Invoke-WarpCliChecked -Arguments @('disconnect') -Queue $q | Out-Null } -HomeText $txt -HomeSub 'Please wait...' -StopMode None
}

function Start-SpeedTest {
    # Measures WITH WARP (if it is connected), then turns WARP off for ~20 s to measure the line WITHOUT WARP,
    # then reconnects. Same method as the server test: 4 parallel streams for 6 s each way + 10 pings.
    if ($script:Busy) { return }
    $viaWarp = $script:LastState -eq 'Connected' -and (Test-WarpTunnelMode $script:Config.Mode)
    if ($viaWarp) {
        $ans = Confirm-Panel -Title 'Test speed' -Text "This measures your speed through WARP, then turns WARP off for about 20 seconds to measure your line without WARP, then connects again.`n`nContinue?"
        if ($ans -ne 'Yes') { return }
    }
    Start-Action 'Speed test: with and without WARP' {
        param($q, $viaWarp)
        $res = [ordered]@{ Warp = $null; Direct = $null }
        if ($viaWarp) {
            $tr = Get-WarpTrace -TimeoutSec 5
            if ($tr.Ok) {
                $null = Get-WebLatencyMs
                $p = Measure-WarpPingLoss -Count 10
                $res.Warp = [pscustomobject]@{ Mbps = (Measure-WarpSpeed); UpMbps = (Measure-WarpUpload); PingMs = $p.PingMs; LossPct = $p.LossPct; Colo = $tr.Colo }
                Write-PanelLog -Queue $q -Message ('With WARP ({0}): down {1} / up {2} Mbps, ping {3} ms, loss {4}%.' -f $tr.Colo, $res.Warp.Mbps, $res.Warp.UpMbps, $p.PingMs, $p.LossPct)
            } else { Write-PanelLog -Queue $q -Message 'Cloudflare did not confirm WARP traffic, so only the line without WARP is measured.' }
            Invoke-WarpCliChecked -Arguments @('disconnect') -Queue $q | Out-Null
        }
        $res.Direct = Measure-WarpDirect -Queue $q
        Save-WarpEndpointResults -Results @() -Direct $res.Direct
        if ($viaWarp) {
            Invoke-WarpCliChecked -Arguments @('connect') -Queue $q | Out-Null
            $w = Wait-WarpConnected -TimeoutSec 40
            if (-not $w.Ok) {
                Invoke-WarpCliChecked -Arguments @('disconnect') -Queue $q | Out-Null
                Start-Sleep -Milliseconds 750
                Invoke-WarpCliChecked -Arguments @('connect') -Queue $q | Out-Null
                $w = Wait-WarpConnected -TimeoutSec 30
            }
            if (-not $w.Ok) { throw "WARP did not reconnect after the test ($($w.Reason))." }
            Write-PanelLog -Queue $q -Message "WARP is back on via $($w.Trace.Colo)."
        }
        [pscustomobject]$res
    } @($viaWarp) -StopMode Restore -HomeText 'Speed test' -Done {
        param($r)
        if (-not $r) { return }
        Save-SpeedResult $r
        $msg = @()
        if ($r.Warp) { $msg += "With WARP: $(Format-Pair $r.Warp.Mbps $r.Warp.UpMbps), $($r.Warp.PingMs) ms" }
        if ($r.Direct) { $msg += "Without WARP: $(Format-Pair $r.Direct.Mbps $r.Direct.UpMbps), $($r.Direct.PingMs) ms" }
        Show-ActionNotice ($msg -join '   |   ')
    }
}

function Confirm-TunnelMode {
    if (Test-WarpTunnelMode $script:Config.Mode) { return $true }
    Show-ActionNotice 'This action needs a WARP tunnel mode. You can change the mode in Settings.'
    return $false
}

function Start-SelectServer([string]$Endpoint, [string]$Title) {
    if (-not $Endpoint -or $script:Busy -or -not (Confirm-TunnelMode)) { return }
    Start-Action $Title {
        param($q, $e)
        if (-not (Test-WarpTunnelMode (Get-WarpConfig).Mode)) { throw 'The client is no longer in a WARP tunnel mode.' }
        try { $result = Set-WarpPakistanFix -Endpoint $e -Queue $q -TimeoutSec 30 }
        catch { Save-WarpAttempt $e $null $q; throw }
        Save-WarpAttempt $e $result $q
        if (-not $result.Ok) { throw $result.Reason }
    } @($Endpoint) -Resume -HomeText 'Connecting' -HomeSub "$(Format-WarpServer $Endpoint). Click Stop to cancel."
}

function Start-NextServer {
    # Switches to the server after the current one (fastest first, known-failed ones skipped) and connects.
    $rows = @($script:ServerRows | Where-Object { $_.Ok -or -not $_.Tested })
    if (-not $rows.Count) { $rows = @($script:ServerRows) }
    if (-not $rows.Count) { Add-Log 'No servers in endpoints.json.'; return }
    $ids = @($rows | ForEach-Object { $_.Endpoint })
    $i = [array]::IndexOf($ids, [string]$script:CurrentServer)
    $next = $ids[($i + 1) % $ids.Count]
    Start-SelectServer $next "Next server: $(Format-WarpServer $next)"
}

function Invoke-Main {
    switch ([string]$ui.BtnMain.Content) {
        'Connect' { Start-Connect }
        'Stop' { Stop-CurrentAction }
        'Cancel' { Stop-CurrentAction }
        'Please wait' { }
        default { Start-Disconnect }
    }
}

function Invoke-Game { if ($Settings.gaming -and (Test-WarpPause)) { Start-Connect 'Resume WARP after gaming' } else { Start-Disconnect 'Pause for gaming' -Gaming } }

function Confirm-Panel([string]$Text, [string]$Title) {
    # Yes/No box. The GUI test sets WARPPANEL_AUTOYES=1 so it can run without a person.
    if ($env:WARPPANEL_AUTOYES -eq '1') { return 'Yes' }
    return [string][System.Windows.MessageBox]::Show($Text, $Title, 'YesNo')
}

function Invoke-Fix {
    Show-Window
    if ($script:Busy -or -not (Confirm-TunnelMode)) { return }
    $routes = @(Get-WarpSortedEndpoints -RepoRoot $Root | Select-Object -First 6 -ExpandProperty Endpoint)
    if (-not $routes.Count) { Show-ActionNotice 'No servers are available.'; return }
    Start-Action 'Repair now' {
        param($q,$list)
        $route = Connect-WarpFailover -Endpoints $list -TimeoutSec 20 -NoRetry -Queue $q
        if (-not $route) { throw 'No server connected.' }
        $route
    } @(, $routes) -StopMode Restore -Resume -HomeText 'Repairing' -Done {
        param($route)
        Show-ActionNotice ('Connected to ' + (Format-WarpServer $route) + '.')
    }
}

function Install-Watchdog {
    $action = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument $WatchdogArgs
    $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 1)
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
    $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($existing) {
        if (-not (Test-OwnWatchdog $existing)) { throw 'Another installation owns the Windows task.' }
        Set-ScheduledTask -TaskName $TaskName -Settings $settings -ErrorAction Stop | Out-Null
        Enable-ScheduledTask -TaskName $TaskName -ErrorAction Stop | Out-Null
        return
    }
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Description 'WARP Panel auto-fix' -ErrorAction Stop | Out-Null
}

function Sync-ExpertCombos {
    param($Config, $Family)
    $cfg = $Config
    $script:Sync = $true
    $http = Get-WarpHttpOption $cfg.MasqueHttp
    $ui.HttpCombo.IsEnabled = -not $script:Busy -and $cfg.Protocol -eq 'MASQUE'
    $mode = try { Get-WarpModeOption $cfg.Mode } catch { '' }
    foreach ($pair in @(@($ui.ProtoCombo, $cfg.Protocol), @($ui.ModeCombo, $mode), @($ui.HttpCombo, $http))) {
        $new = $pair[0].Items | Where-Object Content -eq $pair[1] | Select-Object -First 1
        if ($pair[0].SelectedItem -ne $new) { $pair[0].SelectedItem = $new }
    }
    if ($Family) {
        foreach ($it in $ui.FamilyCombo.Items) { if ($it.Tag -eq $Family) { $ui.FamilyCombo.SelectedItem = $it } }
    }
    $script:Sync = $false
}

# ---------- timer ----------
$Timer = New-Object System.Windows.Threading.DispatcherTimer
$Timer.Interval = [TimeSpan]::FromMilliseconds(250)
$script:Tick = 0
$Timer.Add_Tick({
    $line = $null
    while ($Queue.TryDequeue([ref]$line)) {
        if ($ui.LogBox.Text.Length -gt 64000) { $ui.LogBox.Text = $ui.LogBox.Text.Substring(32000) }
        $ui.LogBox.AppendText($line + "`r`n"); $ui.LogBox.ScrollToEnd()
        if ($ui.Overlay.Visibility -eq 'Visible' -and $line -match 'Best:|Trying|Connected on|Without WARP|With WARP|Measuring') { $ui.OverlayLine.Text = ($line -replace '^\d{2}:\d{2}:\d{2}\s+', '') }
        if ($script:Busy -and $line -match '\[(\d+)/(\d+)\]\s+Connecting to (.*)') {
            $ui.TestProgress.IsIndeterminate = $false
            $ui.TestProgress.Maximum = [double]$Matches[2]
            $ui.TestProgress.Value = [double]$Matches[1] - 1
            $ui.OverlayLine.Text = "$($Matches[1]) of $($Matches[2])  |  $($Matches[3])"
        } elseif ($script:Busy -and $line -match '\[(\d+)/(\d+)\]\s+\S+:\d+\s') {
            $ui.TestProgress.Value = [double]$Matches[1]
        }
    }
    foreach ($j in @($Jobs)) {
        if ($j.Handle.IsCompleted) {
            $out = $null
            try { $out = $j.PS.EndInvoke($j.Handle) } catch { if (-not $j.Stopped) { Add-Log ('Error: ' + $_.Exception.InnerException.Message) } }
            foreach ($e in $j.PS.Streams.Error) { Add-Log ('Error: ' + $e) }
            $j.PS.Dispose(); $Jobs.Remove($j)
            $val = if ($out -and $out.Count) { $out[$out.Count - 1] } else { $null }
            try { & $j.OnDone $val } catch { Add-Log ('UI error: ' + $_) }
        }
    }
    $script:Tick++
    if ($script:Tick % 4 -eq 0) { Update-LiveSpeed }          # every second
    if ($script:Tick % 20 -eq 0 -and -not $script:Busy) {   # every 5 s
        Update-Status
        # Notify when the background auto-fix did something
        if (Test-Path $WdLog) {
            $len = (Get-Item $WdLog).Length
            if ($len -lt $script:WdLogSize) { $script:WdLogSize = 0 }
            if ($len -gt $script:WdLogSize) {
                $new = $null
                try {
                    $fs = [IO.File]::Open($WdLog, 'Open', 'Read', 'ReadWrite')
                    try {
                        [void]$fs.Seek($script:WdLogSize, 'Begin')
                        $reader = New-Object IO.StreamReader $fs
                        try { $new = $reader.ReadToEnd() } finally { $reader.Dispose() }
                    } finally { $fs.Dispose() }
                } catch [IO.IOException] { return }
                $script:WdLogSize = $len
                foreach ($l in ($new -split "`r?`n")) {
                    if ($l -match 'Connected on (\S+)') { Notify 'WARP fixed itself' ("Connected through {0}." -f $Matches[1]); Add-Log ('auto-fix: ' + $l) }
                    elseif ($l -match 'Reconnected') { Notify 'WARP reconnected' 'WARP dropped and is back on.'; Add-Log ('auto-fix: ' + $l) }
                    elseif ($l -match 'All routes failed') { Notify 'WARP is not working' 'All servers failed. Auto-fix will try again later.'; Add-Log ('auto-fix: ' + $l) }
                }
            }
        }
    }
    if ($script:Tick % 240 -eq 0 -and -not $script:Busy) {   # every minute
        Update-Footer
        if (Test-DailyDue) {
            $Settings.dailyAttempt = (Get-Date).ToString('o')
            Save-Settings
            Start-FullTest 'Daily server test'
        }
    }
})

# ---------- Home events ----------
$ui.BtnMain.Add_Click({ Invoke-Main })
$ui.LinkGame.Add_Click({ Invoke-Game })
$ui.LinkFix.Add_Click({ Invoke-Fix })
$ui.LinkSpeed.Add_Click({ Start-SpeedTest })
$ui.LinkNext.Add_Click({ Start-NextServer })
$ui.BtnStopTest.Add_Click({ Stop-CurrentAction })
$ui.LinkCopy.Add_Click({
    $t = @(
        ('WARP Panel details - {0}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm')),
        "State: $($ui.HomeState.Text)",
        "Server: $($ui.DetServer.Text)",
        "Sites see: $($ui.DetIp.Text)",
        "Tunnel estimate: $($ui.DetPing.Text)",
        "Speed now: $($ui.DetLive.Text)",
        "This session: $($ui.DetSession.Text)",
        "Speed test: $($ui.DetSpeed.Text)"
    ) -join "`r`n"
    if (Copy-PanelText $t) { Add-Log 'Details copied.' }
})
$ui.BtnSettings.Add_Click({ Show-Page 'Settings' })
$ui.BtnServers.Add_Click({ Show-Page 'Servers' })
$ui.BtnBack.Add_Click({ Show-Page 'Home' })
$ui.BtnDismissNotice.Add_Click({ $ui.ActionNotice.Visibility = 'Collapsed' })
$ui.BtnDismissWelcome.Add_Click({
    $Settings.firstRunDone = $true
    Save-Settings
    $ui.WelcomeCard.Visibility = 'Collapsed'
})
$ui.BtnSetup.Add_Click({
    if ($script:ClientPhase -eq 'Install') { Start-Process 'https://1.1.1.1/'; return }
    if ($script:ClientPhase -ne 'Register' -or $script:Busy) { return }
    $answer = Confirm-Panel -Title 'Register this device' -Text "Register a free WARP device? This means you accept Cloudflare's terms.`n`nhttps://www.cloudflare.com/application/terms/"
    if ($answer -eq 'Yes') {
        Start-Action 'Register device' {
            param($q)
            $r = Register-Warp -Queue $q
            if ($r.ExitCode -ne 0) { throw $r.Output }
        } -StopMode None
    }
})

# ---------- Servers and Settings events ----------
$ui.ServerGrid.Add_SelectionChanged({ Update-ActionControls })
$ui.BtnUseServer.Add_Click({
    $ep = $ui.ServerGrid.SelectedItem.Endpoint
    if ($ep) { Start-SelectServer $ep "Use server $(Format-WarpServer $ep)" }
})
$ui.LinkRetest.Add_Click({
    $ans = Confirm-Panel -Title 'Re-test servers' -Text 'This tests every server (download, upload, ping, loss). This can interrupt your connection for several minutes. You can stop it. Continue?'
    if ($ans -eq 'Yes') { Start-FullTest 'Re-test all servers' }
})
$ui.FamilyCombo.Add_SelectionChanged({
    if ($script:Sync -or -not $ui.FamilyCombo.SelectedItem) { return }
    $m = [string]$ui.FamilyCombo.SelectedItem.Tag
    Start-Action "Family DNS filter: $m" { param($q, $m) [void](Set-WarpFamilies -Mode $m -Queue $q) } @($m) -StopMode None
})
$ExpertChanged = {
    if ($script:Sync) { return }
    $control = $this
    if (-not $control.SelectedItem) { return }
    $value = [string]$control.SelectedItem.Content
    $arguments = switch ($control.Name) {
        ProtoCombo { @('tunnel','protocol','set',$value) }
        HttpCombo  { @('tunnel','masque-options','set',$value) }
        ModeCombo  { @('mode',$value) }
    }
    Start-Action "Expert settings: $value" {
        param($q, $a)
        Invoke-WarpCliChecked -Arguments $a -Queue $q | Out-Null
    } @(, $arguments) -RestoreMode:($control.Name -eq 'ModeCombo')
}
$ui.ProtoCombo.Add_SelectionChanged($ExpertChanged)
$ui.HttpCombo.Add_SelectionChanged($ExpertChanged)
$ui.ModeCombo.Add_SelectionChanged($ExpertChanged)
$ui.BtnReset.Add_Click({
    $ep = if ($script:BestEndpoint) { $script:BestEndpoint } elseif ($script:ServerRows.Count) { $script:ServerRows[0].Endpoint }
    if ($ep) { Start-SelectServer $ep "Use recommended server: $(Format-WarpServer $ep)" }
})
$ui.BtnRun.Add_Click({
    $t = $ui.CmdBox.Text.Trim() -replace '^warp-cli(\.exe)?\s*', ''
    if (-not $t) { Add-Log 'Type warp-cli arguments first, e.g.: tunnel stats'; return }
    $argsList = @([regex]::Matches($t, '"[^"]*"|\S+') | ForEach-Object { $_.Value.Trim('"') })
    Start-Action "warp-cli $t" { param($q, $a) [void](Invoke-WarpCliChecked -Arguments $a -Queue $q) } @(, $argsList) -StopMode None
})
$ui.CmdBox.Add_KeyDown({ if ($_.Key -eq 'Return') { $ui.BtnRun.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Button]::ClickEvent))) } })
$ui.BtnCopy.Add_Click({ if (Copy-PanelText $ui.LogBox.Text) { Add-Log 'Log copied.' } })

# ---------- checkboxes ----------
$StartCmd = 'wscript.exe "{0}"' -f (Join-Path $Root 'start-minimized.vbs')
$WatchdogArgs = '"{0}"' -f (Join-Path $Root 'watchdog-hidden.vbs')
if ($env:WARP_PANEL_DATA_DIR) {
    $profileArgument = ' "{0}"' -f ((Get-WarpPanelDataDir).TrimEnd('\'))
    $WatchdogArgs += $profileArgument
    $StartCmd += $profileArgument
}
$script:Sync = $true
$ui.WatchdogBox.IsChecked = [bool](Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)
$ui.RetestBox.IsChecked = [bool]$Settings.autoRetest
$ui.StartupBox.IsChecked = [bool](Get-ItemProperty $RunKey -Name 'WarpPanel' -ErrorAction SilentlyContinue)
$ui.ConnectOnStartBox.IsChecked = [bool]$Settings.connectOnStart
$script:Sync = $false
$ui.WatchdogBox.Add_Checked({
    if ($script:Sync) { return }
    try { Install-Watchdog; Add-Log "Auto-fix ON (task '$TaskName', every minute). Log: $WdLog" }
    catch { Add-Log ('Could not create the task: ' + $_.Exception.Message); $script:Sync = $true; $ui.WatchdogBox.IsChecked = $false; $script:Sync = $false }
    Update-Footer
})
$ui.WatchdogBox.Add_Unchecked({
    if ($script:Sync) { return }
    try {
        $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        if ($existing -and -not (Test-OwnWatchdog $existing)) { throw 'Another installation owns the Windows task.' }
        if ($existing) { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop }
        Add-Log 'Auto-fix OFF.'
    } catch { Add-Log ('Could not remove the task: ' + $_.Exception.Message) }
    Update-Footer
})
$ui.RetestBox.Add_Click({ $Settings.autoRetest = [bool]$ui.RetestBox.IsChecked; Save-Settings })
$ui.BtnTakeOver.Add_Click({ Invoke-TakeOver })
$ui.ConnectOnStartBox.Add_Click({
    $Settings.connectOnStart = [bool]$ui.ConnectOnStartBox.IsChecked; Save-Settings
    Add-Log $(if ($Settings.connectOnStart) { 'WARP connects when the panel opens.' } else { 'WARP connects only when you click Connect.' })
})
$ui.StartupBox.Add_Click({
    try {
        $saved = (Get-ItemProperty $RunKey -Name 'WarpPanel' -ErrorAction SilentlyContinue).WarpPanel
        if ($saved -and $saved -ne $StartCmd) { throw 'Another installation owns the startup entry.' }
        if ($ui.StartupBox.IsChecked) { Set-ItemProperty $RunKey -Name 'WarpPanel' -Value $StartCmd -ErrorAction Stop; Add-Log 'Starts with Windows (in the tray).' }
        elseif ($saved) { Remove-ItemProperty $RunKey -Name 'WarpPanel' -ErrorAction Stop; Add-Log 'No longer starts with Windows.' }
    } catch { Add-Log ('Could not change startup: ' + $_.Exception.Message) }
    Update-Footer
})

# ---------- tray events ----------
$Tray.Add_MouseClick({ if ($_.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Show-Window } })
$MiOpen.Add_Click({ Show-Window })
$MiServers.Add_Click({ Show-Window; Show-Page 'Servers' })
$MiToggle.Add_Click({ Invoke-Main })
$MiGame.Add_Click({ Invoke-Game })
$MiFix.Add_Click({ Invoke-Fix })
$MiQuit.Add_Click({
    if ($script:Busy) { $script:QuitPending = $true; Stop-CurrentAction; return }
    $script:Quitting = $true; $Window.Close()
})

# Closing the window = hide to tray. Quit from the tray menu exits.
$Window.Add_Closing({
    if (-not $script:Quitting) {
        $_.Cancel = $true
        $Window.Hide()
        if (-not $Settings.trayHintShown) { Notify 'WARP Panel is still running' 'It keeps watching WARP from the tray. Right-click the icon to quit.'; $Settings.trayHintShown = $true; Save-Settings }
    }
})
$Window.Add_Closed({ $Timer.Stop(); $Tray.Visible = $false; $Tray.Dispose(); $Pool.Close(); $App.Shutdown() })

# ---------- start-up flow ----------
function Test-DailyDue {
    if (-not $script:ClientReady -or $script:LastState -ne 'Connected' -or -not (Test-WarpTunnelMode $script:Config.Mode)) { return $false }
    if ($Settings.dailyAttempt) {
        try { if (((Get-Date) - [datetime]$Settings.dailyAttempt).TotalHours -lt 24) { return $false } } catch { }
    }
    Test-WarpDailyDue -Enabled $Settings.autoRetest -LegacyBaseline $Settings.dailyBaseline -MinHours 18 -NightOnly
}

function Update-WatchdogLimit {
    try {
        $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        if ($task -and (Test-OwnWatchdog $task) -and $task.Settings.ExecutionTimeLimit -ne 'PT10M') {
            $task.Settings.ExecutionTimeLimit = 'PT10M'
            Set-ScheduledTask -TaskName $TaskName -Settings $task.Settings -ErrorAction Stop | Out-Null
            Add-Log 'Auto-fix time limit updated to 10 minutes.'
        }
    } catch { Add-Log ('Could not update Auto-fix time limit: ' + $_.Exception.Message) }
}

function Start-Up {
    Update-WatchdogLimit
    if (-not $Settings.firstRunDone) { $ui.WelcomeCard.Visibility = 'Visible' }
    $savedResults = Get-WarpEndpointResults
    if ($savedResults -and $savedResults.tested -and -not $savedResults.PSObject.Properties['fullTested'] -and -not $Settings.dailyBaseline) {
        $Settings.dailyBaseline = (Get-Date).ToString('o')
        Save-Settings
        Add-Log 'Imported v4 results. The first daily test waits at least 24 hours.'
    }
    $script:StartupConnect = $Settings.connectOnStart
    Update-Status -WithTrace
}

Show-SpeedText
Update-ServerList
Update-Footer
Show-Page 'Home'
Update-ActionControls
Add-Log "WARP Panel $AppVersion started from $Root."
$Timer.Start()

$App = New-Object System.Windows.Application
$App.ShutdownMode = 'OnExplicitShutdown'
if (-not $Minimized) { $Window.Show() }
$Window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::ApplicationIdle, [action]{ Start-Up }) | Out-Null
[void]$App.Run()
} finally {
    $script:Mutex.ReleaseMutex()
    $script:Mutex.Dispose()
}
