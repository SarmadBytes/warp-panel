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
            PingMs   = $(if ($ok -and $r.TunnelMs) { [int]$r.TunnelMs } else { $null })
            WebMs    = $(if ($ok -and $r.LatencyMs) { [int]$r.LatencyMs } else { $null })
            Mbps     = $(if ($ok -and $null -ne $r.Mbps -and "$($r.Mbps)" -ne '') { [double]$r.Mbps } else { $null })
        }
    }
    return @($rows | Sort-Object Rank, @{ e = { if ($null -ne $_.Mbps) { -1 * $_.Mbps } else { 0 } } }, @{ e = { if ($_.PingMs) { $_.PingMs } else { 99999 } } }, @{ e = { if ($_.WebMs) { $_.WebMs } else { 99999 } } }, Index)
}

function Format-WarpEndpointLabel {
    param($Row)
    $name = Format-WarpServer $Row.Endpoint
    if (-not $Row.Tested) { return ('{0}   not tested' -f $name) }
    if (-not $Row.Ok) { return ('{0}   failed' -f $name) }
    $speed = if ($null -ne $Row.Mbps) { '{0} Mbps - ' -f $Row.Mbps } else { '' }
    return ('{0}   {1}ping {2} ms - web {3} ms' -f $name, $speed, $Row.PingMs, $Row.WebMs)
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
    # Applies one server, waits for real traffic, measures page response, download speed and tunnel ping.
    # Leaves WARP connected on that server.
    param([Parameter(Mandatory)][string]$Endpoint, $Queue, [string]$Prefix = '', [int]$TimeoutSec = 25, [int]$SpeedBytes = 3000000)
    $sv = Split-WarpServer $Endpoint
    Invoke-WarpCli -Arguments @('disconnect') | Out-Null
    Invoke-WarpCli -Arguments @('tunnel', 'protocol', 'set', $sv.Protocol) | Out-Null
    if ($sv.Protocol -eq 'MASQUE') { Invoke-WarpCli -Arguments @('tunnel', 'masque-options', 'set', 'h2-only') | Out-Null }
    Invoke-WarpCli -Arguments @('tunnel', 'endpoint', 'set', $sv.Endpoint) | Out-Null
    Invoke-WarpCli -Arguments @('connect') | Out-Null
    $w = Wait-WarpConnected -TimeoutSec $TimeoutSec
    $ms = $null; $tun = $null; $mbps = $null
    if ($w.Ok) {
        $null = Get-WebLatencyMs             # the first call also waits for DNS
        $ms = Get-WebLatencyMs
        if ($SpeedBytes -gt 0) { $mbps = Measure-WarpSpeed -Bytes $SpeedBytes -MaxTimeSec 10 }
        $tun = Get-WarpTunnelLatencyMs       # read last: the estimate is too high in the first seconds
    }
    $res = [pscustomobject]@{
        Endpoint = $Endpoint; Protocol = $sv.Protocol; Ok = $w.Ok; ConnectSec = $w.Seconds; TunnelMs = $tun; LatencyMs = $ms; Mbps = $mbps
        Colo = $(if ($w.Trace) { $w.Trace.Colo } else { '' }); Loc = $(if ($w.Trace) { $w.Trace.Loc } else { '' })
        Reason = $w.Reason; Tested = (Get-Date -Format 's')
    }
    $name = Format-WarpServer $Endpoint
    $msg = if ($res.Ok) { '{0}OK   {1,-30} {2,5} Mbps  ping {3,4} ms  web {4,5} ms  {5} {6}' -f $Prefix, $name, $mbps, $tun, $ms, $res.Colo, $res.Loc } else { '{0}FAIL {1,-30} {2}' -f $Prefix, $name, $res.Reason }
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
    # 1) WireGuard servers first (on Pakistani lines they land in Cloudflare Karachi): real test of the first few.
    # 2) MASQUE servers only if no WireGuard server gave GoodMbps: quick TLS check of all of them with WARP off
    #    (a few seconds), then a real test of the fastest few.
    # 3) Applies the fastest server and connects. Every result is saved at once, so a stopped test keeps them.
    param([Parameter(Mandatory)][string[]]$Endpoints, $Queue, [int]$MaxWireGuard = 4, [int]$MaxMasque = 3, [double]$GoodMbps = 5)
    $before = Get-WarpCurrentServer
    Set-WarpTestLock
    try {
        Invoke-WarpCli -Arguments @('disconnect') | Out-Null
        Invoke-WarpCli -Arguments @('mode', 'warp') | Out-Null
        $wg = @($Endpoints | Where-Object { $_ -like 'wg:*' } | Select-Object -First $MaxWireGuard)
        $mq = @($Endpoints | Where-Object { $_ -notlike 'wg:*' })
        $planned = $wg.Count + [math]::Min($MaxMasque, $mq.Count)
        $results = @()
        $n = 0
        if ($wg.Count) { Write-PanelLog -Queue $Queue -Message ('Step 1: testing {0} WireGuard servers (about 10-20 s each)...' -f $wg.Count) }
        foreach ($e in $wg) {
            $n++
            $r = Test-WarpEndpoint -Endpoint $e -Queue $Queue -Prefix ('[{0}/{1}] ' -f $n, $planned)
            $results += $r
            Save-WarpEndpointResults -Results @($r)
        }
        $goodWg = @($results | Where-Object { $_.Ok -and $_.Mbps -ge $GoodMbps })
        if ($mq.Count -and $goodWg.Count) {
            Write-PanelLog -Queue $Queue -Message ('WireGuard works well (up to {0} Mbps) - skipping the slower MASQUE servers.' -f ($goodWg | Measure-Object Mbps -Maximum).Maximum)
        }
        elseif ($mq.Count) {
            Invoke-WarpCli -Arguments @('disconnect') | Out-Null
            Write-PanelLog -Queue $Queue -Message ('Step 2: quick check of {0} MASQUE servers (WARP off, a few seconds)...' -f $mq.Count)
            $up = @(Test-WarpReach -Endpoints $mq | Where-Object { $_.Ok } | Sort-Object { $_.TcpMs + $_.TlsMs })
            $pick = @($up | Select-Object -First $MaxMasque | ForEach-Object { $_.Endpoint })
            if (-not $pick.Count) { $pick = @($mq | Select-Object -First $MaxMasque) }
            Write-PanelLog -Queue $Queue -Message ('{0} of {1} answered. Real test of {2}...' -f $up.Count, $mq.Count, $pick.Count)
            foreach ($e in $pick) {
                $n++
                $r = Test-WarpEndpoint -Endpoint $e -Queue $Queue -Prefix ('[{0}/{1}] ' -f $n, $planned)
                $results += $r
                Save-WarpEndpointResults -Results @($r)
            }
        }
        if ($results.Count) {
            $csv = Join-Path (Get-WarpPanelDataDir) ('endpoint_test_{0}.csv' -f (Get-Date -Format 'yyyy-MM-dd_HHmm'))
            $results | Export-Csv $csv -NoTypeInformation
        }
        $ok = @($results | Where-Object { $_.Ok } | Sort-Object @{ e = { [double]$_.Mbps }; Descending = $true }, @{ e = { if ($_.LatencyMs) { $_.LatencyMs } else { 99999 } } })
        if ($ok.Count) {
            $b = $ok[0]
            Write-PanelLog -Queue $Queue -Message ('Best: {0} - {1} Mbps, ping {2} ms ({3} of {4} worked). Connecting...' -f (Format-WarpServer $b.Endpoint), $b.Mbps, $b.TunnelMs, $ok.Count, $results.Count)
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
    if ((Get-Item $f).Length -gt 150KB) { Get-Content $f -Tail 4400 | Set-Content $f }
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
