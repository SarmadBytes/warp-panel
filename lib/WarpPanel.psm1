# WarpPanel.psm1 - shared functions for WARP Panel (GUI, watchdog, endpoint tester).
# Wraps the official Cloudflare WARP client CLI (warp-cli.exe). Nothing here talks to
# Cloudflare directly except the read-only trace / speed checks over HTTPS and the quick
# TLS reach check of MASQUE servers (Test-WarpReach, run only while WARP is off).
# Server id: 'wg:<ip>:<port>' = WireGuard, '<ip>:<port>' = MASQUE over HTTP/2 only.
# Works on Windows PowerShell 5.1 and PowerShell 7+.

$script:CliPath = $null
$script:DataDir = Join-Path $env:LOCALAPPDATA 'WarpPanel'

function Get-WarpPanelDataDir {
    if (-not (Test-Path $script:DataDir)) { New-Item -ItemType Directory -Force $script:DataDir | Out-Null }
    return $script:DataDir
}

function Write-PanelLog {
    # Sends a line to the GUI queue (if given) and/or a log file.
    param([string]$Message, $Queue, [string]$File)
    $line = '{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message
    if ($null -ne $Queue) { $Queue.Enqueue($line) }
    if ($File) { Add-Content -Path $File -Value ('{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd'), $line) }
}

function Get-WarpCliPath {
    if ($script:CliPath) { return $script:CliPath }
    $candidates = @(
        (Join-Path $env:ProgramFiles 'Cloudflare\Cloudflare WARP\warp-cli.exe')
    )
    $cmd = Get-Command warp-cli -ErrorAction SilentlyContinue
    if ($cmd) { $candidates += $cmd.Source }
    foreach ($c in $candidates) {
        if ($c -and (Test-Path $c)) { $script:CliPath = $c; return $c }
    }
    throw 'warp-cli.exe not found. Install Cloudflare WARP from https://1.1.1.1/ first.'
}

function Invoke-WarpCli {
    # Runs warp-cli with the given arguments and returns command, output and exit code.
    param([Parameter(Mandatory)][string[]]$Arguments, $Queue)
    $cli = Get-WarpCliPath
    $text = (& $cli @Arguments 2>&1 | Out-String).Trim()
    $code = $LASTEXITCODE
    if ($null -ne $Queue) {
        Write-PanelLog -Queue $Queue -Message ('> warp-cli ' + ($Arguments -join ' '))
        foreach ($l in ($text -split "`r?`n")) { if ($l.Trim()) { Write-PanelLog -Queue $Queue -Message ('  ' + $l.TrimEnd()) } }
    }
    [pscustomobject]@{ Command = ($Arguments -join ' '); Output = $text; ExitCode = $code }
}

function Get-WarpStatus {
    # Returns State (Connected / Connecting / Disconnected / Unable / Unknown) and Reason.
    $r = Invoke-WarpCli -Arguments @('status')
    $state = 'Unknown'; $reason = ''
    if ($r.Output -match 'Status update:\s*(\w+)') { $state = $Matches[1] }
    if ($r.Output -match 'Reason:\s*(.+)') { $reason = $Matches[1].Trim() }
    elseif ($r.Output -match 'Network:\s*(.+)') { $reason = 'Network: ' + $Matches[1].Trim() }
    [pscustomobject]@{ State = $state; Reason = $reason; Raw = $r.Output }
}

function Get-WarpConfig {
    # Reads the settings that matter for the Pakistan fix from `warp-cli settings`.
    $r = Invoke-WarpCli -Arguments @('settings')
    $o = [ordered]@{ Mode = ''; Protocol = ''; MasqueHttp = ''; Endpoint = '' }
    if ($r.Output -match 'Mode:\s*(\S+)') { $o.Mode = $Matches[1] }
    if ($r.Output -match 'WARP tunnel protocol:\s*(\S+)') { $o.Protocol = $Matches[1] }
    if ($r.Output -match 'HTTP Version:\s*(.+)') { $o.MasqueHttp = $Matches[1].Trim() }
    if ($r.Output -match 'Override WARP endpoint:\s*(\S+)') { $o.Endpoint = $Matches[1] }
    [pscustomobject]$o
}

function Split-WarpServer {
    # Server id -> protocol + endpoint. 'wg:ip:port' = WireGuard, 'ip:port' = MASQUE over HTTP/2 (the original fix).
    param([Parameter(Mandatory)][string]$Server)
    if ($Server -like 'wg:*') { return [pscustomobject]@{ Protocol = 'WireGuard'; Endpoint = $Server.Substring(3) } }
    return [pscustomobject]@{ Protocol = 'MASQUE'; Endpoint = $Server }
}

