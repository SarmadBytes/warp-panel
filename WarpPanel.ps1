# WarpPanel.ps1 - small Windows GUI for the official Cloudflare WARP client.
# Home     : layout of the Cloudflare One Client home (ring, state, one button) + connection details (server, protocol,
#            city, the IP sites see, ping / loss, live speed, data used, last speed test) + Test speed / Next server /
#            Copy details. While anything runs, the main button (and the tray item) is "Stop".
# Settings : Windows 11 settings-card layout on one page - Connection, Automatic, Expert, Diagnostics.
# Tray     : coloured dot + menu; notifications when auto-fix switches server. Closing the window keeps it in the tray.
# Servers  : endpoints.json - 'wg:ip:port' = WireGuard, 'ip:port' = MASQUE over HTTP/2. The server test tries WireGuard
#            first, checks MASQUE servers quickly with WARP off, really tests only the fastest, and can be stopped.
# First start on a machine: tests the servers, applies the fastest and connects. Later it never connects by itself
# unless "Connect when the panel opens" is on.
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
$Settings = @{ autoRetest = $true; firstRunDone = $false; gaming = $false; lastSpeed = $null; lastSpeedAt = $null; lastSpeedNote = ''; trayHintShown = $false; connectOnStart = $false }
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
    <Style x:Key="DetKey" TargetType="TextBlock"><Setter Property="FontSize" Value="12"/><Setter Property="Foreground" Value="#666666"/><Setter Property="Margin" Value="0,1,10,1"/></Style>
    <Style x:Key="DetVal" TargetType="TextBlock"><Setter Property="FontSize" Value="12"/><Setter Property="Margin" Value="0,1,0,1"/><Setter Property="TextTrimming" Value="CharacterEllipsis"/></Style>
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
      <StackPanel VerticalAlignment="Center" Margin="24,0,24,0">
        <Border x:Name="Ring" Width="128" Height="128" CornerRadius="64" BorderThickness="6" BorderBrush="#BBBBBB" Background="White" HorizontalAlignment="Center">
          <TextBlock x:Name="RingIcon" Text="&#xEA18;" FontFamily="Segoe MDL2 Assets" FontSize="48" Foreground="#BBBBBB" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <TextBlock x:Name="HomeState" Text="Reading..." FontSize="26" FontWeight="SemiBold" HorizontalAlignment="Center" Margin="0,14,0,0"/>
        <TextBlock x:Name="HomeSub" Text=" " Foreground="#555555" FontSize="13" HorizontalAlignment="Center" TextAlignment="Center" TextWrapping="Wrap" Margin="0,2,0,14"/>
        <Button x:Name="BtnMain" Content="Connect" Width="170" Height="36" FontSize="14" HorizontalAlignment="Center"
                ToolTip="Connect / Disconnect. While something runs it is Stop: ends the job and turns WARP off."/>
        <Border Style="{StaticResource Card}" Margin="0,16,0,0" Padding="12,8">
          <Grid>
            <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
            <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
            <TextBlock Grid.Row="0" Style="{StaticResource DetKey}" Text="Server"/>
            <TextBlock Grid.Row="0" Grid.Column="1" x:Name="DetServer" Style="{StaticResource DetVal}" Text="-"/>
            <TextBlock Grid.Row="1" Style="{StaticResource DetKey}" Text="Sites see"/>
            <TextBlock Grid.Row="1" Grid.Column="1" x:Name="DetIp" Style="{StaticResource DetVal}" Text="-"/>
            <TextBlock Grid.Row="2" Style="{StaticResource DetKey}" Text="Ping / loss"/>
            <TextBlock Grid.Row="2" Grid.Column="1" x:Name="DetPing" Style="{StaticResource DetVal}" Text="-"/>
            <TextBlock Grid.Row="3" Style="{StaticResource DetKey}" Text="Speed now"/>
            <TextBlock Grid.Row="3" Grid.Column="1" x:Name="DetLive" Style="{StaticResource DetVal}" Text="-"/>
            <TextBlock Grid.Row="4" Style="{StaticResource DetKey}" Text="This session"/>
            <TextBlock Grid.Row="4" Grid.Column="1" x:Name="DetSession" Style="{StaticResource DetVal}" Text="-"/>
            <TextBlock Grid.Row="5" Style="{StaticResource DetKey}" Text="Speed test"/>
            <TextBlock Grid.Row="5" Grid.Column="1" x:Name="DetSpeed" Style="{StaticResource DetVal}" Text="not run yet"/>
          </Grid>
        </Border>
        <DockPanel Margin="2,6,2,0">
          <Button x:Name="LinkCopy" Style="{StaticResource Link}" Content="Copy details" DockPanel.Dock="Right" ToolTip="Copies the details above."/>
          <StackPanel Orientation="Horizontal">
            <Button x:Name="LinkSpeed" Style="{StaticResource Link}" Content="Test speed" Margin="0,0,16,0" ToolTip="Downloads 10 MB through the current connection."/>
            <Button x:Name="LinkNext" Style="{StaticResource Link}" Content="Next server" ToolTip="Switches to the next server in the list (fastest first) and connects."/>
          </StackPanel>
        </DockPanel>
        <Border BorderBrush="#E5E5E5" BorderThickness="0,1,0,0" Margin="0,14,0,0" Padding="0,10,0,0">
          <DockPanel>
            <TextBlock x:Name="InfoFix" Style="{StaticResource Info}" DockPanel.Dock="Right" Margin="10,0,0,0"/>
            <Button x:Name="LinkFix" Style="{StaticResource Link}" Content="Fix my connection" DockPanel.Dock="Right"
                    ToolTip="Tests every server (download, upload, ping, loss), picks the fastest and connects. About 3-5 minutes. You can stop it."/>
            <Button x:Name="LinkGame" Style="{StaticResource Link}" Content="Pause for gaming" HorizontalAlignment="Left"
                    ToolTip="Turns WARP off for low ping. Auto-fix leaves it off until you resume."/>
          </DockPanel>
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
              <TextBlock Style="{StaticResource CardIcon}" Text="&#xE774;" VerticalAlignment="Top" Margin="0,2,0,0"/>
              <StackPanel>
                <DockPanel>
                  <Button x:Name="LinkRetest" Style="{StaticResource Link}" Content="Re-test" FontSize="11" DockPanel.Dock="Right" VerticalAlignment="Center"/>
                  <TextBlock Style="{StaticResource CardTitle}" Text="Server"/>
                </DockPanel>
                <TextBlock x:Name="TestedText" Style="{StaticResource CardDesc}" Text="Not tested yet"/>
                <ComboBox x:Name="ServerCombo" Margin="0,4,0,2" FontSize="13" ToolTip="Pick a server - WARP switches to it and connects. Fastest first. Each line: city, download / upload speed, ping, packet loss."/>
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
              <StackPanel VerticalAlignment="Center"><TextBlock Style="{StaticResource CardTitle}" Text="Daily server test"/><TextBlock Style="{StaticResource CardDesc}" Text="Full server test every 24 h (internet drops 3-5 min)"/></StackPanel>
            </DockPanel>
          </Border>
          <Border Style="{StaticResource Card}">
            <DockPanel>
              <TextBlock Style="{StaticResource CardIcon}" Text="&#xE7F8;"/>
              <CheckBox x:Name="StartupBox" DockPanel.Dock="Right" VerticalAlignment="Center"/>
              <StackPanel VerticalAlignment="Center"><TextBlock Style="{StaticResource CardTitle}" Text="Start with Windows"/><TextBlock Style="{StaticResource CardDesc}" Text="Runs in the tray"/></StackPanel>
            </DockPanel>
          </Border>
          <Border Style="{StaticResource Card}">
            <DockPanel>
              <TextBlock Style="{StaticResource CardIcon}" Text="&#xE768;"/>
              <CheckBox x:Name="ConnectOnStartBox" DockPanel.Dock="Right" VerticalAlignment="Center"/>
              <StackPanel VerticalAlignment="Center"><TextBlock Style="{StaticResource CardTitle}" Text="Connect when the panel opens"/><TextBlock Style="{StaticResource CardDesc}" Text="Off = WARP connects only when you click Connect"/></StackPanel>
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
            <Button x:Name="BtnReset" Content="Reset to recommended" Margin="3,0,0,0" ToolTip="Fastest tested server (WireGuard, or MASQUE over HTTP/2) + full tunnel (the Pakistan fix)"/>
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
          <TextBlock Text="Testing servers" FontSize="17" FontWeight="SemiBold" Margin="0,0,0,8" TextWrapping="Wrap"/>
          <TextBlock TextWrapping="Wrap" Foreground="#555555" Margin="0,0,0,12"
                     Text="Every server is tested: download, upload, ping and packet loss (about 12 seconds each). Your internet drops on and off for about 3-5 minutes. Then the fastest server is applied and WARP connects."/>
          <ProgressBar IsIndeterminate="True" Height="6" Margin="0,0,0,10"/>
          <TextBlock x:Name="OverlayLine" FontFamily="Consolas" FontSize="11" TextWrapping="Wrap" Margin="0,0,0,14"/>
          <Button x:Name="BtnStopTest" Content="Stop test" Width="120" HorizontalAlignment="Center" ToolTip="Stops the test, puts back your previous server and leaves WARP off."/>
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
$script:StopMode = 'None'
$script:RestoreServer = ''
$script:NicPrev = $null
$script:AutoFixOn = $false
$script:ServerRows = @()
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
    $job = [pscustomobject]@{ PS = $ps; Handle = $ps.BeginInvoke(); OnDone = $OnDone; Stopped = $false }
    [void]$Jobs.Add($job)
    return $job
}

