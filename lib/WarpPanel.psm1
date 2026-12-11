# WarpPanel.psm1 - shared functions for WARP Panel (GUI, watchdog, endpoint tester).
# Wraps warp-cli.exe, measures endpoint performance and persists panel state.
# Prefixes: wg: = WireGuard, h3: = MASQUE HTTP/3, auto: = MASQUE with fallback.
# An unprefixed socket uses MASQUE HTTP/2. IPv6 sockets use brackets.
# Works on Windows PowerShell 5.1 and PowerShell 7+.

$script:CliPath = $null
$script:DataDir = if ($env:WARP_PANEL_DATA_DIR) { [IO.Path]::GetFullPath($env:WARP_PANEL_DATA_DIR) } else { Join-Path $env:LOCALAPPDATA 'WarpPanel' }

function Get-WarpPanelDataDir {
    if (-not (Test-Path $script:DataDir)) { New-Item -ItemType Directory -Force $script:DataDir | Out-Null }
    return $script:DataDir
}

function Write-WarpJson {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Value)
    $temp = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [IO.File]::WriteAllText($temp, ($Value | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding $false))
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temp, $Path, [NullString]::Value) }
        else { [IO.File]::Move($temp, $Path) }
    } finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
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

function ConvertTo-WarpArgument([string]$Value) {
    if ($Value -match '^[a-zA-Z0-9_:./+-]+$') { return $Value }
    # Windows doubles backslashes before an embedded quote or the closing quote.
    '"' + (($Value -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"'
}

function Invoke-WarpCli {
    # Runs warp-cli with the given arguments and returns command, output and exit code.
    param([Parameter(Mandatory)][string[]]$Arguments, $Queue, [ValidateRange(1,3600)][int]$TimeoutSec = 20)
    $remaining = Get-WarpRemainingSeconds
    if ($remaining -lt 1) { throw 'Time limit reached.' }
    $TimeoutSec = [math]::Min($TimeoutSec,[int]$remaining)
    $cli = Get-WarpCliPath
    $p = [Diagnostics.Process]::new()
    $info = $p.StartInfo
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $info.RedirectStandardError = $true
    $info.FileName = $cli
    $info.Arguments = ($Arguments | ForEach-Object { ConvertTo-WarpArgument $_ }) -join ' '
    if ($cli -match '\.(cmd|bat)$') {
        # Batch files are offline fixtures only. Never expand shell syntax in diagnostics.
        if ($Arguments -match '["%!\r\n]' -or $cli -match '[%!"]') { throw 'Unsupported batch argument.' }
        $info.FileName = Join-Path $env:SystemRoot 'System32\cmd.exe'
        $info.Arguments = '/d /c ""' + $cli + '" ' + $info.Arguments + '"'
    }
    try {
        [void]$p.Start()
        $stdout = $p.StandardOutput.ReadToEndAsync()
        $stderr = $p.StandardError.ReadToEndAsync()
        $timer = [Diagnostics.Stopwatch]::StartNew()
        $limit = $TimeoutSec * 1000
        $exited = $p.WaitForExit($limit)
        # A batch child may still hold both pipe handles after cmd exits.
        if ($exited -and [Threading.Tasks.Task]::WaitAll(@($stdout,$stderr), [int][math]::Max(0L, $limit - $timer.ElapsedMilliseconds))) {
            $code = $p.ExitCode
            $text = ($stdout.Result + [Environment]::NewLine + $stderr.Result).Trim()
        } else {
            if (-not $exited) { try { $p.Kill() } catch [InvalidOperationException] {} }
            $code = 124
            $text = "warp-cli did not answer within $TimeoutSec s."
        }
    } finally { $p.Dispose() }
    if ($null -ne $Queue) {
        Write-PanelLog -Queue $Queue -Message ('> warp-cli ' + ($Arguments -join ' '))
        foreach ($l in ($text -split "`r?`n")) { if ($l.Trim()) { Write-PanelLog -Queue $Queue -Message ('  ' + $l.TrimEnd()) } }
    }
    [pscustomobject]@{ Command = ($Arguments -join ' '); Output = $text; ExitCode = $code }
}

function Invoke-WarpCliChecked {
    param([Parameter(Mandatory)][string[]]$Arguments, $Queue, [switch]$Watchdog)
    if ($Watchdog -and ((Test-WarpPause) -or (Test-WarpTestLock))) { throw 'User action interrupted auto-fix.' }
    $r = Invoke-WarpCli -Arguments $Arguments -Queue $Queue
    if ($r.ExitCode -ne 0) { throw ("warp-cli {0} failed ({1}): {2}" -f ($Arguments -join ' '), $r.ExitCode, $r.Output) }
    return $r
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
    $r = Invoke-WarpCliChecked -Arguments @('settings')
    $o = [ordered]@{ Mode = ''; Protocol = ''; MasqueHttp = ''; Endpoint = ''; ProtocolDefault = $false; HttpDefault = $false; ModeDefault = $false }
    if ($r.Output -match '(?im)^(?:\(([^)]+)\)\s*)?Mode:\s*(\S+)') { $o.Mode = $Matches[2]; $o.ModeDefault = $Matches[1] -match 'default|not set' }
    if ($r.Output -match '(?im)^(?:\(([^)]+)\)\s*)?WARP tunnel protocol:\s*(\S+)') { $o.Protocol = $Matches[2]; $o.ProtocolDefault = $Matches[1] -match 'default|not set' }
    if ($r.Output -match '(?im)^\s*HTTP Version:[ \t]*([^\r\n]+)') { $o.MasqueHttp = $Matches[1].Trim() }
    $o.HttpDefault = $r.Output -match '(?im)^\((?:default[^)]*|not set)\)\s*MASQUE Protocol Settings:'
    if ($r.Output -match '(?im)Override WARP endpoint:[ \t]*(\S+)') { $o.Endpoint = $Matches[1] }
    if (-not $o.Mode -or -not $o.Protocol) { throw 'Could not read the WARP mode and protocol from settings.' }
    [pscustomobject]$o
}

function Get-WarpHttpOption {
    param([string]$MasqueHttp)
    switch -Regex ($MasqueHttp) {
        'fallback|HTTP/3.*HTTP/2' { return 'h3-with-h2-fallback' }
        'HTTP/3|h3-only' { return 'h3-only' }
        'HTTP/2|h2-only' { return 'h2-only' }
        default { return '' }
    }
}

function Get-WarpModeOption {
    param([string]$Mode)
    switch -Regex ($Mode) {
        '^(warp\+?doh|warpwithdoh|warpwithdnsoverhttps)$' { return 'warp+doh' }
        '^tunnel[_-]?only$' { return 'tunnel_only' }
        '^(warp|doh|proxy|dot)$' { return $Mode.ToLowerInvariant() }
        '^dnsoverhttps$' { return 'doh' }
        '^dnsovertls$' { return 'dot' }
        '^warpproxy$' { return 'proxy' }
        '^(warp\+?dot|warpwithdot|warpwithdnsovertls)$' { return 'warp+dot' }
        default { throw "Cannot restore unrecognized WARP mode '$Mode'." }
    }
}

function Test-WarpTunnelMode {
    param([string]$Mode)
    try { (Get-WarpModeOption $Mode) -in 'warp','warp+doh','warp+dot','tunnel_only' }
    catch { $false }
}

function Restore-WarpConfig {
    # Treat each setting independently. Even a partial restore may carry traffic.
    param([Parameter(Mandatory)]$Config, $Queue, [switch]$Reconnect, [switch]$RestoreMode)
    $failures = @()
    $mode = if ($RestoreMode) {
        try { Get-WarpModeOption $Config.Mode } catch { $failures += $_.Exception.Message }
    }
    $http = Get-WarpHttpOption $Config.MasqueHttp
    if (-not $Config.HttpDefault -and -not $http) { $failures += 'Unknown MASQUE option.' }
    $commands = @(
        ,@('disconnect')
        if ($Config.ProtocolDefault) { ,@('tunnel','protocol','reset') } else { ,@('tunnel','protocol','set',$Config.Protocol) }
        if ($Config.HttpDefault) { ,@('tunnel','masque-options','reset') } elseif ($http) { ,@('tunnel','masque-options','set',$http) }
        if ($Config.Endpoint) { ,@('tunnel','endpoint','set',$Config.Endpoint) } else { ,@('tunnel','endpoint','reset') }
        if ($mode) { ,@('mode',$mode) }
        if ($Reconnect) { ,@('connect') }
    )
    foreach ($a in $commands) {
        try { Invoke-WarpCliChecked -Arguments $a -Queue $Queue | Out-Null }
        catch { $failures += $_.Exception.Message }
    }
    foreach ($failure in $failures) { Write-PanelLog -Queue $Queue -Message "Restore: $failure" }
    $endpoint = ConvertTo-WarpServerId $Config.Protocol $Config.Endpoint $Config.MasqueHttp
    if ($Reconnect) {
        try { $check = Wait-WarpConnected -TimeoutSec 30 }
        catch { $check = @{ Ok=$false; Reason=$_.Exception.Message } }
        if ($check.Ok) {
            if ($failures.Count) { try { $endpoint = Get-WarpCurrentServer } catch { $endpoint = '' } }
        } else {
            $failures += $check.Reason
            $endpoint = $null
            if (-not (Test-WarpPause) -and (Test-WarpTunnelMode $Config.Mode)) {
                $routes = @(Get-WarpSortedEndpoints -RepoRoot (Split-Path $PSScriptRoot) | Select-Object -First 3 -ExpandProperty Endpoint)
                if ($routes.Count) { $endpoint = Connect-WarpFailover -Endpoints $routes -Queue $Queue -TimeoutSec 20 -NoRetry }
            }
            if (-not $endpoint) { throw ('Could not verify restored traffic. ' + ($failures -join '; ')) }
        }
    } elseif ($failures.Count) { throw ($failures -join '; ') }
    [pscustomobject]@{ Ok=$true; Endpoint=$endpoint; Reason=($failures -join '; ') }
}

function Split-WarpServer {
    param([Parameter(Mandatory)][string]$Server)
    $pattern = '^(?:(wg|h3|auto):)?(\[[a-fA-F0-9:]+\]|\d{1,3}(?:\.\d{1,3}){3}):([0-9]{1,5})$'
    if ($Server.Trim() -notmatch $pattern) { throw "Invalid WARP endpoint '$Server'." }
    $tag = [string]$Matches[1]; $address = $Matches[2]; $port = [int]$Matches[3]
    $ip = $null
    if ($port -lt 1 -or $port -gt 65535 -or -not [Net.IPAddress]::TryParse($address.Trim('[',']'), [ref]$ip)) { throw "Invalid WARP endpoint '$Server'." }
    if ($ip.AddressFamily -eq 'InterNetworkV6') { $address = '[' + $ip.ToString() + ']' }
    elseif ($address -ne $ip.ToString()) { throw "Use dotted decimal IPv4 in '$Server'." }
    $endpoint = '{0}:{1}' -f $address, $port
    $option = switch ($tag) { wg { '' } h3 { 'h3-only' } auto { 'h3-with-h2-fallback' } default { 'h2-only' } }
    [pscustomobject]@{
        Id = $(if ($tag) { $tag.ToLowerInvariant() + ':' + $endpoint } else { $endpoint })
        Endpoint = $endpoint; Address = $ip.ToString(); Port = $port; HttpOption = $option
        Protocol = $(if ($tag -eq 'wg') { 'WireGuard' } else { 'MASQUE' })
    }
}

function ConvertTo-WarpServerId {
    param([string]$Protocol, [string]$Endpoint, [string]$MasqueHttp)
    if (-not $Endpoint) { return '' }
    if ($Protocol -eq 'WireGuard') { return 'wg:' + $Endpoint }
    switch (Get-WarpHttpOption $MasqueHttp) {
        'h3-only' { return 'h3:' + $Endpoint }
        'h3-with-h2-fallback' { return 'auto:' + $Endpoint }
        default { return $Endpoint }
    }
}

function Get-WarpCurrentServer {
    # The server id WARP is set to now (protocol + endpoint override), or '' when WARP picks its own server.
    $c = Get-WarpConfig
    return (ConvertTo-WarpServerId -Protocol $c.Protocol -Endpoint $c.Endpoint -MasqueHttp $c.MasqueHttp)
}

function Format-WarpServer {
    # Readable name: 'WireGuard 188.114.96.1:2408' / 'MASQUE 162.159.198.27:443'.
    param([string]$Server)
    if (-not $Server) { return 'Automatic server' }
    $s = Split-WarpServer $Server
    if ($s.Protocol -eq 'WireGuard') { return ('WireGuard ' + $s.Endpoint) }
    $label = switch ($s.HttpOption) { 'h3-only' { 'H3' } 'h2-only' { 'H2' } default { 'auto' } }
    return ('MASQUE {0} {1}' -f $label, $s.Endpoint)
}

function Get-WarpTunnelStats {
    $r = Invoke-WarpCli -Arguments @('tunnel', 'stats')
    $o = [ordered]@{ Transport = ''; Endpoint = ''; Peers = @(); Latency = ''; Loss = ''; Colo = ''; Sent = ''; Received = '' }
    if ($r.Output -match 'Tunnel Protocol:\s*(.+)') { $o.Transport = $Matches[1].Trim() }
    if ($r.Output -match 'Sent:\s*([^;\r\n]+);\s*Received:\s*(\S+)') { $o.Sent = $Matches[1].Trim(); $o.Received = $Matches[2].Trim() }
    if ($r.ExitCode -ne 0) { return [pscustomobject]$o }
    if ($r.Output -match '(?im)^Endpoints:[ \t]*([^\r\n]+)') {
        $o.Peers = @($Matches[1] -split ',\s*' | ForEach-Object { $_.Trim() })
        $o.Endpoint = $o.Peers[0]
    }
    if ($r.Output -match 'Estimated latency:\s*(\S+)') { $o.Latency = $Matches[1] }
    if ($r.Output -match 'Estimated loss:\s*(\S+)') { $o.Loss = $Matches[1] }
    if ($r.Output -match 'Colo:\s*(\w+)') { $o.Colo = $Matches[1] }
    [pscustomobject]$o
}

function Invoke-WarpCurl {
    param([string[]]$Arguments)
    # Ignore local curlrc and proxy environment variables when proving the direct WARP route.
    $ErrorActionPreference = 'Continue'
    $output = & curl.exe -q --silent --fail --noproxy '*' @Arguments 2>$null
    if ($LASTEXITCODE -eq 0) { return (($output -join [Environment]::NewLine).Trim()) }
}

function Get-WarpTrace {
    param([ValidateRange(1,300)][int]$TimeoutSec = 8)
    $remaining = Get-WarpRemainingSeconds
    if ($remaining -lt 1) { throw 'Time limit reached.' }
    $TimeoutSec = [math]::Min($TimeoutSec,[int]$remaining)
    $t = Invoke-WarpCurl @('--max-time', $TimeoutSec, 'https://www.cloudflare.com/cdn-cgi/trace')
    $o = [ordered]@{ Warp = ''; Colo = ''; Loc = ''; Ip = ''; Ok = $false }
    foreach ($key in @('Warp', 'Colo', 'Loc', 'Ip')) {
        if ($t -match ('(?im)^' + $key + '=(\S+)\s*$')) { $o[$key] = $Matches[1] }
    }
    $o.Ok = $o.Warp -in @('on', 'plus')
    [pscustomobject]$o
}

function Get-WebLatencyMs {
    $v = Invoke-WarpCurl @('--max-time', '8', '-o', 'NUL', '-w', '%{http_code} %{time_starttransfer}', 'https://www.google.com/generate_204')
    if ($v -match '^204 ([\d.]+)$') { return [int][math]::Round(1000 * [double]$Matches[1]) }
}

function Invoke-WarpCurlTransfers {
    # Runs curl.exe with parallel transfers. Returns one row per transfer from curl's write-out,
    # including transfers that --max-time ended (a time-capped test ends them on purpose).
    param([string[]]$Arguments)
    $ErrorActionPreference = 'Continue'
    $format = '%{size_download} %{size_upload} %{time_pretransfer} %{time_starttransfer} %{time_total} %{http_code}\n'
    $out = & curl.exe -q --silent --noproxy '*' -w $format @Arguments 2>$null
    @($out | Where-Object { $_ -match '^\d+ \d+ [\d.]+ [\d.]+ [\d.]+ \d+$' } | ForEach-Object {
        $p = $_ -split ' '
        [pscustomobject]@{ Down = [double]$p[0]; Up = [double]$p[1]; Pre = [double]$p[2]; First = [double]$p[3]; Total = [double]$p[4]; Code = [int]$p[5] }
    })
}

function Get-WarpTransferMbps {
    # Total bytes of all streams / time from the first byte (download) or the first request (upload)
    # to the end of the last stream. Excludes DNS, TCP and TLS set-up, like speed.cloudflare.com.
    param([object[]]$Rows, [ValidateSet('Down','Up')][string]$Direction)
    $ok = @($Rows | Where-Object { $_.Code -ge 100 -and $_.Code -lt 400 })
    if (-not $ok.Count) { return $null }
    if ($Direction -eq 'Down') { $bytes = ($ok | Measure-Object Down -Sum).Sum; $start = ($ok | Where-Object First -gt 0 | Measure-Object First -Minimum).Minimum }
    else { $bytes = ($ok | Measure-Object Up -Sum).Sum; $start = ($ok | Measure-Object Pre -Minimum).Minimum }
    $end = ($ok | Measure-Object Total -Maximum).Maximum
    if ($null -eq $start -or $bytes -lt 250000 -or ($end - $start) -le 0.25) { return $null }
    [math]::Round($bytes * 8 / 1e6 / ($end - $start), 1)
}

function Measure-WarpSpeed {
    # Download speed in Mbps through whatever route is active: parallel streams from Cloudflare's speed test
    # for a fixed time. v3 replaced the single 5-10 MB download, which read 15-30% low (TCP start + TLS set-up).
    param([ValidateRange(1,16)][int]$Streams = 4, [ValidateRange(2,60)][int]$Seconds = 6)
    $urls = foreach ($i in 1..$Streams) { '-o'; 'NUL'; "https://speed.cloudflare.com/__down?bytes=50000000&s=$i" }
    $rows = Invoke-WarpCurlTransfers (@('-Z', '--parallel-immediate', '--parallel-max', "$Streams", '--max-time', "$Seconds") + @($urls))
    Get-WarpTransferMbps -Rows $rows -Direction Down
}

function Measure-WarpUpload {
    # Upload speed in Mbps: parallel POSTs of a 16 MB random file for a fixed time (same method as the download).
    param([ValidateRange(1,16)][int]$Streams = 4, [ValidateRange(2,60)][int]$Seconds = 6)
    $f = Join-Path (Get-WarpPanelDataDir) 'upload-probe.bin'
    $size = 16000000
    if (-not (Test-Path -LiteralPath $f) -or (Get-Item -LiteralPath $f).Length -ne $size) {
        $buf = New-Object byte[] $size
        (New-Object Random).NextBytes($buf)
        $tmp = $f + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
        [IO.File]::WriteAllBytes($tmp, $buf)
        Move-Item -LiteralPath $tmp -Destination $f -Force
    }
    $urls = foreach ($i in 1..$Streams) { '-o'; 'NUL'; "https://speed.cloudflare.com/__up?s=$i" }
    $rows = Invoke-WarpCurlTransfers (@('-Z', '--parallel-immediate', '--parallel-max', "$Streams", '--max-time', "$Seconds",
        '-H', 'Content-Type: application/octet-stream', '--data-binary', ('@' + $f)) + @($urls))
    Get-WarpTransferMbps -Rows $rows -Direction Up
}

function Measure-WarpDirect {
    # Measures the line WITHOUT WARP, with the same download / upload / ping method as the server test.
    # The caller disconnects WARP first. Throws if Cloudflare still sees WARP traffic.
    param($Queue, [ValidateRange(2,60)][int]$Seconds = 6)
    $tr = $null
    for ($i = 0; $i -lt 6; $i++) {
        $tr = Get-WarpTrace -TimeoutSec 5
        if ($tr.Warp -notin @('on', 'plus')) { break }
        Start-Sleep -Seconds 1
    }
    if ($tr.Warp -in @('on', 'plus')) { throw "WARP still carries traffic (warp=$($tr.Warp))." }
    $null = Get-WebLatencyMs
    $web = Get-WebLatencyMs
    $ping = Measure-WarpPingLoss -Count 10
    $down = Measure-WarpSpeed -Seconds $Seconds
    $up = Measure-WarpUpload -Seconds $Seconds
    $row = [pscustomobject][ordered]@{
        Mbps = $down; UpMbps = $up; PingMs = $ping.PingMs; LossPct = $ping.LossPct; LatencyMs = $web
        Colo = $tr.Colo; Tested = [datetime]::Now.ToString('o')
    }
    Write-PanelLog -Queue $Queue -Message ('Without WARP: down {0} / up {1} Mbps, ping {2} ms, loss {3}%.' -f $down, $up, $ping.PingMs, $ping.LossPct)
    return $row
}

function Measure-WarpPingLoss {
    # Pings a host through whatever route is active. Returns average ms of the replies and the loss in percent.
    param([string]$Target = '1.1.1.1', [ValidateRange(1,100)][int]$Count = 10, [int]$TimeoutMs = 1500)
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

function Test-WarpObservedRoute {
    param($Server, $Stats, $Config)
    # The installed client reports addresses without ports. Match the configured port as well.
    if ((ConvertTo-WarpServerId $Config.Protocol $Config.Endpoint $Config.MasqueHttp) -ne $Server.Id -or
        $Stats.Transport -notmatch [regex]::Escape($Server.Protocol)) { return $false }
    if ($Server.HttpOption -eq 'h2-only' -and $Stats.Transport -notmatch 'TCP|HTTP/2') { return $false }
    if ($Server.HttpOption -eq 'h3-only' -and $Stats.Transport -notmatch 'QUIC|UDP|HTTP/3') { return $false }
    foreach ($peer in @($Stats.Peers)) {
        if ($peer -eq $Server.Endpoint -or $peer.Trim('[',']') -eq $Server.Address) { return $true }
    }
    return $false
}

function Wait-WarpConnected {
    param([ValidateRange(1,600)][int]$TimeoutSec = 60, $Queue, $Server, [switch]$Watchdog)
    # Nested status, peer and settings calls share the same wait, even if the daemon stalls.
    $previousDeadline = $script:WaitDeadline
    $script:WaitDeadline = [datetime]::UtcNow.AddSeconds($TimeoutSec)
    try { Wait-WarpTraffic -TimeoutSec $TimeoutSec -Server $Server -Watchdog:$Watchdog }
    finally { $script:WaitDeadline = $previousDeadline }
}

function Wait-WarpTraffic {
    param([int]$TimeoutSec, $Server, [switch]$Watchdog)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $reason = ''
    while ($clock.Elapsed.TotalSeconds -lt $TimeoutSec) {
        if ($Watchdog -and ((Test-WarpPause) -or (Test-WarpTestLock))) { throw 'User action interrupted auto-fix.' }
        $s = Get-WarpStatus
        $reason = ($s.State + ' ' + $s.Reason).Trim()
        if ($clock.Elapsed.TotalSeconds -ge $TimeoutSec) { break }
        if ($s.State -eq 'Connected') {
            $secondsLeft = [math]::Max(1, [math]::Min(5, [math]::Ceiling($TimeoutSec - $clock.Elapsed.TotalSeconds)))
            $tr = Get-WarpTrace -TimeoutSec $secondsLeft
            if ($tr.Ok) {
                if (-not $Server -or (Test-WarpObservedRoute $Server (Get-WarpTunnelStats) (Get-WarpConfig))) {
                    return [pscustomobject]@{ Ok = $true; Seconds = [math]::Round($clock.Elapsed.TotalSeconds,1); Trace = $tr; Reason = '' }
                }
                $reason = 'Connected through a different peer or transport.'
            } else { $reason = 'Connected but no WARP trace.' }
        }
        $left = $TimeoutSec * 1000 - $clock.ElapsedMilliseconds
        if ($left -gt 0) { Start-Sleep -Milliseconds ([math]::Min(500L,$left)) }
    }
    [pscustomobject]@{ Ok = $false; Seconds = [math]::Round($clock.Elapsed.TotalSeconds,1); Trace = $null; Reason = $reason }
}

function Set-WarpPakistanFix {
    param([Parameter(Mandatory)][string]$Endpoint, [switch]$NoConnect, $Queue, [int]$TimeoutSec = 60, [switch]$NoRetry, [switch]$Watchdog)
    $sv = Split-WarpServer $Endpoint
    $options = @{ Queue = $Queue; Watchdog = $Watchdog }
    Invoke-WarpCliChecked @options -Arguments @('disconnect') | Out-Null
    Invoke-WarpCliChecked @options -Arguments @('tunnel', 'protocol', 'set', $sv.Protocol) | Out-Null
    if ($sv.HttpOption) { Invoke-WarpCliChecked @options -Arguments @('tunnel','masque-options','set',$sv.HttpOption) | Out-Null }
    Invoke-WarpCliChecked @options -Arguments @('tunnel','endpoint','set',$sv.Endpoint) | Out-Null
    if ($NoConnect) { return }
    Invoke-WarpCliChecked @options -Arguments @('connect') | Out-Null
    $w = Wait-WarpConnected @options -Server $sv -TimeoutSec $TimeoutSec
    if (-not $NoRetry -and -not $w.Ok) {
        Write-PanelLog -Queue $Queue -Message "One reconnect on $Endpoint after $($w.Reason)"
        Invoke-WarpCliChecked @options -Arguments @('disconnect') | Out-Null
        Start-Sleep -Milliseconds 750
        Invoke-WarpCliChecked @options -Arguments @('connect') | Out-Null
        $w = Wait-WarpConnected @options -Server $sv -TimeoutSec ([math]::Min(30,$TimeoutSec))
    }
    Write-PanelLog -Queue $Queue -Message $(if ($w.Ok) { "Verified $Endpoint via $($w.Trace.Colo)." } else { "Failed on $Endpoint. $($w.Reason)" })
    return $w
}

function Set-WarpEndpoint {
    # Change the server (id, see Split-WarpServer) and reconnect. Same as the fix; kept for the tests.
    param([Parameter(Mandatory)][string]$Endpoint, $Queue)
    return (Set-WarpPakistanFix -Endpoint $Endpoint -Queue $Queue)
}

function Reset-WarpDefaults {
    param($Queue)
    Invoke-WarpCliChecked -Arguments @('tunnel', 'endpoint', 'reset') -Queue $Queue | Out-Null
    Invoke-WarpCliChecked -Arguments @('tunnel', 'masque-options', 'reset') -Queue $Queue | Out-Null
    Invoke-WarpCliChecked -Arguments @('tunnel', 'protocol', 'reset') -Queue $Queue | Out-Null
    Write-PanelLog -Queue $Queue -Message 'Back to Cloudflare defaults (auto endpoint, HTTP/3 with HTTP/2 fallback).'
}

function Get-WarpEndpointList {
    [CmdletBinding()]
    param([string]$RepoRoot)
    $user = Join-Path (Get-WarpPanelDataDir) 'endpoints.json'
    $default = Join-Path $RepoRoot 'endpoints.json'
    foreach ($file in @($user, $default)) {
        if ($file -eq $user -and -not (Test-Path -LiteralPath $file)) { continue }
        try {
            $j = Get-Content -LiteralPath $file -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            $ids = @(foreach ($entry in $j.endpoints) {
                try { (Split-WarpServer -Server $entry).Id }
                catch {
                    if ($file -eq $default) { throw }
                    Write-Warning "Skipping invalid custom server: $($_.Exception.Message)"
                }
            })
            if (-not $ids.Count) { throw 'List is empty.' }
            return ($ids | Select-Object -Unique)
        } catch {
            if ($file -eq $default) { throw }
            Write-Warning "Ignoring invalid endpoint override. Using bundled list. $($_.Exception.Message)"
        }
    }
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
    # -Direct stores the latest "without WARP" measurement; otherwise the saved one is kept.
    param([object[]]$Results, [switch]$Complete, $Direct)
    $all = [ordered]@{}
    $old = Get-WarpEndpointResults
    if ($old) { foreach ($r in @($old.results)) { if ($r.Endpoint) { $all[[string]$r.Endpoint] = $r } } }
    foreach ($r in @($Results)) { if ($r.Endpoint) { $all[[string]$r.Endpoint] = $r } }
    $now = [datetime]::Now.ToString('o')
    $full = $null
    if ($Complete) { $full = $now }
    elseif ($old -and $old.fullTested -is [string]) { $full = $old.fullTested }
    elseif ($old -and $old.fullTested -is [datetime]) { $full = $old.fullTested.ToString('o') }
    $keepDirect = if ($Direct) { $Direct } elseif ($old -and $old.PSObject.Properties['direct']) { $old.direct } else { $null }
    Write-WarpJson -Path (Get-WarpResultsFile) -Value ([ordered]@{ tested = $now; fullTested = $full; direct = $keepDirect; results = @($all.Values) })
}

function Get-WarpDirectResult {
    # Latest "without WARP" measurement (speed test or full server test), or $null.
    $r = Get-WarpEndpointResults
    if ($r -and $r.PSObject.Properties['direct']) { return $r.direct }
    return $null
}

function Get-WarpEndpointResults {
    $f = Get-WarpResultsFile
    if (Test-Path $f) { try { return (Get-Content $f -Raw | ConvertFrom-Json) } catch { } }
    return $null
}

function Get-WarpResultsAgeHours {
    # Hours since the last full endpoint test, or $null if never tested on this machine.
    $r = Get-WarpEndpointResults
    if (-not $r.fullTested) { return $null }
    try { return ((Get-Date) - [datetime]$r.fullTested).TotalHours } catch { return $null }
}

function Test-WarpDailyDue {
    # -NightOnly: run only between 02:00 and 06:00 (the test cuts traffic for several minutes).
    param([bool]$Enabled, [string]$LegacyBaseline, [datetime]$Now = (Get-Date), [ValidateRange(1,168)][int]$MinHours = 24, [switch]$NightOnly)
    if (-not $Enabled -or (Test-WarpPause)) { return $false }
    if ($NightOnly -and ($Now.Hour -lt 2 -or $Now.Hour -ge 6)) { return $false }
    $results = Get-WarpEndpointResults
    $at = if ($results.fullTested) { $results.fullTested } else { $LegacyBaseline }
    if (-not $at) { return $false }
    try { return ($Now - [datetime]$at).TotalHours -ge $MinHours } catch { return $false }
}

function Get-WarpRouteHealth {
    param([string]$Endpoint)
    $path = Join-Path (Get-WarpPanelDataDir) 'route_health.json'
    $map = @{}
    if ([IO.File]::Exists($path)) {
        $json = Invoke-WarpFileRetry { [IO.File]::ReadAllText($path) }
        $data = $json | ConvertFrom-Json -ErrorAction Stop
        foreach ($p in $data.PSObject.Properties) { $map[$p.Name] = $p.Value }
    }
    if ($Endpoint) { return $map[$Endpoint] }
    $map
}

function Update-WarpRouteHealth {
    param([string]$Endpoint, [bool]$Ok, $ConnectSec, [datetime]$Now = (Get-Date), [switch]$HealthyCheck)
    if (-not $Endpoint) { return }
    $path = Join-Path (Get-WarpPanelDataDir) 'route_health.json'
    $lease = Open-WarpFileLease "$path.lock"
    try {
        $map = Get-WarpRouteHealth
        if (-not $map[$Endpoint]) {
            $map[$Endpoint] = [pscustomobject]@{ lastOk=$null; lastFail=$null; okCount=0; failCount=0; lastConnectSec=$null }
        }
        $row = $map[$Endpoint]
        if ($HealthyCheck -and $row.lastOk -and ($Now - [datetime]$row.lastOk).TotalMinutes -lt 10) { return }
        if ($Ok) { $row.lastOk = $Now.ToString('o'); $row.okCount++ }
        else { $row.lastFail = $Now.ToString('o'); $row.failCount++ }
        if ($null -ne $ConnectSec) { $row.lastConnectSec = $ConnectSec }
        Invoke-WarpFileRetry { Write-WarpJson $path $map }
    } finally { $lease.Dispose() }
}

function Save-WarpAttempt {
    # A storage failure must not undo a good connection.
    param([string]$Endpoint, $Result, $Queue, [string]$LogFile)
    try { Update-WarpRouteHealth $Endpoint ([bool]$Result.Ok) $Result.Seconds }
    catch { Write-PanelLog -Queue $Queue -File $LogFile -Message ('Route history unavailable: ' + $_.Exception.Message) }
}

function Get-WarpSortedEndpoints {
    [CmdletBinding()]
    param([string]$RepoRoot)
    $list = @(Get-WarpEndpointList -RepoRoot $RepoRoot)
    $res = Get-WarpEndpointResults
    $now = Get-Date
    try { $health = Get-WarpRouteHealth } catch { $health = @{} }
    $idx = 0
    $rows = foreach ($e in $list) {
        $idx++
        $r = $null
        if ($res) { $r = @($res.results | Where-Object { $_.Endpoint -eq $e }) | Select-Object -First 1 }
        $ok = [bool]($r -and $r.Ok)
        $h = $health[$e]
        $lastOk = if ($h.lastOk) { [datetime]$h.lastOk } elseif ($ok -and $r.Tested) { [datetime]$r.Tested }
        $lastFail = if ($h.lastFail) { [datetime]$h.lastFail } elseif ($r -and -not $ok -and $r.Tested) { [datetime]$r.Tested }
        $cooling = $lastFail -and $lastFail -gt $lastOk -and $lastFail -gt $now.AddHours(-1)
        $recent = $lastOk -and $lastOk -gt $now.AddDays(-1) -and $lastOk -ge $lastFail
        [pscustomobject]@{
            Endpoint = $e; Ok = $ok; Tested = [bool]$r; Index = $idx
            Protocol = (Split-WarpServer $e).Protocol
            LastOk   = $lastOk
            Rank     = $(if ($cooling) { 2 } elseif ($recent) { 0 } else { 1 })
            # Ping: the 10-ping average through the tunnel if measured (new tests), else the tunnel's own estimate.
            PingMs   = $(if ($ok -and $null -ne $r.PingMs) { [int]$r.PingMs } else { $null })
            WebMs    = $(if ($ok -and $r.LatencyMs) { [int]$r.LatencyMs } else { $null })
            Mbps     = $(if ($ok -and $null -ne $r.Mbps -and "$($r.Mbps)" -ne '') { [double]$r.Mbps } else { $null })
            UpMbps   = $(if ($ok -and $null -ne $r.UpMbps -and "$($r.UpMbps)" -ne '') { [double]$r.UpMbps } else { $null })
            LossPct  = $(if ($ok -and $null -ne $r.LossPct -and "$($r.LossPct)" -ne '') { [double]$r.LossPct } else { $null })
            Colo     = $(if ($r) { [string]$r.Colo } else { '' })
        }
    }
    # Recent routes first. Inside them, routes that worked in the last 2 h lead, then the full-test speed decides;
    # sorting only by success time would rank routes in test order after a full test.
    $rows | Sort-Object Rank, @{e={ if ($_.Rank -eq 0 -and $_.LastOk -gt $now.AddHours(-2)) { 0 } else { 1 } }},
        @{e={ if ($null -ne $_.Mbps) { -$_.Mbps } else { 1 } }},
        @{e={ if ($null -ne $_.PingMs) { $_.PingMs } else { [int]::MaxValue } }},
        @{e={ if ($_.LastOk) { -$_.LastOk.Ticks } else { 0 } }}, Index
}

function Sort-WarpMeasurements {
    param([object[]]$Rows)
    # Rank sorts verified rows before untested and failed. Missing loss and download
    # go behind complete low-loss results; a no-reply ping retains its measured loss.
    $Rows | Sort-Object Rank, @{ e = { if ($null -eq $_.LossPct) { 1 } elseif ($_.LossPct -gt 5) { 2 } else { 0 } } },
        @{ e = { if ($null -ne $_.Mbps) { -[double]$_.Mbps } else { 1 } } },
        @{ e = { if ($null -ne $_.PingMs) { $_.PingMs } else { [int]::MaxValue } } }, Index
}

function Format-WarpEndpointLabel {
    # Dropdown text, short so it fits the box: "WG 188.114.97.169:2408   KHI  41.4 / 9.7 Mbps  27 ms  0% loss"
    # (city, download / upload, ping, packet loss). Older results without upload/loss show what they have.
    param($Row)
    $sv = Split-WarpServer $Row.Endpoint
    $name = (Format-WarpServer $sv.Id) -replace '^WireGuard ', 'WG '
    if (-not $Row.Tested) { return ('{0}   not tested' -f $name) }
    if (-not $Row.Ok) { return ('{0}   failed' -f $name) }
    $parts = @()
    if ($Row.Colo) { $parts += $Row.Colo }
    if ($null -ne $Row.Mbps) {
        $parts += $(if ($null -ne $Row.UpMbps) { '{0} / {1} Mbps' -f $Row.Mbps, $Row.UpMbps } else { '{0} Mbps' -f $Row.Mbps })
    }
    if ($null -ne $Row.PingMs) { $parts += ('{0} ms' -f $Row.PingMs) }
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

function Get-WarpNetworkSignature {
    param($Adapters = [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces())
    $pairs = foreach ($a in $Adapters) {
        if ($a.OperationalStatus -ne 'Up' -or $a.NetworkInterfaceType -in 'Loopback','Tunnel' -or
            $a.Description -match 'Cloudflare|WARP|VPN|Virtual|Hyper-V|VMware|vEthernet|Loopback') { continue }
        try {
            $gateways = if ($a.PSObject.Properties['Gateways']) { $a.Gateways } else { $a.GetIPProperties().GatewayAddresses | ForEach-Object { $_.Address } }
            foreach ($g in $gateways) {
                $ip = [ipaddress]$g
                if ($ip.AddressFamily -eq 'InterNetwork' -and $ip.ToString() -ne '0.0.0.0') { "$($a.Id)/$ip" }
            }
        } catch { continue }
    }
    if (-not $pairs) { return '' }
    $hash = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes((($pairs | Sort-Object) -join ','))),0,8).Replace('-','') }
    finally { $hash.Dispose() }
}

function Get-WarpFailoverOrder {
    param([string[]]$Endpoints)
    $seen = @{}
    $rest = @()
    foreach ($e in $Endpoints) {
        $ip = (Split-WarpServer $e).Address
        if ($seen[$ip]) { $rest += $e } else { $seen[$ip] = $true; $e }
    }
    $rest
}

function Get-WarpBackoffMinutes([int]$Round) {
    @(1,2,5,10)[[math]::Min(3,[math]::Max(0,$Round-1))]
}

function Get-WarpWatchdogState {
    $path = Join-Path (Get-WarpPanelDataDir) 'watchdog.json'
    $state = @{ fails=0; round=0; nextTry=''; nextAfter=''; order=@(); network=''; lastRun=''; offline=$false }
    if (Test-Path $path) {
        try {
            $saved = [IO.File]::ReadAllText($path) | ConvertFrom-Json
            foreach ($key in @($state.Keys)) { if ($saved.PSObject.Properties[$key]) { $state[$key] = $saved.$key } }
        } catch {}
    }
    $state
}

function Reset-WarpBackoff($State) {
    $State.round = 0
    $State.nextTry = ''
    $State.nextAfter = ''
    $State.order = @()
    $State.fails = 0
}

# Only the watchdog process sets a run deadline. Bound nested CLI calls as well as route waits.
function Set-WarpRunDeadline([datetime]$Deadline) { $script:RunDeadline = $Deadline }

function Get-WarpRemainingSeconds {
    $seconds = 3600.0
    if ($script:RunDeadline) { $seconds = [math]::Floor(($script:RunDeadline - [datetime]::UtcNow).TotalSeconds) }
    if ($script:WaitDeadline) {
        $seconds = [math]::Min($seconds, [math]::Ceiling(($script:WaitDeadline - [datetime]::UtcNow).TotalSeconds))
    }
    return $seconds
}

function Invoke-WarpRound {
    param($State, [string[]]$Endpoints, [string]$LogFile, [scriptblock]$Remaining = { Get-WarpRemainingSeconds })
    # Freeze the order across runs. A failed attempt can change the live rankings.
    if (-not $State.order.Count) { $State.order = @(Get-WarpFailoverOrder $Endpoints) }
    $start = [array]::IndexOf($State.order, $State.nextAfter) + 1
    for ($i = $start; $i -lt $State.order.Count; $i++) {
        $e = $State.order[$i]
        if ($e -notin $Endpoints) { continue }
        if ((& $Remaining) -lt 20) { return 'partial' }
        $ok = Connect-WarpFailover -Endpoints @($e) -Watchdog -NoRetry -TimeoutSec 20 -LogFile $LogFile
        if ($ok) { Reset-WarpBackoff $State; return 'fix' }
        if ((& $Remaining) -le 0) { return 'partial' }
        $State.nextAfter = $e
    }
    $State.nextAfter = ''
    $State.order = @()
    $State.round++
    $State.nextTry = (Get-Date).AddMinutes((Get-WarpBackoffMinutes $State.round)).ToString('o')
    return 'fail'
}

function Connect-WarpFailover {
    # Tries the supplied order, starting after -After and wrapping around once.
    # Stops at the first endpoint that really carries traffic. Returns it, or $null if all failed.
    param([Parameter(Mandatory)][string[]]$Endpoints, [string]$After, $Queue, [string]$LogFile, [int]$TimeoutSec = 40, [switch]$Watchdog, [switch]$NoRetry)
    $n = $Endpoints.Count
    if (-not $n) { return $null }
    $start = 0
    if ($After) { $i = [array]::IndexOf($Endpoints, $After); if ($i -ge 0) { $start = ($i + 1) % $n } }
    for ($k = 0; $k -lt $n; $k++) {
        $e = $Endpoints[($start + $k) % $n]
        Write-PanelLog -Queue $Queue -File $LogFile -Message ('Trying {0} ({1}/{2})' -f $e, ($k + 1), $n)
        try { $w = Set-WarpPakistanFix -Endpoint $e -Queue $Queue -TimeoutSec $TimeoutSec -Watchdog:$Watchdog -NoRetry:$NoRetry }
        catch {
            if ($Watchdog -and ((Test-WarpPause) -or (Test-WarpTestLock))) { throw }
            if ((Get-WarpRemainingSeconds) -gt 0) { Save-WarpAttempt $e $null $Queue $LogFile }
            Write-PanelLog -Queue $Queue -File $LogFile -Message $_.Exception.Message
            continue
        }
        Save-WarpAttempt $e $w $Queue $LogFile
        if ($w.Ok) {
            Write-PanelLog -Queue $Queue -File $LogFile -Message ('Connected on {0} (colo={1} loc={2})' -f $e, $w.Trace.Colo, $w.Trace.Loc)
            return $e
        }
    }
    if (-not $Watchdog) { Write-PanelLog -Queue $Queue -File $LogFile -Message 'All endpoints failed.' }
    return $null
}

function Test-WarpEndpoint {
    param([Parameter(Mandatory)][string]$Endpoint, $Queue, [string]$Prefix = '', [int]$TimeoutSec = 25,
        [int]$SpeedBytes = 1, [int]$UploadBytes = 1, [ValidateRange(1,100)][int]$PingCount = 10, [ValidateRange(2,60)][int]$Seconds = 6)
    # SpeedBytes / UploadBytes: 0 skips that measurement (any other value measures for -Seconds).
    $sv = Split-WarpServer $Endpoint
    $row = [ordered]@{
        Endpoint = $sv.Id; Protocol = $sv.Protocol; Ok = $false; ConnectSec = $null; TunnelMs = $null
        LatencyMs = $null; Mbps = $null; UpMbps = $null; PingMs = $null; LossPct = $null; TunnelLossPct = $null
        Colo = ''; Loc = ''; ObservedPeers = ''; Transport = ''; Reason = ''; Tested = [datetime]::Now.ToString('o')
    }
    Write-PanelLog -Queue $Queue -Message ($Prefix + 'Connecting to ' + (Format-WarpServer $sv.Id))
    try {
        # One reconnect is allowed: the ISP drops some WireGuard handshakes, so a single try under-reports good servers.
        $w = Set-WarpPakistanFix -Endpoint $sv.Id -TimeoutSec $TimeoutSec -Queue $Queue
        $row.ConnectSec = $w.Seconds
        if (-not $w.Ok) { throw $w.Reason }
        $null = Get-WebLatencyMs             # warm-up: DNS and the first TLS session
        $web = Get-WebLatencyMs
        $ping = Measure-WarpPingLoss -Count $PingCount
        $down = if ($SpeedBytes -gt 0) { Measure-WarpSpeed -Seconds $Seconds }
        $up = if ($UploadBytes -gt 0) { Measure-WarpUpload -Seconds $Seconds }
        $tr = Get-WarpTrace
        $stats = Get-WarpTunnelStats
        $row.ObservedPeers = $stats.Peers -join ', '
        $row.Transport = $stats.Transport
        if (-not $tr.Ok -or -not (Test-WarpObservedRoute $sv $stats (Get-WarpConfig))) {
            throw 'Route changed during measurement. Discarded the sample.'
        }
        $row.Ok = $true
        $row.Colo = $tr.Colo; $row.Loc = $tr.Loc
        $row.Mbps = $down; $row.UpMbps = $up; $row.LatencyMs = $web
        $row.PingMs = $ping.PingMs; $row.LossPct = $ping.LossPct
        if ($stats.Latency -match '^([\d.]+)ms$') { $row.TunnelMs = [double]$Matches[1] }
        if ($stats.Loss -match '^([\d.]+)%$') { $row.TunnelLossPct = [double]$Matches[1] }
    } catch { $row.Reason = $_.Exception.Message }
    $outcome = if ($row.Ok) { 'Verified via {0}. Down {1} / up {2} Mbps. Ping {3} ms, loss {4}%.' -f $row.Colo,$row.Mbps,$row.UpMbps,$row.PingMs,$row.LossPct } else { $row.Reason }
    Write-PanelLog -Queue $Queue -Message ($Prefix + $sv.Id + ' ' + $outcome)
    return [pscustomobject]$row
}

function Test-WarpReach {
    # Quick check WITHOUT the VPN (WARP must be off): TCP connect + TLS handshake, with the name the WARP app uses,
    # to many MASQUE servers at once. Shows which ones your line reaches and how fast. Takes a few seconds.
    param([Parameter(Mandatory)][string[]]$Endpoints, [ValidateRange(1,60000)][int]$TimeoutMs = 3000, [ValidateRange(1,128)][int]$Parallel = 32)
    $probe = {
        param($Server, [int]$Timeout)
        $r = [ordered]@{ Endpoint = $Server.Id; Ok = $false; TcpMs = $null; TlsMs = $null }
        $ip = [Net.IPAddress]::Parse($Server.Address)
        $c = [Net.Sockets.TcpClient]::new($ip.AddressFamily)
        try {
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $t = $c.ConnectAsync($ip, $Server.Port)
            if ($t.Wait($Timeout) -and $c.Connected) {
                $r.TcpMs = [int]$sw.ElapsedMilliseconds
                $ns = $c.GetStream(); $ns.ReadTimeout = $Timeout; $ns.WriteTimeout = $Timeout
                $ssl = [Net.Security.SslStream]::new($ns)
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
            $sv = Split-WarpServer $e
            if ($sv.HttpOption -notin @('h2-only','h3-with-h2-fallback')) { continue }
            $ps = [powershell]::Create(); $ps.RunspacePool = $pool
            [void]$ps.AddScript($probe).AddArgument($sv).AddArgument($TimeoutMs)
            $jobs += [pscustomobject]@{ PS = $ps; Handle = $ps.BeginInvoke() }
        }
        foreach ($j in $jobs) { try { $j.PS.EndInvoke($j.Handle) } catch { } }
    }
    finally {
        foreach ($j in $jobs) { $j.PS.Dispose() }
        $pool.Close(); $pool.Dispose()
    }
}

function Limit-WarpTestReports {
    $dir = Get-WarpPanelDataDir
    Get-ChildItem -LiteralPath $dir -Filter 'endpoint_test_*.csv' -File |
        Sort-Object LastWriteTimeUtc, Name -Descending | Select-Object -Skip 20 |
        ForEach-Object { Remove-Item -LiteralPath $_.FullName -ErrorAction SilentlyContinue }
}

function Find-WarpBestEndpoint {
    param([Parameter(Mandatory)][string[]]$Endpoints, $Queue, [switch]$SkipDirect)
    $all = @($Endpoints | ForEach-Object { (Split-WarpServer $_).Id } | Select-Object -Unique)
    $before = Get-WarpConfig
    if (-not (Test-WarpTunnelMode $before.Mode)) { throw 'Server testing requires a WARP tunnel mode. Change the mode in Settings first.' }
    $wasConnected = (Get-WarpStatus).State -eq 'Connected'
    $ownsLock = -not (Test-WarpTestLock)
    Set-WarpTestLock
    $winner = $null
    try {
        if (-not $SkipDirect) {
            # Your line without WARP, measured the same way, so every server can be compared with it.
            Write-PanelLog -Queue $Queue -Message 'Measuring your line without WARP...'
            Invoke-WarpCliChecked -Arguments @('disconnect') -Queue $Queue | Out-Null
            try { Save-WarpEndpointResults -Results @() -Direct (Measure-WarpDirect -Queue $Queue) }
            catch { Write-PanelLog -Queue $Queue -Message ('Direct line not measured: ' + $_.Exception.Message) }
        }
        $results = @()
        foreach ($e in $all) {
            $index = $results.Count + 1
            Set-WarpTestLock
            $r = Test-WarpEndpoint -Endpoint $e -Queue $Queue -TimeoutSec 20 -Prefix ('[{0}/{1}] ' -f $index, $all.Count)
            $r | Add-Member -NotePropertyName Index -NotePropertyValue $index -Force
            $results += $r
            Save-WarpAttempt $e @{ Ok=$r.Ok; Seconds=$r.ConnectSec } $Queue
            Save-WarpEndpointResults -Results @($r) -Complete:($index -eq $all.Count)
        }
        $csv = Join-Path (Get-WarpPanelDataDir) ('endpoint_test_{0}.csv' -f (Get-Date -Format 'yyyy-MM-dd_HHmmss_fff'))
        $results | Export-Csv -LiteralPath $csv -NoTypeInformation
        Limit-WarpTestReports
        foreach ($r in @(Sort-WarpMeasurements @($results | Where-Object Ok))) {
            Write-PanelLog -Queue $Queue -Message ('Trying measured server ' + $r.Endpoint)
            try { $connection = Set-WarpPakistanFix -Endpoint $r.Endpoint -Queue $Queue }
            catch { Save-WarpAttempt $r.Endpoint $null $Queue; Write-PanelLog -Queue $Queue -Message $_.Exception.Message; continue }
            Save-WarpAttempt $r.Endpoint $connection $Queue
            if ($connection.Ok) {
                $winner = $r.Endpoint
                Write-PanelLog -Queue $Queue -Message ('Best: ' + $winner + ' verified after reconnect.')
                return $winner
            }
        }
        Write-PanelLog -Queue $Queue -Message 'No candidate connected on final verification.'
    } finally {
        try {
            if (-not $winner) { $null = Restore-WarpConfig -Config $before -Queue $Queue -Reconnect:($wasConnected -and -not (Test-WarpPause)) }
        } finally { if ($ownsLock) { Set-WarpTestLock -Clear } }
    }
}

function Add-WarpHistory {
    # One line per watchdog check: time + ok / off / problem / fix / fail / test. Feeds the 24-hour strip.
    param([Parameter(Mandatory)][ValidateSet('ok', 'off', 'offline', 'problem', 'fix', 'fail', 'test')][string]$State)
    $f = Join-Path (Get-WarpPanelDataDir) 'history.csv'
    Invoke-WithHistoryLock $f {
        param($path)
        $stamp = [datetime]::Now.ToString('yyyy-MM-ddTHH:mm', [Globalization.CultureInfo]::InvariantCulture)
        Invoke-WarpFileRetry { [IO.File]::AppendAllText($path, "$stamp,$State" + [Environment]::NewLine) }
        if ((Get-Item -LiteralPath $path).Length -gt 150KB) {
            $lines = @(Invoke-WarpFileRetry { [IO.File]::ReadAllLines($path) })
            $temp = $path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
            try {
                [IO.File]::WriteAllLines($temp, $lines[[Math]::Max(0,$lines.Length - 4400)..($lines.Length - 1)])
                Invoke-WarpFileRetry { [IO.File]::Replace($temp, $path, [NullString]::Value) }
            } finally { [IO.File]::Delete($temp) }
        }
    }
}

function Invoke-WithHistoryLock {
    # Shared by app and watchdog even when they run in different Windows sessions.
    param([string]$Path, [scriptblock]$Operation)
    $gate = Open-WarpFileLease ($Path + '.lock')
    try { & $Operation $Path }
    finally { $gate.Dispose() }
}

function Invoke-WarpFileRetry {
    param([scriptblock]$Operation, [int]$TimeoutMs = 10000)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try { return (& $Operation) }
        catch [IO.IOException] {
            $code = $_.Exception.GetBaseException().HResult -band 0xffff
            if ($code -notin 32,33 -or $clock.ElapsedMilliseconds -ge $TimeoutMs) { throw }
            Start-Sleep -Milliseconds 25
        }
    }
}

function Open-WarpFileLease {
    param([string]$Path, [int]$TimeoutMs = 10000)
    Invoke-WarpFileRetry { [IO.File]::Open($Path, 'OpenOrCreate', 'ReadWrite', 'None') } -TimeoutMs $TimeoutMs
}

function Get-WarpHistorySlots {
    # Last N hours in equal slots. Slot = fail / warn (problem, fix, test) / ok / off / none.
    param([int]$Hours = 24, [int]$Slots = 48)
    $f = Join-Path (Get-WarpPanelDataDir) 'history.csv'
    $start = (Get-Date).AddHours(-$Hours)
    $span = $Hours * 60 / $Slots
    $bins = @(for ($i = 0; $i -lt $Slots; $i++) { @{} })
    $n = @{ ok = 0; fix = 0; problem = 0; fail = 0 }
    $checked = $fixed = $null
    $snapshot = Invoke-WithHistoryLock $f {
        param($path)
        if ([IO.File]::Exists($path)) { Invoke-WarpFileRetry { [IO.File]::ReadAllLines($path) } }
    }
    if ($snapshot) {
        foreach ($l in $snapshot) {
            $p = $l.Split(',')
            if ($p.Count -lt 2) { continue }
            $t = [datetime]::MinValue
            if (-not [datetime]::TryParseExact($p[0], 'yyyy-MM-ddTHH:mm', [System.Globalization.CultureInfo]::InvariantCulture, 0, [ref]$t)) { continue }
            if ($p[1] -eq 'fix') { $fixed = $t }
            if ($p[1] -in 'fix','ok','problem','fail','offline') { $checked = $t }
            if ($t -lt $start) { continue }
            $i = [int][math]::Floor(($t - $start).TotalMinutes / $span)
            if ($i -ge $Slots) { $i = $Slots - 1 }
            $bins[$i][$p[1]] = 1 + [int]$bins[$i][$p[1]]
            if ($n.ContainsKey($p[1])) { $n[$p[1]]++ }
        }
    }
    $out = foreach ($b in $bins) {
        if ($b['fail']) { 'fail' } elseif ($b['fix'] -or $b['problem'] -or $b['test']) { 'warn' } elseif ($b['ok']) { 'ok' } elseif ($b['off'] -or $b['offline']) { 'off' } else { 'none' }
    }
    $den = $n.ok + $n.fix + $n.problem + $n.fail
    [pscustomobject]@{ Slots = @($out); Checked = $checked; LastFix = $fixed; Fixes = $n.fix; UpPct = $(if ($den) { [int][math]::Round(100 * ($n.ok + $n.fix) / $den) } else { $null }) }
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
    Invoke-WarpCliChecked -Arguments @('dns', 'families', $Mode) -Queue $Queue
}

Export-ModuleMember -Function *