function ConvertTo-WarpServerId {
    param([string]$Protocol, [string]$Endpoint)
    if (-not $Endpoint) { return '' }
    if ($Protocol -match 'WireGuard') { return 'wg:' + $Endpoint }
    return $Endpoint
}

function Get-WarpCurrentServer {
    # The server id WARP is set to now (protocol + endpoint override), or '' when WARP picks its own server.
    $c = Get-WarpConfig
    return (ConvertTo-WarpServerId -Protocol $c.Protocol -Endpoint $c.Endpoint)
}

function Format-WarpServer {
    # Readable name: 'WireGuard 188.114.96.1:2408' / 'MASQUE 162.159.198.27:443'.
    param([string]$Server)
    if (-not $Server) { return 'Automatic server' }
    $s = Split-WarpServer $Server
    return ('{0} {1}' -f $s.Protocol, $s.Endpoint)
}

function Get-WarpTunnelStats {
    $r = Invoke-WarpCli -Arguments @('tunnel', 'stats')
    $o = [ordered]@{ Transport = ''; Endpoint = ''; Latency = ''; Loss = ''; Colo = ''; Sent = ''; Received = '' }
    if ($r.Output -match 'Tunnel Protocol:\s*(.+)') { $o.Transport = $Matches[1].Trim() }
    if ($r.Output -match 'Sent:\s*([^;\r\n]+);\s*Received:\s*(\S+)') { $o.Sent = $Matches[1].Trim(); $o.Received = $Matches[2].Trim() }
    if ($r.Output -match 'Endpoints:\s*([^,\s]+)') { $o.Endpoint = $Matches[1] }
    if ($r.Output -match 'Estimated latency:\s*(\S+)') { $o.Latency = $Matches[1] }
    if ($r.Output -match 'Estimated loss:\s*(\S+)') { $o.Loss = $Matches[1] }
    if ($r.Output -match 'Colo:\s*(\w+)') { $o.Colo = $Matches[1] }
    [pscustomobject]$o
}

function Get-WarpTrace {
    # Asks Cloudflare whether this request came through WARP. warp=on/plus means the tunnel carries traffic.
    param([int]$TimeoutSec = 8)
    $t = curl.exe -s --max-time $TimeoutSec https://www.cloudflare.com/cdn-cgi/trace 2>$null | Out-String
    $o = [ordered]@{ Warp = ''; Colo = ''; Loc = ''; Ip = ''; Ok = $false }
    if ($t -match '(?m)^ip=(\S+)') { $o.Ip = $Matches[1] }
    if ($t -match 'warp=(\w+)') { $o.Warp = $Matches[1] }
    if ($t -match 'colo=(\w+)') { $o.Colo = $Matches[1] }
    if ($t -match 'loc=(\w+)') { $o.Loc = $Matches[1] }
    $o.Ok = $o.Warp -in @('on', 'plus')
    [pscustomobject]$o
}

