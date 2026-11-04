# WarpPanel.ps1 - small Windows GUI for the official Cloudflare WARP client.
# Home     : layout of the Cloudflare One Client home (ring, state, one button) + best server, ping, location, auto-fix.
# Settings : Windows 11 settings-card layout on one page - Connection, Automatic, Expert, Diagnostics.
# Tray     : coloured dot + menu; notifications when auto-fix switches server. Closing the window keeps it in the tray.
# First start on a machine (or when the last test is older than 24 h): tests all endpoints, sorts them by ping,
# applies the Pakistan fix on the best one and connects - by itself.
#
# Usage   : double-click Start-WarpPanel.cmd   (or: powershell -STA -ExecutionPolicy Bypass -File WarpPanel.ps1 [-Minimized])
# Prereq  : Windows 10/11. WARP is installed / registered on first start if missing.

param([switch]$Minimized)

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing

$Root = $PSScriptRoot
$ModulePath = Join-Path $Root 'lib\WarpPanel.psm1'
Import-Module $ModulePath -Force
$TaskName = 'WarpPanel-Watchdog'
$RunKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'

# ---------- one copy only ----------
$script:Mutex = New-Object System.Threading.Mutex($false, 'Local\WarpPanelSingleInstance')
if (-not $script:Mutex.WaitOne(0)) { [System.Windows.MessageBox]::Show('WARP Panel is already running (see the tray icon).', 'WARP Panel') | Out-Null; return }

# ---------- WARP installed? ----------
try { [void](Get-WarpCliPath) }
catch {
    $msg = "Cloudflare WARP is not installed.`n`nInstall the official Cloudflare WARP client now (winget package Cloudflare.Warp)? Windows will ask for admin permission."
    if ([System.Windows.MessageBox]::Show($msg, 'WARP Panel', 'YesNo') -ne 'Yes') { return }
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        [System.Windows.MessageBox]::Show('winget is not available. Install WARP from https://1.1.1.1/ and open WARP Panel again.', 'WARP Panel') | Out-Null
        Start-Process 'https://1.1.1.1/'; return
    }
    Start-Process winget -ArgumentList @('install', '--id', 'Cloudflare.Warp', '--exact', '--silent', '--accept-package-agreements', '--accept-source-agreements') -Wait
    $t0 = Get-Date
    while (((Get-Date) - $t0).TotalSeconds -lt 60) { try { [void](Get-WarpCliPath); break } catch { Start-Sleep 3 } }
    try { [void](Get-WarpCliPath) } catch { [System.Windows.MessageBox]::Show('WARP install did not finish. Install it from https://1.1.1.1/ and open WARP Panel again.', 'WARP Panel') | Out-Null; return }
}

# ---------- WARP registered? ----------
if (-not (Test-WarpRegistered)) {
    $msg = "This device has no WARP registration yet.`n`nRegister a free WARP device now? This means you accept Cloudflare's terms:`nhttps://www.cloudflare.com/application/terms/"
    if ([System.Windows.MessageBox]::Show($msg, 'WARP Panel', 'YesNo') -ne 'Yes') { return }
    $r = Register-Warp
    if (-not (Test-WarpRegistered)) { [System.Windows.MessageBox]::Show("Registration failed:`n" + $r.Output, 'WARP Panel') | Out-Null; return }
}

# ---------- panel settings ----------
$SettingsFile = Join-Path (Get-WarpPanelDataDir) 'settings.json'
$Settings = @{ autoRetest = $true; firstRunDone = $false; gaming = $false; lastSpeed = $null; trayHintShown = $false }
if (Test-Path $SettingsFile) {
    try {
        $j = Get-Content $SettingsFile -Raw | ConvertFrom-Json
        foreach ($k in @($Settings.Keys)) { if ($j.PSObject.Properties[$k]) { $Settings[$k] = $j.$k } }
    } catch { }
}
function Save-Settings { $Settings | ConvertTo-Json | Set-Content $SettingsFile }