function Start-Action {
    # A user action. Only one at a time, so commands never overlap. While it runs, the main button is "Stop".
    # -StopMode Disconnect (connect / test / server changes): Stop turns WARP off and puts back the server set before.
    # -StopMode None (speed test, content filter, warp-cli box, disconnect): Stop only ends the job.
    param([string]$Title, [scriptblock]$Work, [object[]]$ArgList = @(), [switch]$Overlay, [string]$HomeText = 'Working', [string]$HomeSub = 'Click Stop to cancel.', [scriptblock]$Done = {}, [ValidateSet('Disconnect', 'None')][string]$StopMode = 'Disconnect')
    if ($script:Busy) { Add-Log 'Busy - wait for the current action to finish, or click Stop.'; return }
    $script:Busy = $true
    $script:ActionDone = $Done
    $script:ActionTitle = $Title
    $script:StopMode = $StopMode
    $script:RestoreServer = $script:CurrentServer
    Set-Home $HomeText $HomeSub 'Amber' 'Sync' 'Stop'
    if ($Overlay) { $ui.OverlayLine.Text = ''; $ui.BtnStopTest.IsEnabled = $true; $ui.Overlay.Visibility = 'Visible' }
    Add-Log "--- $Title"
    $script:ActionJob = Start-Background -Work $Work -ArgList (@(, $Queue) + $ArgList) -OnDone {
        param($val)
        $stopped = [bool]($script:ActionJob -and $script:ActionJob.Stopped)
        $script:Busy = $false
        $script:ActionJob = $null
        $ui.Overlay.Visibility = 'Collapsed'
        if ($stopped) {
            Add-Log "--- Stopped: $($script:ActionTitle)"
            if ($script:StopMode -eq 'Disconnect') {
                # Once more after the job really ended: a command that was already running may have reconnected or changed the server.
                [void](Start-Background -ArgList @($script:RestoreServer) -Work {
                    param($restore)
                    Invoke-WarpCli -Arguments @('disconnect') | Out-Null
                    if ($restore) { Set-WarpPakistanFix -Endpoint $restore -NoConnect | Out-Null }
                    Set-WarpTestLock -Clear
                } -OnDone { Update-ServerList; Update-Status -WithTrace })
            }
        }
        else { try { & $script:ActionDone $val } catch { Add-Log ('UI error: ' + $_) } }
        Update-ServerList; Update-Footer; Update-Status -WithTrace
    }
}