function Get-WebLatencyMs {
    # Time to first byte for a tiny Google page, through whatever route is active.
    $v = curl.exe -s --max-time 8 -o NUL -w '%{time_starttransfer}' https://www.google.com/generate_204 2>$null
    $d = 0.0
    if ([double]::TryParse(($v | Out-String).Trim(), [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$d) -and $d -gt 0) {
        return [int][math]::Round($d * 1000)
    }
    return $null
}

function Measure-WarpSpeed {
    # Downloads ~10 MB from Cloudflare's speed test and returns Mbps.
    param([int]$Bytes = 10000000, [int]$MaxTimeSec = 30)
    $v = curl.exe -s --max-time $MaxTimeSec -o NUL -w '%{speed_download}' ("https://speed.cloudflare.com/__down?bytes=$Bytes") 2>$null
    $d = 0.0
    if ([double]::TryParse(($v | Out-String).Trim(), [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$d)) {
        return [math]::Round($d * 8 / 1e6, 1)
    }
    return $null
}

function Measure-WarpUpload {
    # Uploads ~2 MB to Cloudflare's speed test and returns Mbps.
    param([int]$Bytes = 2000000, [int]$MaxTimeSec = 15)
    $f = Join-Path $env:TEMP ('warppanel_up_{0}.bin' -f $Bytes)
    if (-not (Test-Path $f) -or (Get-Item $f).Length -ne $Bytes) {
        $buf = New-Object byte[] $Bytes
        (New-Object System.Random).NextBytes($buf)
        [System.IO.File]::WriteAllBytes($f, $buf)
    }
    $v = curl.exe -s --max-time $MaxTimeSec -o NUL -w '%{speed_upload}' -H 'Content-Type: application/octet-stream' --data-binary ('@' + $f) https://speed.cloudflare.com/__up 2>$null
    $d = 0.0
    if ([double]::TryParse(($v | Out-String).Trim(), [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$d) -and $d -gt 0) {
        return [math]::Round($d * 8 / 1e6, 1)
    }
    return $null
}

function Measure-WarpPingLoss {
    # Pings a host through whatever route is active. Returns average ms of the replies and the loss in percent.
    param([string]$Target = '1.1.1.1', [int]$Count = 10, [int]$TimeoutMs = 1500)
    $p = New-Object System.Net.NetworkInformation.Ping
    $ok = @()
    for ($i = 0; $i -lt $Count; $i++) {
        try { $r = $p.Send($Target, $TimeoutMs); if ($r.Status -eq 'Success') { $ok += [int]$r.RoundtripTime } } catch { }
        Start-Sleep -Milliseconds 150
    }
    $p.Dispose()
    [pscustomobject]@{
        PingMs  = $(if ($ok.Count) { [int][math]::Round(($ok | Measure-Object -Average).Average) } else { $null })
        LossPct = [math]::Round(100 * ($Count - $ok.Count) / $Count, 0)
    }
}

function Wait-WarpConnected {
    # Waits until warp-cli says Connected AND the trace shows traffic going through WARP.
    # On DPI-filtered lines the client often fails a few HTTP/2 attempts first (seen: up to ~30 s).
    param([int]$TimeoutSec = 60, $Queue)
    $t0 = Get-Date
    while (((Get-Date) - $t0).TotalSeconds -lt $TimeoutSec) {
        $s = Get-WarpStatus
        if ($s.State -eq 'Connected') {
            # DNS needs a moment after connect; retry the trace a few times.
            for ($i = 0; $i -lt 4; $i++) {
                $tr = Get-WarpTrace -TimeoutSec 6
                if ($tr.Ok) { return [pscustomobject]@{ Ok = $true; Seconds = [math]::Round(((Get-Date) - $t0).TotalSeconds, 1); Trace = $tr; Reason = '' } }
                Start-Sleep -Milliseconds 800
            }
        }
        Start-Sleep -Milliseconds 800
    }
    $last = Get-WarpStatus
    [pscustomobject]@{ Ok = $false; Seconds = $TimeoutSec; Trace = $null; Reason = ('{0} {1}' -f $last.State, $last.Reason).Trim() }
}

function Set-WarpPakistanFix {
    # The fix: a forced server that the DPI does not block, then connect.
    # -Endpoint takes a server id: 'wg:ip:port' = WireGuard, 'ip:port' = MASQUE over HTTP/2 only.
    param([Parameter(Mandatory)][string]$Endpoint, [switch]$NoConnect, $Queue, [int]$TimeoutSec = 60)
    $sv = Split-WarpServer $Endpoint
    Invoke-WarpCli -Arguments @('disconnect') -Queue $Queue | Out-Null
    Invoke-WarpCli -Arguments @('tunnel', 'protocol', 'set', $sv.Protocol) -Queue $Queue | Out-Null
    if ($sv.Protocol -eq 'MASQUE') { Invoke-WarpCli -Arguments @('tunnel', 'masque-options', 'set', 'h2-only') -Queue $Queue | Out-Null }
    Invoke-WarpCli -Arguments @('tunnel', 'endpoint', 'set', $sv.Endpoint) -Queue $Queue | Out-Null
    Invoke-WarpCli -Arguments @('mode', 'warp') -Queue $Queue | Out-Null
    if ($NoConnect) { return $null }
    Invoke-WarpCli -Arguments @('connect') -Queue $Queue | Out-Null
    $w = Wait-WarpConnected -Queue $Queue -TimeoutSec $TimeoutSec
    if (-not $w.Ok) {
        # After many quick server switches the daemon can stay on "Connecting".
        # One clean disconnect + connect fixes it (seen 6 Dec 2026 after a 30-server test).
        Write-PanelLog -Queue $Queue -Message "Still not connected on $Endpoint - one retry..."
        Invoke-WarpCli -Arguments @('disconnect') -Queue $Queue | Out-Null
        Start-Sleep -Seconds 3
        Invoke-WarpCli -Arguments @('connect') -Queue $Queue | Out-Null
        $w = Wait-WarpConnected -Queue $Queue -TimeoutSec 30
    }
    if ($w.Ok) { Write-PanelLog -Queue $Queue -Message ("OK: warp={0} colo={1} loc={2} ({3}s)" -f $w.Trace.Warp, $w.Trace.Colo, $w.Trace.Loc, $w.Seconds) }
    else { Write-PanelLog -Queue $Queue -Message ("FAILED on {0}: {1}" -f $Endpoint, $w.Reason) }
    return $w
}

function Set-WarpEndpoint {
    # Change the server (id, see Split-WarpServer) and reconnect. Same as the fix; kept for the tests.
    param([Parameter(Mandatory)][string]$Endpoint, $Queue)
    return (Set-WarpPakistanFix -Endpoint $Endpoint -Queue $Queue)
}

function Reset-WarpDefaults {
    param($Queue)
    Invoke-WarpCli -Arguments @('tunnel', 'endpoint', 'reset') -Queue $Queue | Out-Null
    Invoke-WarpCli -Arguments @('tunnel', 'masque-options', 'reset') -Queue $Queue | Out-Null
    Invoke-WarpCli -Arguments @('tunnel', 'protocol', 'reset') -Queue $Queue | Out-Null
    Write-PanelLog -Queue $Queue -Message 'Back to Cloudflare defaults (auto endpoint, HTTP/3 with HTTP/2 fallback).'
}

function Get-WarpEndpointList {
    # Reads endpoints.json (repo copy, or the user's copy in %LOCALAPPDATA%\WarpPanel if present).
    param([string]$RepoRoot)
    $user = Join-Path (Get-WarpPanelDataDir) 'endpoints.json'
    $file = if (Test-Path $user) { $user } else { Join-Path $RepoRoot 'endpoints.json' }
    $j = Get-Content $file -Raw | ConvertFrom-Json
    return @($j.endpoints)
}

function Get-WarpTunnelLatencyMs {
    # "Estimated latency" from warp-cli tunnel stats = real ping to the Cloudflare endpoint.
    $s = Get-WarpTunnelStats
    if ($s.Latency -match '(\d+)') { return [int]$Matches[1] }
    return $null
}

function Test-WarpRegistered {
    $r = Invoke-WarpCli -Arguments @('registration', 'show')
    return ($r.ExitCode -eq 0 -and $r.Output -match 'Device ID|Account type')
}

function Register-Warp {
    # Creates a free WARP registration. Only call after the user agreed to Cloudflare's terms.
    param($Queue)
    Invoke-WarpCli -Arguments @('--accept-tos', 'registration', 'new') -Queue $Queue
}

function Get-WarpResultsFile { Join-Path (Get-WarpPanelDataDir) 'endpoint_results.json' }

function Save-WarpEndpointResults {
    # Merges new results into the saved ones: one row per server, the newest wins. A stopped test keeps what it found.
    param([object[]]$Results)
    $all = [ordered]@{}
    $old = Get-WarpEndpointResults
    if ($old) { foreach ($r in @($old.results)) { if ($r.Endpoint) { $all[[string]$r.Endpoint] = $r } } }
    foreach ($r in @($Results)) { if ($r.Endpoint) { $all[[string]$r.Endpoint] = $r } }
    [ordered]@{ tested = (Get-Date).ToString('o'); results = @($all.Values) } | ConvertTo-Json -Depth 4 | Set-Content (Get-WarpResultsFile)
}

function Get-WarpEndpointResults {
    $f = Get-WarpResultsFile
    if (Test-Path $f) { try { return (Get-Content $f -Raw | ConvertFrom-Json) } catch { } }
    return $null
}

function Get-WarpResultsAgeHours {
    # Hours since the last full endpoint test, or $null if never tested on this machine.
    $r = Get-WarpEndpointResults
    if (-not $r) { return $null }
    try { return ((Get-Date) - [datetime]$r.tested).TotalHours } catch { return $null }
}

function Get-WarpSortedEndpoints {
    # Server list ordered best -> worst: working ones by download speed (then ping), then untested, then failed.
    param([string]$RepoRoot)
    $list = @(Get-WarpEndpointList -RepoRoot $RepoRoot)
    $res = Get-WarpEndpointResults
    $idx = 0
    $rows = foreach ($e in $list) {
        $idx++
        $r = $null
        if ($res) { $r = @($res.results | Where-Object { $_.Endpoint -eq $e }) | Select-Object -First 1 }
        $ok = [bool]($r -and $r.Ok)
        [pscustomobject]@{
            Endpoint = $e; Ok = $ok; Tested = [bool]$r; Index = $idx
            Protocol = (Split-WarpServer $e).Protocol
            Rank     = $(if ($ok) { 0 } elseif ($r) { 2 } else { 1 })
            # Ping: the 10-ping average through the tunnel if measured (new tests), else the tunnel's own estimate.
            PingMs   = $(if ($ok -and $r.PingMs) { [int]$r.PingMs } elseif ($ok -and $r.TunnelMs) { [int]$r.TunnelMs } else { $null })
            WebMs    = $(if ($ok -and $r.LatencyMs) { [int]$r.LatencyMs } else { $null })
            Mbps     = $(if ($ok -and $null -ne $r.Mbps -and "$($r.Mbps)" -ne '') { [double]$r.Mbps } else { $null })
            UpMbps   = $(if ($ok -and $null -ne $r.UpMbps -and "$($r.UpMbps)" -ne '') { [double]$r.UpMbps } else { $null })
            LossPct  = $(if ($ok -and $null -ne $r.LossPct -and "$($r.LossPct)" -ne '') { [double]$r.LossPct } else { $null })
            Colo     = $(if ($r) { [string]$r.Colo } else { '' })
        }
    }
    # Working servers first; inside them, servers that drop more than 5% of pings go last.
    return @($rows | Sort-Object Rank, @{ e = { if ($_.LossPct -gt 5) { 1 } else { 0 } } }, @{ e = { if ($null -ne $_.Mbps) { -1 * $_.Mbps } else { 0 } } }, @{ e = { if ($_.PingMs) { $_.PingMs } else { 99999 } } }, @{ e = { if ($_.WebMs) { $_.WebMs } else { 99999 } } }, Index)
}

function Format-WarpEndpointLabel {
    # Dropdown text, short so it fits the box: "WG 188.114.97.169:2408   KHI  41.4 / 9.7 Mbps  27 ms  0% loss"
    # (city, download / upload, ping, packet loss). Older results without upload/loss show what they have.
    param($Row)
    $sv = Split-WarpServer $Row.Endpoint
    $name = '{0} {1}' -f $(if ($sv.Protocol -eq 'WireGuard') { 'WG' } else { 'MASQUE' }), $sv.Endpoint
    if (-not $Row.Tested) { return ('{0}   not tested' -f $name) }
    if (-not $Row.Ok) { return ('{0}   failed' -f $name) }
    $parts = @()
    if ($Row.Colo) { $parts += $Row.Colo }
    if ($null -ne $Row.Mbps) {
        $parts += $(if ($null -ne $Row.UpMbps) { '{0} / {1} Mbps' -f $Row.Mbps, $Row.UpMbps } else { '{0} Mbps' -f $Row.Mbps })
    }
    if ($Row.PingMs) { $parts += ('{0} ms' -f $Row.PingMs) }
    if ($null -ne $Row.LossPct) { $parts += ('{0}% loss' -f $Row.LossPct) }
    return ('{0}   {1}' -f $name, ($parts -join '  '))
}

function Set-WarpTestLock {
    # While a full test runs, the watchdog must not "fix" the drops it causes.
    param([switch]$Clear)
    $f = Join-Path (Get-WarpPanelDataDir) 'testing.lock'
    if ($Clear) { Remove-Item $f -ErrorAction SilentlyContinue } else { Set-Content $f (Get-Date).ToString('o') }
}

function Test-WarpTestLock {
    $f = Join-Path (Get-WarpPanelDataDir) 'testing.lock'
    return ((Test-Path $f) -and ((Get-Date) - (Get-Item $f).LastWriteTime).TotalMinutes -lt 15)
}

function Set-WarpPause {
    # Pause = the user turned WARP off on purpose (Disconnect / Game mode). Auto-failover then leaves it off.
    param([switch]$Clear)
    $f = Join-Path (Get-WarpPanelDataDir) 'paused.flag'
    if ($Clear) { Remove-Item $f -ErrorAction SilentlyContinue } else { Set-Content $f (Get-Date).ToString('o') }
}

function Test-WarpPause { Test-Path (Join-Path (Get-WarpPanelDataDir) 'paused.flag') }

function Connect-WarpFailover {
    # Tries endpoints in ping order, starting after -After (or from the best one), wrapping around once.
    # Stops at the first endpoint that really carries traffic. Returns it, or $null if all failed.
    param([Parameter(Mandatory)][string[]]$Endpoints, [string]$After, $Queue, [string]$LogFile, [int]$TimeoutSec = 40)
    $n = $Endpoints.Count
    if (-not $n) { return $null }
    $start = 0
    if ($After) { $i = [array]::IndexOf($Endpoints, $After); if ($i -ge 0) { $start = ($i + 1) % $n } }
    for ($k = 0; $k -lt $n; $k++) {
        $e = $Endpoints[($start + $k) % $n]
        Write-PanelLog -Queue $Queue -File $LogFile -Message ('Trying {0} ({1}/{2})' -f $e, ($k + 1), $n)
        $w = Set-WarpPakistanFix -Endpoint $e -Queue $Queue -TimeoutSec $TimeoutSec
        if ($w.Ok) {
            Write-PanelLog -Queue $Queue -File $LogFile -Message ('Connected on {0} (colo={1} loc={2})' -f $e, $w.Trace.Colo, $w.Trace.Loc)
            return $e
        }
    }
    Write-PanelLog -Queue $Queue -File $LogFile -Message 'All endpoints failed this round. The next check starts again from the best one.'
    return $null
}

function Test-WarpEndpoint {
    # Applies one server, waits for real traffic, then measures: page response, download, upload,
    # ping + packet loss through the tunnel (10 pings to 1.1.1.1) and the tunnel's own ping/loss estimate.
    # Leaves WARP connected on that server.
    param([Parameter(Mandatory)][string]$Endpoint, $Queue, [string]$Prefix = '', [int]$TimeoutSec = 25, [int]$SpeedBytes = 5000000, [int]$UploadBytes = 2000000)
    $sv = Split-WarpServer $Endpoint
    Invoke-WarpCli -Arguments @('disconnect') | Out-Null
    Invoke-WarpCli -Arguments @('tunnel', 'protocol', 'set', $sv.Protocol) | Out-Null
    if ($sv.Protocol -eq 'MASQUE') { Invoke-WarpCli -Arguments @('tunnel', 'masque-options', 'set', 'h2-only') | Out-Null }
    Invoke-WarpCli -Arguments @('tunnel', 'endpoint', 'set', $sv.Endpoint) | Out-Null
    Invoke-WarpCli -Arguments @('connect') | Out-Null
    $w = Wait-WarpConnected -TimeoutSec $TimeoutSec
    $ms = $null; $tun = $null; $mbps = $null; $up = $null; $pl = $null; $tloss = $null
    if ($w.Ok) {
        $null = Get-WebLatencyMs             # the first call also waits for DNS
        $ms = Get-WebLatencyMs
        $pl = Measure-WarpPingLoss
        if ($SpeedBytes -gt 0) { $mbps = Measure-WarpSpeed -Bytes $SpeedBytes -MaxTimeSec 12 }
        if ($UploadBytes -gt 0) { $up = Measure-WarpUpload -Bytes $UploadBytes -MaxTimeSec 12 }
        $st = Get-WarpTunnelStats            # read last: the estimate is too high in the first seconds
        if ($st.Latency -match '(\d+)') { $tun = [int]$Matches[1] }
        if ($st.Loss -match '([\d.]+)') { $tloss = [double]$Matches[1] }
    }
    $res = [pscustomobject]@{
        Endpoint = $Endpoint; Protocol = $sv.Protocol; Ok = $w.Ok; ConnectSec = $w.Seconds; TunnelMs = $tun; LatencyMs = $ms; Mbps = $mbps
        UpMbps = $up; PingMs = $(if ($pl) { $pl.PingMs } else { $null }); LossPct = $(if ($pl) { $pl.LossPct } else { $null }); TunnelLossPct = $tloss
        Colo = $(if ($w.Trace) { $w.Trace.Colo } else { '' }); Loc = $(if ($w.Trace) { $w.Trace.Loc } else { '' })
        Reason = $w.Reason; Tested = (Get-Date -Format 's')
    }
    $name = Format-WarpServer $Endpoint
    $msg = if ($res.Ok) { '{0}OK   {1,-30} down {2} / up {3} Mbps  ping {4} ms  loss {5}%  web {6} ms  {7}' -f $Prefix, $name, $mbps, $up, $res.PingMs, $res.LossPct, $ms, $res.Colo } else { '{0}FAIL {1,-30} {2}' -f $Prefix, $name, $res.Reason }
    Write-PanelLog -Queue $Queue -Message $msg
    return $res
}

function Test-WarpReach {
    # Quick check WITHOUT the VPN (WARP must be off): TCP connect + TLS handshake, with the name the WARP app uses,
    # to many MASQUE servers at once. Shows which ones your line reaches and how fast. Takes a few seconds.
    param([Parameter(Mandatory)][string[]]$Endpoints, [int]$TimeoutMs = 3000, [int]$Parallel = 32)
    $probe = {
        param([string]$Ep, [int]$Timeout)
        $hostName, $port = $Ep -split ':'
        $r = [ordered]@{ Endpoint = $Ep; Ok = $false; TcpMs = $null; TlsMs = $null }
        $c = New-Object System.Net.Sockets.TcpClient
        try {
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $t = $c.ConnectAsync($hostName, [int]$port)
            if ($t.Wait($Timeout) -and $c.Connected) {
                $r.TcpMs = [int]$sw.ElapsedMilliseconds
                $ns = $c.GetStream(); $ns.ReadTimeout = $Timeout; $ns.WriteTimeout = $Timeout
                $ssl = New-Object System.Net.Security.SslStream($ns, $false, ([System.Net.Security.RemoteCertificateValidationCallback] { $true }))
                $sw.Restart()
                $ssl.AuthenticateAsClient('consumer-masque.cloudflareclient.com')
                $r.TlsMs = [int]$sw.ElapsedMilliseconds
                $r.Ok = $true
                $ssl.Dispose()
            }
        }
        catch { }
        finally { $c.Close() }
        [pscustomobject]$r
    }
    $pool = [runspacefactory]::CreateRunspacePool(1, $Parallel)
    $pool.Open()
    $jobs = @()
    try {
        foreach ($e in $Endpoints) {
            $ps = [powershell]::Create(); $ps.RunspacePool = $pool
            [void]$ps.AddScript($probe).AddArgument($e).AddArgument($TimeoutMs)
            $jobs += [pscustomobject]@{ PS = $ps; Handle = $ps.BeginInvoke() }
        }
        foreach ($j in $jobs) { try { $j.PS.EndInvoke($j.Handle) } catch { } }
    }
    finally {
        foreach ($j in $jobs) { $j.PS.Dispose() }
        $pool.Close(); $pool.Dispose()
    }
}

function Find-WarpBestEndpoint {
    # Tests EVERY server in the list, one by one: connect, then download, upload, ping and packet loss.
    # WireGuard servers go first (on Pakistani lines they land in Cloudflare Karachi), MASQUE after.
    # Every result is saved at once, so a stopped test keeps what it found. At the end the best server
    # (lowest loss group first, then fastest download, then lowest ping) is applied and connected.
    param([Parameter(Mandatory)][string[]]$Endpoints, $Queue)
    $before = Get-WarpCurrentServer
    Set-WarpTestLock
    try {
        Invoke-WarpCli -Arguments @('disconnect') | Out-Null
        Invoke-WarpCli -Arguments @('mode', 'warp') | Out-Null
        $all = @(@($Endpoints | Where-Object { $_ -like 'wg:*' }) + @($Endpoints | Where-Object { $_ -notlike 'wg:*' }))
        $results = @()
        $n = 0
        Write-PanelLog -Queue $Queue -Message ('Testing all {0} servers: download, upload, ping and loss (about 30-45 s each, Stop keeps the results)...' -f $all.Count)
        foreach ($e in $all) {
            $n++
            Set-WarpTestLock          # keep the lock fresh on long runs
            $r = Test-WarpEndpoint -Endpoint $e -Queue $Queue -Prefix ('[{0}/{1}] ' -f $n, $all.Count)
            $results += $r
            Save-WarpEndpointResults -Results @($r)
        }
        if ($results.Count) {
            $csv = Join-Path (Get-WarpPanelDataDir) ('endpoint_test_{0}.csv' -f (Get-Date -Format 'yyyy-MM-dd_HHmm'))
            $results | Export-Csv $csv -NoTypeInformation
        }
        $ok = @($results | Where-Object { $_.Ok } | Sort-Object @{ e = { if ($_.LossPct -gt 5) { 1 } else { 0 } } }, @{ e = { [double]$_.Mbps }; Descending = $true }, @{ e = { if ($_.PingMs) { $_.PingMs } else { 99999 } } })
        if ($ok.Count) {
            $b = $ok[0]
            Write-PanelLog -Queue $Queue -Message ('Best: {0} - down {1} / up {2} Mbps, ping {3} ms, loss {4}% ({5} of {6} worked). Connecting...' -f (Format-WarpServer $b.Endpoint), $b.Mbps, $b.UpMbps, $b.PingMs, $b.LossPct, $ok.Count, $results.Count)
            Set-WarpPakistanFix -Endpoint $b.Endpoint -Queue $Queue | Out-Null
            return $b.Endpoint
        }
        Write-PanelLog -Queue $Queue -Message 'No server worked. Going back to the previous one (WARP stays off).'
        Invoke-WarpCli -Arguments @('disconnect') | Out-Null
        if ($before) { Set-WarpPakistanFix -Endpoint $before -NoConnect -Queue $Queue | Out-Null }
        return $null
    }
    finally { Set-WarpTestLock -Clear }
}

function Add-WarpHistory {
    # One line per watchdog check: time + ok / off / problem / fix / fail / test. Feeds the 24-hour strip.
    param([Parameter(Mandatory)][ValidateSet('ok', 'off', 'problem', 'fix', 'fail', 'test')][string]$State)
    $f = Join-Path (Get-WarpPanelDataDir) 'history.csv'
    Add-Content $f ('{0},{1}' -f (Get-Date -Format 'yyyy-MM-ddTHH:mm'), $State)
    if ((Get-Item $f).Length -gt 150KB) { $keep = @(Get-Content $f -Tail 4400); Set-Content $f $keep }  # read fully first: piping into the same file locks it
}

function Get-WarpHistorySlots {
    # Last N hours in equal slots. Slot = fail / warn (problem, fix, test) / ok / off / none.
    param([int]$Hours = 24, [int]$Slots = 48)
    $f = Join-Path (Get-WarpPanelDataDir) 'history.csv'
    $start = (Get-Date).AddHours(-$Hours)
    $span = $Hours * 60 / $Slots
    $bins = @(for ($i = 0; $i -lt $Slots; $i++) { @{} })
    $n = @{ ok = 0; fix = 0; problem = 0; fail = 0 }
    if (Test-Path $f) {
        foreach ($l in Get-Content $f) {
            $p = $l.Split(',')
            if ($p.Count -lt 2) { continue }
            $t = [datetime]::MinValue
            if (-not [datetime]::TryParseExact($p[0], 'yyyy-MM-ddTHH:mm', [System.Globalization.CultureInfo]::InvariantCulture, 0, [ref]$t)) { continue }
            if ($t -lt $start) { continue }
            $i = [int][math]::Floor(($t - $start).TotalMinutes / $span)
            if ($i -ge $Slots) { $i = $Slots - 1 }
            $bins[$i][$p[1]] = 1 + [int]$bins[$i][$p[1]]
            if ($n.ContainsKey($p[1])) { $n[$p[1]]++ }
        }
    }
    $out = foreach ($b in $bins) {
        if ($b['fail']) { 'fail' } elseif ($b['fix'] -or $b['problem'] -or $b['test']) { 'warn' } elseif ($b['ok']) { 'ok' } elseif ($b['off']) { 'off' } else { 'none' }
    }
    $den = $n.ok + $n.fix + $n.problem + $n.fail
    [pscustomobject]@{ Slots = @($out); Fixes = $n.fix; UpPct = $(if ($den) { [int][math]::Round(100 * ($n.ok + $n.fix) / $den) } else { $null }) }
}

function Get-WarpFamilies {
    # Cloudflare 1.1.1.1 for Families: off (1.1.1.1), malware (1.1.1.2), full = malware + adult (1.1.1.3).
    $r = Invoke-WarpCli -Arguments @('settings')
    if ($r.Output -match 'Resolve via:.*1\.1\.1\.3|family\.cloudflare-dns') { return 'full' }
    if ($r.Output -match 'Resolve via:.*1\.1\.1\.2|security\.cloudflare-dns') { return 'malware' }
    return 'off'
}

function Set-WarpFamilies {
    param([Parameter(Mandatory)][ValidateSet('off', 'malware', 'full')][string]$Mode, $Queue)
    Invoke-WarpCli -Arguments @('dns', 'families', $Mode) -Queue $Queue
}

Export-ModuleMember -Function *