[xml]$Xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="WARP Panel" Width="420" Height="680" ResizeMode="CanMinimize"
        WindowStartupLocation="CenterScreen" FontFamily="Segoe UI" FontSize="13" Background="#FAFAFA">
  <Window.Resources>
    <Style TargetType="Button">
      <Setter Property="Padding" Value="12,4"/><Setter Property="MinHeight" Value="28"/>
    </Style>
    <Style x:Key="Icon" TargetType="Button">
      <Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="16"/><Setter Property="Width" Value="34"/>
      <Setter Property="Height" Value="30"/><Setter Property="Background" Value="Transparent"/><Setter Property="BorderThickness" Value="0"/><Setter Property="Cursor" Value="Hand"/>
    </Style>
    <Style x:Key="Link" TargetType="Button">
      <Setter Property="Background" Value="Transparent"/><Setter Property="BorderThickness" Value="0"/><Setter Property="Foreground" Value="#0067C0"/>
      <Setter Property="Padding" Value="0"/><Setter Property="MinHeight" Value="0"/><Setter Property="Cursor" Value="Hand"/>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="#FFFFFF"/><Setter Property="BorderBrush" Value="#E5E5E5"/><Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="6"/><Setter Property="Padding" Value="10,6"/><Setter Property="Margin" Value="0,0,0,4"/>
    </Style>
    <Style x:Key="CardIcon" TargetType="TextBlock">
      <Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="16"/><Setter Property="Width" Value="28"/>
      <Setter Property="VerticalAlignment" Value="Center"/><Setter Property="Foreground" Value="#444444"/>
    </Style>
    <Style x:Key="CardTitle" TargetType="TextBlock"><Setter Property="FontSize" Value="13"/></Style>
    <Style x:Key="CardDesc" TargetType="TextBlock"><Setter Property="FontSize" Value="11"/><Setter Property="Foreground" Value="#666666"/><Setter Property="TextTrimming" Value="CharacterEllipsis"/></Style>
    <Style x:Key="Group" TargetType="TextBlock"><Setter Property="FontSize" Value="12"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Margin" Value="2,8,0,4"/></Style>
    <Style x:Key="Info" TargetType="TextBlock"><Setter Property="FontSize" Value="12"/><Setter Property="Foreground" Value="#555555"/></Style>
  </Window.Resources>
  <Grid>
    <!-- ================= HOME (Cloudflare One Client pattern) ================= -->
    <DockPanel x:Name="HomeView">
      <Border DockPanel.Dock="Top" BorderBrush="#E5E5E5" BorderThickness="0,0,0,1" Padding="14,6,8,6">
        <DockPanel>
          <Button x:Name="BtnSettings" Style="{StaticResource Icon}" Content="&#xE713;" DockPanel.Dock="Right" ToolTip="Settings"/>
          <TextBlock Text="WARP Panel" FontWeight="SemiBold" VerticalAlignment="Center"/>
        </DockPanel>
      </Border>
      <StackPanel VerticalAlignment="Center" Margin="28,0,28,0">
        <Border x:Name="Ring" Width="160" Height="160" CornerRadius="80" BorderThickness="7" BorderBrush="#BBBBBB" Background="White" HorizontalAlignment="Center">
          <TextBlock x:Name="RingIcon" Text="&#xEA18;" FontFamily="Segoe MDL2 Assets" FontSize="60" Foreground="#BBBBBB" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <TextBlock x:Name="HomeState" Text="Reading..." FontSize="28" FontWeight="SemiBold" HorizontalAlignment="Center" Margin="0,20,0,0"/>
        <TextBlock x:Name="HomeSub" Text=" " Foreground="#555555" FontSize="14" HorizontalAlignment="Center" TextAlignment="Center" TextWrapping="Wrap" Margin="0,4,0,20"/>
        <Button x:Name="BtnMain" Content="Connect" Width="170" Height="36" FontSize="14" HorizontalAlignment="Center"/>
        <Border BorderBrush="#E5E5E5" BorderThickness="0,1,0,0" Margin="0,26,0,0" Padding="0,12,0,0">
          <StackPanel>
            <DockPanel Margin="0,0,0,6">
              <TextBlock x:Name="InfoPing" Style="{StaticResource Info}" DockPanel.Dock="Right"/>
              <TextBlock x:Name="InfoServer" Style="{StaticResource Info}"/>
            </DockPanel>
            <DockPanel Margin="0,0,0,14">
              <TextBlock x:Name="InfoFix" Style="{StaticResource Info}" DockPanel.Dock="Right"/>
              <TextBlock x:Name="InfoLoc" Style="{StaticResource Info}"/>
            </DockPanel>
            <DockPanel>
              <Button x:Name="LinkFix" Style="{StaticResource Link}" Content="Fix my connection" DockPanel.Dock="Right"
                      ToolTip="Tests all servers, picks the lowest ping, applies the Pakistan fix and connects. 1-5 minutes."/>
              <Button x:Name="LinkGame" Style="{StaticResource Link}" Content="Pause for gaming" HorizontalAlignment="Left"
                      ToolTip="Turns WARP off for low ping. Auto-fix leaves it off until you resume."/>
            </DockPanel>
          </StackPanel>
        </Border>
      </StackPanel>
    </DockPanel>

    <!-- ================= SETTINGS (Windows 11 settings-card pattern, one page) ================= -->
    <DockPanel x:Name="SettingsView" Visibility="Collapsed">
      <Border DockPanel.Dock="Top" BorderBrush="#E5E5E5" BorderThickness="0,0,0,1" Padding="6,6,8,6">
        <StackPanel Orientation="Horizontal">
          <Button x:Name="BtnBack" Style="{StaticResource Icon}" Content="&#xE72B;" ToolTip="Back"/>
          <TextBlock Text="Settings" FontWeight="SemiBold" VerticalAlignment="Center" Margin="4,0,0,0"/>
        </StackPanel>
      </Border>
      <DockPanel Margin="14,0,14,12">
        <StackPanel DockPanel.Dock="Top">
          <TextBlock Style="{StaticResource Group}" Text="Connection"/>
          <Border Style="{StaticResource Card}">
            <DockPanel>
              <TextBlock Style="{StaticResource CardIcon}" Text="&#xE774;"/>
              <ComboBox x:Name="ServerCombo" DockPanel.Dock="Right" Width="140" VerticalAlignment="Center"/>
              <StackPanel VerticalAlignment="Center">
                <TextBlock Style="{StaticResource CardTitle}" Text="Server"/>
                <StackPanel Orientation="Horizontal">
                  <TextBlock x:Name="TestedText" Style="{StaticResource CardDesc}" Text="Not tested yet"/>
                  <Button x:Name="LinkRetest" Style="{StaticResource Link}" Content="Re-test" FontSize="11" Margin="6,0,0,0"/>
                </StackPanel>
              </StackPanel>
            </DockPanel>
          </Border>
          <Border Style="{StaticResource Card}">
            <DockPanel>
              <TextBlock Style="{StaticResource CardIcon}" Text="&#xE71C;"/>
              <ComboBox x:Name="FamilyCombo" DockPanel.Dock="Right" Width="140" VerticalAlignment="Center">
                <ComboBoxItem Content="Off" Tag="off"/><ComboBoxItem Content="Malware" Tag="malware"/><ComboBoxItem Content="Malware + adult" Tag="full"/>
              </ComboBox>
              <StackPanel VerticalAlignment="Center"><TextBlock Style="{StaticResource CardTitle}" Text="Content filter"/><TextBlock Style="{StaticResource CardDesc}" Text="1.1.1.1 for Families"/></StackPanel>
            </DockPanel>
          </Border>

          <TextBlock Style="{StaticResource Group}" Text="Automatic"/>
          <Border Style="{StaticResource Card}">
            <DockPanel>
              <TextBlock Style="{StaticResource CardIcon}" Text="&#xE72C;"/>
              <CheckBox x:Name="WatchdogBox" DockPanel.Dock="Right" VerticalAlignment="Center"/>
              <StackPanel VerticalAlignment="Center"><TextBlock Style="{StaticResource CardTitle}" Text="Auto-fix"/><TextBlock Style="{StaticResource CardDesc}" Text="Reconnect and switch server if WARP breaks"/></StackPanel>
            </DockPanel>
          </Border>
          <Border Style="{StaticResource Card}">
            <DockPanel>
              <TextBlock Style="{StaticResource CardIcon}" Text="&#xE787;"/>
              <CheckBox x:Name="RetestBox" DockPanel.Dock="Right" VerticalAlignment="Center"/>
              <StackPanel VerticalAlignment="Center"><TextBlock Style="{StaticResource CardTitle}" Text="Daily server test"/><TextBlock Style="{StaticResource CardDesc}" Text="Re-sort servers by ping every 24 h"/></StackPanel>
            </DockPanel>
          </Border>
          <Border Style="{StaticResource Card}">
            <DockPanel>
              <TextBlock Style="{StaticResource CardIcon}" Text="&#xE7F8;"/>
              <CheckBox x:Name="StartupBox" DockPanel.Dock="Right" VerticalAlignment="Center"/>
              <StackPanel VerticalAlignment="Center"><TextBlock Style="{StaticResource CardTitle}" Text="Start with Windows"/><TextBlock Style="{StaticResource CardDesc}" Text="Runs in the tray"/></StackPanel>
            </DockPanel>
          </Border>

          <StackPanel Orientation="Horizontal">
            <TextBlock Style="{StaticResource Group}" Text="Expert"/>
            <TextBlock Text="  wrong values can stop WARP" FontSize="11" Foreground="#9A6700" Margin="0,8,0,4" VerticalAlignment="Bottom"/>
          </StackPanel>
          <Border Style="{StaticResource Card}">
            <DockPanel>
              <TextBlock Style="{StaticResource CardIcon}" Text="&#xE90F;"/>
              <UniformGrid Columns="3">
                <ComboBox x:Name="ProtoCombo" Margin="0,0,4,0" ToolTip="Tunnel protocol"><ComboBoxItem Content="MASQUE"/><ComboBoxItem Content="WireGuard"/></ComboBox>
                <ComboBox x:Name="HttpCombo" Margin="0,0,4,0" ToolTip="MASQUE transport"><ComboBoxItem Content="h2-only"/><ComboBoxItem Content="h3-only"/><ComboBoxItem Content="h3-with-h2-fallback"/></ComboBox>
                <ComboBox x:Name="ModeCombo" ToolTip="Mode"><ComboBoxItem Content="warp"/><ComboBoxItem Content="warp+doh"/><ComboBoxItem Content="doh"/><ComboBoxItem Content="proxy"/><ComboBoxItem Content="tunnel_only"/></ComboBox>
              </UniformGrid>
            </DockPanel>
          </Border>
          <UniformGrid Columns="2" Margin="0,2,0,0">
            <Button x:Name="BtnSpeed" Content="Speed test" Margin="0,0,3,0"/>
            <Button x:Name="BtnReset" Content="Reset to recommended" Margin="3,0,0,0" ToolTip="MASQUE + HTTP/2 + best server + full tunnel (the Pakistan fix)"/>
          </UniformGrid>

          <TextBlock Style="{StaticResource Group}" Text="Diagnostics"/>
          <DockPanel Margin="0,0,0,4">
            <Button x:Name="BtnCopy" Content="&#xE8C8;" FontFamily="Segoe MDL2 Assets" DockPanel.Dock="Right" Margin="4,0,0,0" Padding="8,4" ToolTip="Copy log"/>
            <Button x:Name="BtnRun" Content="Run" DockPanel.Dock="Right" Margin="4,0,0,0"/>
            <TextBox x:Name="CmdBox" FontFamily="Consolas" VerticalContentAlignment="Center" ToolTip="Any warp-cli arguments, e.g.: tunnel stats"/>
          </DockPanel>
        </StackPanel>
        <TextBox x:Name="LogBox" IsReadOnly="True" FontFamily="Consolas" FontSize="11" TextWrapping="NoWrap"
                 VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto" Background="#F0F0F0" BorderThickness="0"/>
      </DockPanel>
    </DockPanel>

    <!-- ================= TEST OVERLAY ================= -->
    <Border x:Name="Overlay" Background="#E6FAFAFA" Visibility="Collapsed">
      <Border Background="White" BorderBrush="#D0D0D0" BorderThickness="1" CornerRadius="8" Padding="22" Margin="20" VerticalAlignment="Center">
        <StackPanel>
          <TextBlock Text="Please wait - testing your connection" FontSize="17" FontWeight="SemiBold" Margin="0,0,0,8" TextWrapping="Wrap"/>
          <TextBlock TextWrapping="Wrap" Foreground="#555555" Margin="0,0,0,12"
                     Text="Testing every server to find the lowest ping. Your internet will drop on and off for 1-5 minutes. Then the best server is applied and WARP connects by itself."/>
          <ProgressBar IsIndeterminate="True" Height="6" Margin="0,0,0,10"/>
          <TextBlock x:Name="OverlayLine" FontFamily="Consolas" FontSize="11" TextWrapping="Wrap"/>
        </StackPanel>
      </Border>
    </Border>
  </Grid>