function Stop-CurrentAction {
    # The Stop button / tray item / "Stop test". Ends the running job at once. For connect, test and server changes it
    # also turns WARP off and marks it paused, so nothing turns it back on by itself.
    $j = $script:ActionJob
    if (-not $script:Busy -or -not $j) { Start-Disconnect 'Stop connecting'; return }
    if ($j.Stopped) { return }
    $j.Stopped = $true
    Add-Log 'Stopping...'
    Set-Home 'Stopping' 'Ending the job...' 'Amber' 'Sync' 'Please wait'
    $ui.BtnStopTest.IsEnabled = $false
    try { [void]$j.PS.BeginStop($null, $null) } catch { Add-Log ('Stop: ' + $_.Exception.Message) }
    if ($script:StopMode -eq 'Disconnect') {
        Set-WarpPause
        $Settings.gaming = $false; Save-Settings
        [void](Start-Background -Work { Invoke-WarpCli -Arguments @('disconnect') | Out-Null })
    }
}

function Update-Status {
    param([switch]$WithTrace)
    if ($script:Polling) { return }
    $script:Polling = $true
    $doTrace = $WithTrace -or (((Get-Date) - $script:LastTrace).TotalSeconds -ge 30)
    [void](Start-Background -ArgList @($doTrace) -Work {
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
        if ($res.Trace) {
            $script:LastTrace = Get-Date; $script:TraceOk = $res.Trace.Ok
            if ($res.Trace.Loc) { $script:TraceLoc = $res.Trace.Loc }
            if ($res.Trace.Ip) { $script:TraceIp = $res.Trace.Ip; $script:TraceIpWarp = [bool]$res.Trace.Ok } else { $script:TraceIp = '' }
        }
        $script:CurrentServer = ConvertTo-WarpServerId -Protocol $conf.Protocol -Endpoint $conf.Endpoint
        if ($s.State -eq 'Connected' -and $script:LastState -and $script:LastState -ne 'Connected') { $script:ConnectedSince = Get-Date }
        if ($s.State -ne 'Connected') { $script:ConnectedSince = $null }
        $script:LastState = $s.State
        Update-Details -Status $s -Config $conf -Stats $res.Stats

        if ($script:Busy) { return }
        $gaming = ($Settings.gaming -and $res.Paused)
        $ui.LinkGame.Content = if ($gaming) { 'Resume WARP' } else { 'Pause for gaming' }
        $MiGame.Text = $ui.LinkGame.Content
        $help = if ($script:AutoFixOn) { 'Auto-fix is on it.' } else { 'Try Next server or Fix my connection.' }
        switch ($s.State) {
            'Connected' {
                if ($script:TraceOk -eq $false) { Set-Home 'Not working' "WARP is up but no traffic passes. $help" 'Red' 'Warn' 'Disconnect' }
                else { Set-Home 'Connected' 'Your Internet is private.' 'Green' 'Shield' 'Disconnect' }
            }
            'Connecting' { Set-Home 'Connecting' 'WARP is trying to connect. Click Stop to cancel.' 'Amber' 'Sync' 'Stop' }
            'Disconnected' {
                if ($gaming) { Set-Home 'Paused for gaming' 'WARP is off for low ping.' 'Gray' 'Game' 'Connect' }
                else { Set-Home 'Disconnected' 'Your Internet is not private.' 'Gray' 'Off' 'Connect' }
            }
            default { Set-Home 'Not working' $(if ($s.Reason) { "$($s.Reason). $help" } else { $help }) 'Red' 'Warn' 'Disconnect' }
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
    $colo = if ($up -and $Stats -and $Stats.Colo) { $Stats.Colo } else { '' }
    $city = if ($colo -and $ColoNames[$colo]) { $ColoNames[$colo] } else { $colo }
    $name = if ($script:CurrentServer) { Format-WarpServer $script:CurrentServer } else { "$($Config.Protocol) - automatic server" }
    $ui.DetServer.Text = if ($city) { "$name - $city" } else { $name }
    $ui.DetServer.ToolTip = $ui.DetServer.Text
    $country = if ($script:TraceLoc -and $CountryNames[$script:TraceLoc]) { $CountryNames[$script:TraceLoc] } elseif ($script:TraceLoc) { $script:TraceLoc } else { '' }
    $ui.DetIp.Text = if ($script:TraceIp) { '{0} - {1} {2}' -f $country, $script:TraceIp, $(if ($script:TraceIpWarp) { '(WARP)' } else { '(your real IP)' }) } else { '-' }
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

function Show-SpeedText {
    if (-not $Settings.lastSpeed) { $ui.DetSpeed.Text = 'not run yet'; return }
    $txt = Format-Mbps ([double]$Settings.lastSpeed)
    if ($Settings.lastSpeedNote) { $txt += ' ' + $Settings.lastSpeedNote }
    if ($Settings.lastSpeedAt) {
        try { $t = [datetime]$Settings.lastSpeedAt; $txt += ' - ' + $(if ($t.Date -eq (Get-Date).Date) { $t.ToString('HH:mm') } else { $t.ToString('dd MMM HH:mm') }) } catch { }
    }
    $ui.DetSpeed.Text = $txt
    $ui.BtnSpeed.Content = "Speed: $($Settings.lastSpeed) Mbps"
}

function Save-SpeedResult($v) {
    $Settings.lastSpeed = $v
    $Settings.lastSpeedAt = (Get-Date).ToString('o')
    $Settings.lastSpeedNote = if ($script:LastState -eq 'Connected') { 'via WARP' } else { 'WARP off' }
    Save-Settings
    Show-SpeedText
}

# ---------- server list, footer ----------
function Update-ServerList {
    $rows = @(Get-WarpSortedEndpoints -RepoRoot $Root)
    $script:ServerRows = $rows
    $script:BestEndpoint = if ($rows.Count -and $rows[0].Ok) { $rows[0].Endpoint } else { $null }
    $cur = Get-WarpCurrentServer
    $script:Sync = $true
    $ui.ServerCombo.Items.Clear()
    $sel = -1
    for ($i = 0; $i -lt $rows.Count; $i++) {
        $r = $rows[$i]
        # e.g. "WireGuard 188.114.98.171:2408   KHI - down 25.6 / up 18.2 Mbps - ping 27 ms - loss 0%"
        $label = Format-WarpEndpointLabel $r
        if ($i -eq 0 -and $r.Ok) { $label = 'Best  ' + $label }
        $item = New-Object System.Windows.Controls.ComboBoxItem
        $item.Content = $label; $item.Tag = $r.Endpoint
        [void]$ui.ServerCombo.Items.Add($item)
        if ($r.Endpoint -eq $cur) { $sel = $i }
    }
    $ui.ServerCombo.SelectedIndex = $sel
    $script:Sync = $false
    $age = Get-WarpResultsAgeHours
    $ok = @($rows | Where-Object Ok).Count
    $ui.TestedText.Text = if ($null -eq $age) { "Not tested yet - $($rows.Count) servers" } else {
        $t = [datetime](Get-WarpEndpointResults).tested
        $when = if ($t.Date -eq (Get-Date).Date) { $t.ToString('HH:mm') } else { $t.ToString('dd MMM') }
        "Tested $when - $ok of $($rows.Count) servers work"
    }
}

function Update-Footer {
    $script:AutoFixOn = [bool](Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)
    $ui.InfoFix.Text = if ($script:AutoFixOn) { 'Auto-fix on' } else { 'Auto-fix off' }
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
        if ($best) { $mbps = Measure-WarpSpeed -MaxTimeSec 20; Write-PanelLog -Queue $q -Message ("Speed: {0} Mbps" -f $mbps) }
        $mbps
    } @(, $list) -Overlay -HomeText 'Testing servers' -HomeSub 'About 3-5 minutes. Click Stop to cancel.' -Done { param($mbps) if ($mbps) { Save-SpeedResult $mbps } }
}

function Start-Connect([string]$Title = 'Connect') {
    # Connect on the current server. If it carries no traffic within 25 s, try the next best servers (up to 6).
    Set-WarpPause -Clear
    $Settings.gaming = $false; Save-Settings
    $list = @(Get-WarpSortedEndpoints -RepoRoot $Root | Where-Object { $_.Ok -or -not $_.Tested } | Select-Object -First 6 | ForEach-Object { $_.Endpoint })
    Start-Action $Title {
        param($q, $l)
        Invoke-WarpCli -Arguments @('connect') -Queue $q | Out-Null
        $w = Wait-WarpConnected -TimeoutSec 25
        if ($w.Ok) { Write-PanelLog -Queue $q -Message "OK: warp=$($w.Trace.Warp) colo=$($w.Trace.Colo) loc=$($w.Trace.Loc)"; return }
        if (-not $l.Count) { Write-PanelLog -Queue $q -Message "Current server failed ($($w.Reason))."; return }
        Write-PanelLog -Queue $q -Message "Current server failed ($($w.Reason)). Trying the next best servers - click Stop to give up."
        [void](Connect-WarpFailover -Endpoints $l -After (Get-WarpCurrentServer) -Queue $q -TimeoutSec 25)
    } @(, $list) -HomeText 'Connecting' -HomeSub 'Click Stop to cancel.'
}

function Start-Disconnect([string]$Title = 'Disconnect', [switch]$Gaming) {
    Set-WarpPause
    $Settings.gaming = [bool]$Gaming; Save-Settings
    $txt = if ($Gaming) { 'Pausing for gaming' } else { 'Disconnecting' }
    Start-Action $Title { param($q) Invoke-WarpCli -Arguments @('disconnect') -Queue $q | Out-Null } -HomeText $txt -HomeSub 'Please wait...' -StopMode None
}

function Start-SpeedTest {
    Start-Action 'Speed test (10 MB download)' {
        param($q)
        $v = Measure-WarpSpeed -MaxTimeSec 20; $ms = Get-WebLatencyMs
        if ($v) { Write-PanelLog -Queue $q -Message ("Download {0} Mbps, web latency {1} ms" -f $v, $ms) } else { Write-PanelLog -Queue $q -Message 'Download failed - no traffic passes right now.' }
        $v
    } -HomeText 'Speed test' -HomeSub 'Downloading 10 MB... Click Stop to cancel.' -StopMode None -Done { param($v) if ($v) { Save-SpeedResult $v } }
}

function Start-NextServer {
    # Switches to the server after the current one (fastest first, known-failed ones skipped) and connects.
    $rows = @($script:ServerRows | Where-Object { $_.Ok -or -not $_.Tested })
    if (-not $rows.Count) { $rows = @($script:ServerRows) }
    if (-not $rows.Count) { Add-Log 'No servers in endpoints.json.'; return }
    $ids = @($rows | ForEach-Object { $_.Endpoint })
    $i = [array]::IndexOf($ids, [string]$script:CurrentServer)
    $next = $ids[($i + 1) % $ids.Count]
    Set-WarpPause -Clear
    $Settings.gaming = $false; Save-Settings
    Start-Action "Next server: $(Format-WarpServer $next)" { param($q, $e) [void](Set-WarpPakistanFix -Endpoint $e -Queue $q -TimeoutSec 30) } @($next) -HomeText 'Connecting' -HomeSub "$(Format-WarpServer $next) - click Stop to cancel."
}

function Invoke-Main {
    switch ([string]$ui.BtnMain.Content) {
        'Connect' { Start-Connect }
        'Stop' { Stop-CurrentAction }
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
    $ans = Confirm-Panel -Title 'Fix my connection' -Text "This tests every server (download, upload, ping, loss), picks the fastest and connects.`n`nYour internet drops on and off for about 3-5 minutes. You can click Stop test at any time. Continue?"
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
        if ($ui.Overlay.Visibility -eq 'Visible' -and $line -match '\[\d+/\d+\]|Best:|Step|answered|skipping|No server|Trying|Connected on|OK:|Speed:') { $ui.OverlayLine.Text = $line }
        if ($script:Busy -and $line -match '\[(\d+)/(\d+)\]') { $ui.HomeSub.Text = "Testing server $($Matches[1]) of $($Matches[2])..." }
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
$ui.LinkSpeed.Add_Click({ Start-SpeedTest })
$ui.LinkNext.Add_Click({ Start-NextServer })
$ui.BtnStopTest.Add_Click({ Stop-CurrentAction })
$ui.LinkCopy.Add_Click({
    $t = @(
        ('WARP Panel details - {0}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm')),
        "State: $($ui.HomeState.Text)",
        "Server: $($ui.DetServer.Text)",
        "Sites see: $($ui.DetIp.Text)",
        "Ping / loss: $($ui.DetPing.Text)",
        "Speed now: $($ui.DetLive.Text)",
        "This session: $($ui.DetSession.Text)",
        "Speed test: $($ui.DetSpeed.Text)"
    ) -join "`r`n"
    [System.Windows.Clipboard]::SetText($t); Add-Log 'Details copied.'
})
$ui.BtnSettings.Add_Click({ $ui.HomeView.Visibility = 'Collapsed'; $ui.SettingsView.Visibility = 'Visible'; Update-ServerList; Sync-ExpertCombos })
$ui.BtnBack.Add_Click({ $ui.SettingsView.Visibility = 'Collapsed'; $ui.HomeView.Visibility = 'Visible' })

# ---------- Settings events ----------
$ui.ServerCombo.Add_SelectionChanged({
    if ($script:Sync -or -not $ui.ServerCombo.SelectedItem) { return }
    $ep = [string]$ui.ServerCombo.SelectedItem.Tag
    if ($ep -eq $script:CurrentServer) { return }
    Set-WarpPause -Clear; $Settings.gaming = $false; Save-Settings
    Start-Action "Use server $(Format-WarpServer $ep)" { param($q, $e) [void](Set-WarpPakistanFix -Endpoint $e -Queue $q -TimeoutSec 30) } @($ep) -HomeText 'Connecting' -HomeSub 'Switching server... Click Stop to cancel.'
})
$ui.LinkRetest.Add_Click({
    $ans = Confirm-Panel -Title 'Re-test servers' -Text 'This tests every server (download, upload, ping, loss). Your internet drops on and off for about 3-5 minutes. You can stop it. Continue?'
    if ($ans -eq 'Yes') { Start-FullTest 'Re-test all servers' }
})
$ui.FamilyCombo.Add_SelectionChanged({
    if ($script:Sync -or -not $ui.FamilyCombo.SelectedItem) { return }
    $m = [string]$ui.FamilyCombo.SelectedItem.Tag
    Start-Action "Content filter: $m" { param($q, $m) [void](Set-WarpFamilies -Mode $m -Queue $q) } @($m) -StopMode None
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
$ui.BtnSpeed.Add_Click({ Start-SpeedTest })
$ui.BtnReset.Add_Click({
    $ep = if ($script:BestEndpoint) { $script:BestEndpoint } else { @(Get-WarpEndpointList -RepoRoot $Root)[0] }
    Set-WarpPause -Clear; $Settings.gaming = $false; Save-Settings
    Start-Action "Reset to recommended ($(Format-WarpServer $ep))" { param($q, $e) [void](Set-WarpPakistanFix -Endpoint $e -Queue $q) } @($ep) -HomeText 'Connecting' -Done { Sync-ExpertCombos }
})
$ui.BtnRun.Add_Click({
    $t = $ui.CmdBox.Text.Trim() -replace '^warp-cli(\.exe)?\s*', ''
    if (-not $t) { Add-Log 'Type warp-cli arguments first, e.g.: tunnel stats'; return }
    $argsList = @([regex]::Matches($t, '"[^"]*"|\S+') | ForEach-Object { $_.Value.Trim('"') })
    Start-Action "warp-cli $t" { param($q, $a) [void](Invoke-WarpCli -Arguments $a -Queue $q) } @(, $argsList) -StopMode None
})
$ui.CmdBox.Add_KeyDown({ if ($_.Key -eq 'Return') { $ui.BtnRun.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Button]::ClickEvent))) } })
$ui.BtnCopy.Add_Click({ [System.Windows.Clipboard]::SetText($ui.LogBox.Text); Add-Log 'Log copied.' })

# ---------- checkboxes ----------
$StartCmd = 'wscript.exe "{0}"' -f (Join-Path $Root 'start-minimized.vbs')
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
    try { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false; Add-Log 'Auto-fix OFF.' } catch { Add-Log ('Could not remove the task: ' + $_.Exception.Message) }
    Update-Footer
})
$ui.RetestBox.Add_Click({ $Settings.autoRetest = [bool]$ui.RetestBox.IsChecked; Save-Settings })
$ui.ConnectOnStartBox.Add_Click({
    $Settings.connectOnStart = [bool]$ui.ConnectOnStartBox.IsChecked; Save-Settings
    Add-Log $(if ($Settings.connectOnStart) { 'WARP connects when the panel opens.' } else { 'WARP connects only when you click Connect.' })
})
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
    if ($null -eq $age) { Add-Log 'First start on this PC - testing the servers.'; Show-Window; Start-FullTest 'First start: test the servers, apply the fastest, connect'; return }
    if ($age -ge 24 -and $Settings.autoRetest) { Start-FullTest 'Daily server test (last test is older than 24 hours)'; return }
    if (Test-WarpPause) { Add-Log 'WARP is paused. Click Connect to turn it on.'; return }
    if (-not $Settings.connectOnStart) { Add-Log 'WARP connects only when you click Connect (Settings > Connect when the panel opens).'; return }
    if ((Get-WarpStatus).State -ne 'Connected') { Start-Connect 'Start-up: connect' }
}

Show-SpeedText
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