</Window>
'@

$Window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $Xaml))
$ui = @{}
$Xaml.SelectNodes('//*[@*[local-name()="Name"]]') | ForEach-Object { $n = $_.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml'); $ui[$n] = $Window.FindName($n) }

# ---------- colours ----------
$BrushConv = New-Object System.Windows.Media.BrushConverter
function To-Brush([string]$c) { $BrushConv.ConvertFromString($c) }
$C = @{ Green = '#1D9E75'; Amber = '#E8A317'; Red = '#D13438'; Gray = '#BBBBBB' }
$Glyph = @{ Shield = [string][char]0xEA18; Game = [string][char]0xE7FC; Sync = [string][char]0xE895; Warn = [string][char]0xE7BA; Off = [string][char]0xE7E8 }
$ColoNames = @{ SIN = 'Singapore'; KHI = 'Karachi'; LHE = 'Lahore'; ISB = 'Islamabad'; DXB = 'Dubai'; FRA = 'Frankfurt'; AMS = 'Amsterdam'; LHR = 'London'; BOM = 'Mumbai'; DEL = 'Delhi'; MCT = 'Muscat'; RUH = 'Riyadh'; JED = 'Jeddah'; DOH = 'Doha'; BAH = 'Bahrain'; HKG = 'Hong Kong'; NRT = 'Tokyo' }
$CountryNames = @{ PK = 'Pakistan'; SA = 'Saudi Arabia'; AE = 'UAE'; GB = 'the UK'; US = 'the US'; IN = 'India'; QA = 'Qatar' }

# ---------- tray icon ----------
function New-DotIcon([string]$hex) {
    $bmp = New-Object System.Drawing.Bitmap 16, 16
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    $g.FillEllipse((New-Object System.Drawing.SolidBrush ([System.Drawing.ColorTranslator]::FromHtml($hex))), 1, 1, 14, 14)
    $g.Dispose()
    [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
}
$TrayIcons = @{ Green = New-DotIcon $C.Green; Amber = New-DotIcon $C.Amber; Red = New-DotIcon $C.Red; Gray = New-DotIcon $C.Gray }
$Tray = New-Object System.Windows.Forms.NotifyIcon
$Tray.Icon = $TrayIcons.Gray
$Tray.Text = 'WARP Panel'
$Tray.Visible = $true
$TrayMenu = New-Object System.Windows.Forms.ContextMenuStrip
$MiStatus = $TrayMenu.Items.Add('Reading...'); $MiStatus.Enabled = $false
[void]$TrayMenu.Items.Add('-')
$MiToggle = $TrayMenu.Items.Add('Connect')
$MiGame = $TrayMenu.Items.Add('Pause for gaming')
$MiFix = $TrayMenu.Items.Add('Fix my connection')
[void]$TrayMenu.Items.Add('-')
$MiOpen = $TrayMenu.Items.Add('Open WARP Panel')
$MiQuit = $TrayMenu.Items.Add('Quit')
$Tray.ContextMenuStrip = $TrayMenu

function Show-Window { $Window.Show(); if ($Window.WindowState -eq 'Minimized') { $Window.WindowState = 'Normal' }; [void]$Window.Activate() }
function Notify([string]$Title, [string]$Text) { $Tray.ShowBalloonTip(6000, $Title, $Text, [System.Windows.Forms.ToolTipIcon]::Info) }

# ---------- background runner (keeps the window responsive) ----------
$Queue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
$iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
$iss.ImportPSModule(@($ModulePath))
$Pool = [runspacefactory]::CreateRunspacePool(1, 3, $iss, $Host)
$Pool.Open()
$Jobs = New-Object System.Collections.ArrayList
$script:Busy = $false
$script:Polling = $false
$script:LastTrace = [datetime]::MinValue
$script:TraceOk = $null
$script:TraceLoc = ''
$script:Quitting = $false
$script:Sync = $false
$script:WdLogSize = 0
$WdLog = Join-Path (Get-WarpPanelDataDir) 'watchdog.log'
if (Test-Path $WdLog) { $script:WdLogSize = (Get-Item $WdLog).Length }

function Add-Log([string]$m) {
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
    $Tray.Icon = $TrayIcons[$Tone]
    $t = "WARP Panel - $State"; if ($t.Length -gt 63) { $t = $t.Substring(0, 63) }
    $Tray.Text = $t
    $MiStatus.Text = $State
}

function Start-Background {
    param([scriptblock]$Work, [object[]]$ArgList = @(), [scriptblock]$OnDone = {})
    $ps = [powershell]::Create()
    $ps.RunspacePool = $Pool
    [void]$ps.AddScript($Work)
    foreach ($a in $ArgList) { [void]$ps.AddArgument($a) }
    [void]$Jobs.Add([pscustomobject]@{ PS = $ps; Handle = $ps.BeginInvoke(); OnDone = $OnDone })
}

function Start-Action {
    # A user action. Only one at a time, so commands never overlap.
    param([string]$Title, [scriptblock]$Work, [object[]]$ArgList = @(), [switch]$Overlay, [string]$HomeText = 'Working', [string]$HomeSub = 'Please wait...', [scriptblock]$Done = {})
    if ($script:Busy) { Add-Log 'Busy - wait for the current action to finish.'; return }
    $script:Busy = $true
    $script:ActionDone = $Done
    Set-Home $HomeText $HomeSub 'Amber' 'Sync' 'Please wait'
    if ($Overlay) { $ui.OverlayLine.Text = ''; $ui.Overlay.Visibility = 'Visible' }
    Add-Log "--- $Title"
    Start-Background -Work $Work -ArgList (@(, $Queue) + $ArgList) -OnDone {
        param($val)
        $script:Busy = $false
        $ui.Overlay.Visibility = 'Collapsed'
        try { & $script:ActionDone $val } catch { Add-Log ('UI error: ' + $_) }
        Update-ServerList; Update-Footer; Update-Status -WithTrace
    }
}

function Update-Status {
    param([switch]$WithTrace)
    if ($script:Polling) { return }
    $script:Polling = $true
    $doTrace = $WithTrace -or (((Get-Date) - $script:LastTrace).TotalSeconds -ge 30)
    Start-Background -ArgList @($doTrace) -Work {
        param($doTrace)
        $r = [ordered]@{ Status = Get-WarpStatus; Config = Get-WarpConfig; Stats = $null; Trace = $null; Paused = (Test-WarpPause) }
        if ($r.Status.State -eq 'Connected') { $r.Stats = Get-WarpTunnelStats }
        if ($doTrace) { $r.Trace = Get-WarpTrace -TimeoutSec 6 }
        [pscustomobject]$r
    } -OnDone {
        param($res)
        $script:Polling = $false
        if (-not $res) { return }
        $s = $res.Status; $conf = $res.Config
        if ($res.Trace) { $script:LastTrace = Get-Date; $script:TraceOk = $res.Trace.Ok; if ($res.Trace.Loc) { $script:TraceLoc = $res.Trace.Loc } }
        $script:CurrentEndpoint = $conf.Endpoint

        # info rows
        $best = $script:BestEndpoint
        $colo = if ($res.Stats -and $res.Stats.Colo) { $res.Stats.Colo } else { '' }
        $coloName = if ($colo -and $ColoNames[$colo]) { $ColoNames[$colo] } elseif ($colo) { $colo } else { '' }
        $which = if ($conf.Endpoint -and $conf.Endpoint -eq $best) { 'Best server' } elseif ($conf.Endpoint) { 'Server #' + (($conf.Endpoint -split ':')[0] -split '\.')[-1] } else { 'Auto server' }
        $ui.InfoServer.Text = [char]0x25CF + ' ' + $(if ($coloName) { "$which - $coloName" } else { $which })
        $ui.InfoPing.Text = if ($s.State -eq 'Connected' -and $res.Stats -and $res.Stats.Latency) { ($res.Stats.Latency -replace 'ms', ' ms') } else { '' }
        $country = if ($script:TraceLoc -and $CountryNames[$script:TraceLoc]) { $CountryNames[$script:TraceLoc] } elseif ($script:TraceLoc) { $script:TraceLoc } else { 'your country' }
        $ui.InfoLoc.Text = [char]0x25CF + " Sites see you in $country"

        if ($script:Busy) { return }
        $gaming = ($Settings.gaming -and $res.Paused)
        $ui.LinkGame.Content = if ($gaming) { 'Resume WARP' } else { 'Pause for gaming' }
        $MiGame.Text = $ui.LinkGame.Content
        switch ($s.State) {
            'Connected' {
                if ($script:TraceOk -eq $false) { Set-Home 'Not working' 'WARP is up but no traffic passes. Auto-fix is on it.' 'Red' 'Warn' 'Disconnect' }
                else { Set-Home 'Connected' 'Your Internet is private.' 'Green' 'Shield' 'Disconnect' }
            }
            'Connecting' { Set-Home 'Connecting' 'Finding the best server...' 'Amber' 'Sync' 'Cancel' }
            'Disconnected' {
                if ($gaming) { Set-Home 'Paused for gaming' 'WARP is off for low ping.' 'Gray' 'Game' 'Connect' }
                else { Set-Home 'Disconnected' 'Your Internet is not private.' 'Gray' 'Off' 'Connect' }
            }
            default { Set-Home 'Not working' $(if ($s.Reason) { "$($s.Reason). Auto-fix is on it." } else { 'Auto-fix is on it.' }) 'Red' 'Warn' 'Disconnect' }
        }
    }
}

# ---------- server list, footer ----------
function Update-ServerList {
    $rows = @(Get-WarpSortedEndpoints -RepoRoot $Root)
    $script:ServerRows = $rows
    $script:BestEndpoint = if ($rows.Count -and $rows[0].Ok) { $rows[0].Endpoint } else { $null }
    $cur = (Get-WarpConfig).Endpoint
    $script:Sync = $true
    $ui.ServerCombo.Items.Clear()
    $sel = -1
    for ($i = 0; $i -lt $rows.Count; $i++) {
        $r = $rows[$i]
        $num = '#' + (($r.Endpoint -split ':')[0] -split '\.')[-1]
        $label = if ($i -eq 0 -and $r.Ok) { 'Best ({0} ms)' -f $r.PingMs } elseif ($r.Ok) { '{0} - {1} ms' -f $num, $r.PingMs } elseif ($r.Tested) { "$num - failed" } else { "$num - not tested" }
        $item = New-Object System.Windows.Controls.ComboBoxItem
        $item.Content = $label; $item.Tag = $r.Endpoint
        [void]$ui.ServerCombo.Items.Add($item)
        if ($r.Endpoint -eq $cur) { $sel = $i }
    }
    $ui.ServerCombo.SelectedIndex = $sel
    $script:Sync = $false
    $age = Get-WarpResultsAgeHours
    $ok = @($rows | Where-Object Ok).Count
    $ui.TestedText.Text = if ($null -eq $age) { 'Not tested yet' } else {
        $t = [datetime](Get-WarpEndpointResults).tested
        $when = if ($t.Date -eq (Get-Date).Date) { $t.ToString('HH:mm') } else { $t.ToString('dd MMM') }
        "Tested $when - $ok/$($rows.Count) OK"
    }
}

function Update-Footer {
    $wd = [bool](Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)
    $ui.InfoFix.Text = if ($wd) { 'Auto-fix on' } else { 'Auto-fix off' }
}

# ---------- actions ----------
function Start-FullTest([string]$Title) {
    Set-WarpPause -Clear
    $Settings.gaming = $false; Save-Settings
    $list = @(Get-WarpEndpointList -RepoRoot $Root)
    Start-Action $Title {
        param($q, $l)
        $best = Find-WarpBestEndpoint -Endpoints $l -Queue $q
        $mbps = $null
        if ($best) { $mbps = Measure-WarpSpeed; Write-PanelLog -Queue $q -Message ("Speed: {0} Mbps" -f $mbps) }
        $mbps
    } @(, $list) -Overlay -HomeText 'Testing servers' -HomeSub 'This takes 1-5 minutes.' -Done { param($mbps) if ($mbps) { $Settings.lastSpeed = $mbps; Save-Settings; $ui.BtnSpeed.Content = "Speed: $mbps Mbps" } }
}

function Start-Connect([string]$Title = 'Connect') {
    # Connect on the current server; if it does not carry traffic in 40 s, loop through the others (best ping first).
    Set-WarpPause -Clear
    $Settings.gaming = $false; Save-Settings
    $list = @(Get-WarpSortedEndpoints -RepoRoot $Root | ForEach-Object { $_.Endpoint })
    Start-Action $Title {
        param($q, $l)
        Invoke-WarpCli -Arguments @('connect') -Queue $q | Out-Null
        $w = Wait-WarpConnected -TimeoutSec 40
        if ($w.Ok) { Write-PanelLog -Queue $q -Message "OK: warp=$($w.Trace.Warp) colo=$($w.Trace.Colo) loc=$($w.Trace.Loc)"; return }
        Write-PanelLog -Queue $q -Message "Current server failed ($($w.Reason)). Trying the others, best ping first."
        [void](Connect-WarpFailover -Endpoints $l -After (Get-WarpConfig).Endpoint -Queue $q)
    } @(, $list) -HomeText 'Connecting' -HomeSub 'Finding the best server...'
}

function Start-Disconnect([string]$Title = 'Disconnect', [switch]$Gaming) {
    Set-WarpPause
    $Settings.gaming = [bool]$Gaming; Save-Settings
    $txt = if ($Gaming) { 'Pausing for gaming' } else { 'Disconnecting' }
    Start-Action $Title { param($q) Invoke-WarpCli -Arguments @('disconnect') -Queue $q | Out-Null } -HomeText $txt
}

function Invoke-Main {
    switch ([string]$ui.BtnMain.Content) {
        'Connect' { Start-Connect }
        'Please wait' { }
        default { Start-Disconnect }
    }
}

function Invoke-Game { if ($Settings.gaming -and (Test-WarpPause)) { Start-Connect 'Resume WARP after gaming' } else { Start-Disconnect 'Pause for gaming' -Gaming } }

function Invoke-Fix {
    Show-Window
    $ans = [System.Windows.MessageBox]::Show("This tests all servers, picks the lowest ping, applies the Pakistan fix and connects.`n`nYour internet will drop on and off for 1-5 minutes. Continue?", 'Fix my connection', 'YesNo')
    if ($ans -eq 'Yes') { Start-FullTest 'Fix my connection' }
}

function Install-Watchdog {
    $vbs = Join-Path $Root 'watchdog-hidden.vbs'
    $action = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument ('"{0}"' -f $vbs)
    $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 1)
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Description 'WARP Panel auto-fix' -Force | Out-Null
}

function Sync-ExpertCombos {
    $cfg = Get-WarpConfig
    $script:Sync = $true
    $http = if ($cfg.MasqueHttp -match '^MASQUE \(HTTP/2\)$') { 'h2-only' } elseif ($cfg.MasqueHttp -match 'fallback') { 'h3-with-h2-fallback' } elseif ($cfg.MasqueHttp -match 'HTTP/3') { 'h3-only' } else { '' }
    foreach ($pair in @(@($ui.ProtoCombo, $cfg.Protocol), @($ui.ModeCombo, $cfg.Mode.ToLower()), @($ui.HttpCombo, $http))) {
        $pair[0].SelectedIndex = -1
        foreach ($it in $pair[0].Items) { if ($it.Content -eq $pair[1]) { $pair[0].SelectedItem = $it } }
    }
    $fam = Get-WarpFamilies
    foreach ($it in $ui.FamilyCombo.Items) { if ($it.Tag -eq $fam) { $ui.FamilyCombo.SelectedItem = $it } }
    $script:Sync = $false
}

# ---------- timer ----------
$Timer = New-Object System.Windows.Threading.DispatcherTimer
$Timer.Interval = [TimeSpan]::FromMilliseconds(250)
$script:Tick = 0
$Timer.Add_Tick({
    $line = $null
    while ($Queue.TryDequeue([ref]$line)) {
        $ui.LogBox.AppendText($line + "`r`n"); $ui.LogBox.ScrollToEnd()
        if ($ui.Overlay.Visibility -eq 'Visible' -and $line -match '\[\d+/\d+\]|Best:|Trying|Connected on|OK:|Speed:') { $ui.OverlayLine.Text = $line }
        if ($script:Busy -and $line -match '\[(\d+)/(\d+)\]') { $ui.HomeSub.Text = "Testing server $($Matches[1]) of $($Matches[2])..." }
    }
    foreach ($j in @($Jobs)) {
        if ($j.Handle.IsCompleted) {
            $out = $null
            try { $out = $j.PS.EndInvoke($j.Handle) } catch { Add-Log ('Error: ' + $_.Exception.InnerException.Message) }
            foreach ($e in $j.PS.Streams.Error) { Add-Log ('Error: ' + $e) }
            $j.PS.Dispose(); $Jobs.Remove($j)
            $val = if ($out -and $out.Count) { $out[$out.Count - 1] } else { $null }
            try { & $j.OnDone $val } catch { Add-Log ('UI error: ' + $_) }
        }
    }
    $script:Tick++
    if ($script:Tick % 20 -eq 0 -and -not $script:Busy) {   # every 5 s
        Update-Status
        # Notify when the background auto-fix did something
        if (Test-Path $WdLog) {
            $len = (Get-Item $WdLog).Length
            if ($len -gt $script:WdLogSize) {
                $fs = [System.IO.File]::Open($WdLog, 'Open', 'Read', 'ReadWrite'); [void]$fs.Seek($script:WdLogSize, 'Begin')
                $new = (New-Object System.IO.StreamReader $fs).ReadToEnd(); $fs.Close()
                $script:WdLogSize = $len
                foreach ($l in ($new -split "`r?`n")) {
                    if ($l -match 'Connected on (\S+)') { Notify 'WARP fixed itself' ("Switched to server #{0}. Your Internet is private again." -f (($Matches[1] -split ':')[0] -split '\.')[-1]); Add-Log ('auto-fix: ' + $l) }
                    elseif ($l -match 'Reconnected') { Notify 'WARP reconnected' 'WARP dropped and is back on.'; Add-Log ('auto-fix: ' + $l) }
                    elseif ($l -match 'All endpoints failed') { Notify 'WARP is not working' 'All servers failed. Auto-fix keeps trying every minute.'; Add-Log ('auto-fix: ' + $l) }
                }
            }
        }
    }
    if ($script:Tick % 240 -eq 0 -and -not $script:Busy) {   # every minute
        Update-Footer
        $age = Get-WarpResultsAgeHours
        if ($Settings.autoRetest -and $null -ne $age -and $age -ge 24 -and -not (Test-WarpPause)) { Start-FullTest 'Daily server test (last test is older than 24 hours)' }
    }
})

# ---------- Home events ----------
$ui.BtnMain.Add_Click({ Invoke-Main })
$ui.LinkGame.Add_Click({ Invoke-Game })
$ui.LinkFix.Add_Click({ Invoke-Fix })
$ui.BtnSettings.Add_Click({ $ui.HomeView.Visibility = 'Collapsed'; $ui.SettingsView.Visibility = 'Visible'; Update-ServerList; Sync-ExpertCombos })
$ui.BtnBack.Add_Click({ $ui.SettingsView.Visibility = 'Collapsed'; $ui.HomeView.Visibility = 'Visible' })

# ---------- Settings events ----------
$ui.ServerCombo.Add_SelectionChanged({
    if ($script:Sync -or -not $ui.ServerCombo.SelectedItem) { return }
    $ep = [string]$ui.ServerCombo.SelectedItem.Tag
    if ($ep -eq $script:CurrentEndpoint) { return }
    Set-WarpPause -Clear; $Settings.gaming = $false; Save-Settings
    Start-Action "Use server $ep" { param($q, $e) [void](Set-WarpPakistanFix -Endpoint $e -Queue $q) } @($ep) -HomeText 'Connecting' -HomeSub 'Switching server...'
})
$ui.LinkRetest.Add_Click({
    $ans = [System.Windows.MessageBox]::Show('This tests every server. Your internet will drop on and off for 1-5 minutes. Continue?', 'Re-test servers', 'YesNo')
    if ($ans -eq 'Yes') { Start-FullTest 'Re-test all servers' }
})
$ui.FamilyCombo.Add_SelectionChanged({
    if ($script:Sync -or -not $ui.FamilyCombo.SelectedItem) { return }
    $m = [string]$ui.FamilyCombo.SelectedItem.Tag
    Start-Action "Content filter: $m" { param($q, $m) [void](Set-WarpFamilies -Mode $m -Queue $q) } @($m)
})
$ExpertChanged = {
    if ($script:Sync) { return }
    $p = $ui.ProtoCombo.Text; $h = $ui.HttpCombo.Text; $m = $ui.ModeCombo.Text
    if ($ui.ProtoCombo.SelectedItem) { $p = $ui.ProtoCombo.SelectedItem.Content }
    if ($ui.HttpCombo.SelectedItem) { $h = $ui.HttpCombo.SelectedItem.Content }
    if ($ui.ModeCombo.SelectedItem) { $m = $ui.ModeCombo.SelectedItem.Content }
    if (-not ($p -and $h -and $m)) { return }
    Start-Action "Expert settings: $p / $h / $m" {
        param($q, $p, $h, $m)
        Invoke-WarpCli -Arguments @('tunnel', 'protocol', 'set', $p) -Queue $q | Out-Null
        Invoke-WarpCli -Arguments @('tunnel', 'masque-options', 'set', $h) -Queue $q | Out-Null
        Invoke-WarpCli -Arguments @('mode', $m) -Queue $q | Out-Null
    } @($p, $h, $m)
}
$ui.ProtoCombo.Add_SelectionChanged($ExpertChanged)
$ui.HttpCombo.Add_SelectionChanged($ExpertChanged)
$ui.ModeCombo.Add_SelectionChanged($ExpertChanged)
$ui.BtnSpeed.Add_Click({
    Start-Action 'Speed test (10 MB download)' {
        param($q)
        $v = Measure-WarpSpeed; $ms = Get-WebLatencyMs
        if ($v) { Write-PanelLog -Queue $q -Message ("Download {0} Mbps, web latency {1} ms" -f $v, $ms) } else { Write-PanelLog -Queue $q -Message 'Download failed - is WARP still connecting? Try again when it is Connected.' }
        $v
    } -HomeText 'Speed test' -Done { param($v) if ($v) { $Settings.lastSpeed = $v; Save-Settings; $ui.BtnSpeed.Content = "Speed: $v Mbps" } }
})
$ui.BtnReset.Add_Click({
    $ep = if ($script:BestEndpoint) { $script:BestEndpoint } else { @(Get-WarpEndpointList -RepoRoot $Root)[0] }
    Set-WarpPause -Clear; $Settings.gaming = $false; Save-Settings
    Start-Action "Reset to recommended (MASQUE + HTTP/2 + $ep)" { param($q, $e) [void](Set-WarpPakistanFix -Endpoint $e -Queue $q) } @($ep) -HomeText 'Connecting' -Done { Sync-ExpertCombos }
})
$ui.BtnRun.Add_Click({
    $t = $ui.CmdBox.Text.Trim() -replace '^warp-cli(\.exe)?\s*', ''
    if (-not $t) { Add-Log 'Type warp-cli arguments first, e.g.: tunnel stats'; return }
    $argsList = @([regex]::Matches($t, '"[^"]*"|\S+') | ForEach-Object { $_.Value.Trim('"') })
    Start-Action "warp-cli $t" { param($q, $a) [void](Invoke-WarpCli -Arguments $a -Queue $q) } @(, $argsList)
})
$ui.CmdBox.Add_KeyDown({ if ($_.Key -eq 'Return') { $ui.BtnRun.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Button]::ClickEvent))) } })
$ui.BtnCopy.Add_Click({ [System.Windows.Clipboard]::SetText($ui.LogBox.Text); Add-Log 'Log copied.' })

# ---------- checkboxes ----------
$StartCmd = 'wscript.exe "{0}"' -f (Join-Path $Root 'start-minimized.vbs')
$script:Sync = $true
$ui.WatchdogBox.IsChecked = [bool](Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)
$ui.RetestBox.IsChecked = [bool]$Settings.autoRetest
$ui.StartupBox.IsChecked = [bool](Get-ItemProperty $RunKey -Name 'WarpPanel' -ErrorAction SilentlyContinue)
$script:Sync = $false
$ui.WatchdogBox.Add_Checked({
    if ($script:Sync) { return }
    try { Install-Watchdog; Add-Log "Auto-fix ON (task '$TaskName', every minute). Log: $WdLog" }
    catch { Add-Log ('Could not create the task: ' + $_.Exception.Message); $script:Sync = $true; $ui.WatchdogBox.IsChecked = $false; $script:Sync = $false }
    Update-Footer
})
$ui.WatchdogBox.Add_Unchecked({
    if ($script:Sync) { return }
    try { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false; Add-Log 'Auto-fix OFF.' } catch { Add-Log ('Could not remove the task: ' + $_.Exception.Message) }
    Update-Footer
})
$ui.RetestBox.Add_Click({ $Settings.autoRetest = [bool]$ui.RetestBox.IsChecked; Save-Settings })
$ui.StartupBox.Add_Click({
    if ($ui.StartupBox.IsChecked) { Set-ItemProperty $RunKey -Name 'WarpPanel' -Value $StartCmd; Add-Log 'Starts with Windows (in the tray).' }
    else { Remove-ItemProperty $RunKey -Name 'WarpPanel' -ErrorAction SilentlyContinue; Add-Log 'No longer starts with Windows.' }
})

# ---------- tray events ----------
$Tray.Add_MouseClick({ if ($_.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Show-Window } })
$MiOpen.Add_Click({ Show-Window })
$MiToggle.Add_Click({ Invoke-Main })
$MiGame.Add_Click({ Invoke-Game })
$MiFix.Add_Click({ Invoke-Fix })
$MiQuit.Add_Click({ $script:Quitting = $true; $Window.Close() })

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
function Start-Up {
    if (-not $Settings.firstRunDone) {
        try { Install-Watchdog; $script:Sync = $true; $ui.WatchdogBox.IsChecked = $true; $script:Sync = $false; Add-Log 'Auto-fix turned on (first start).' } catch { Add-Log ('Could not create the auto-fix task: ' + $_.Exception.Message) }
        $Settings.firstRunDone = $true; Save-Settings; Update-Footer
    }
    $age = Get-WarpResultsAgeHours
    if ($null -eq $age) { Add-Log 'First start on this PC - testing all servers.'; Show-Window; Start-FullTest 'First start: test all servers, apply the best, connect'; return }
    if ($age -ge 24 -and $Settings.autoRetest) { Start-FullTest 'Daily server test (last test is older than 24 hours)'; return }
    if (Test-WarpPause) { Add-Log 'WARP is paused. Click Connect to turn it on.'; return }
    if ((Get-WarpStatus).State -ne 'Connected') { Start-Connect 'Start-up: connect' }
}

if ($Settings.lastSpeed) { $ui.BtnSpeed.Content = "Speed: $($Settings.lastSpeed) Mbps" }
Sync-ExpertCombos
Update-ServerList
Update-Footer
Add-Log ('WARP Panel started. warp-cli: ' + (Get-WarpCliPath))
$Timer.Start()
Update-Status -WithTrace

$App = New-Object System.Windows.Application
$App.ShutdownMode = 'OnExplicitShutdown'
if (-not $Minimized) { $Window.Show() }
$Window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::ApplicationIdle, [action]{ Start-Up }) | Out-Null
[void]$App.Run()
