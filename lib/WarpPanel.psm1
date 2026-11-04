# WarpPanel.psm1 - shared functions for WARP Panel (GUI, watchdog, endpoint tester).
# Wraps the official Cloudflare WARP client CLI (warp-cli.exe). Nothing here talks to
# Cloudflare directly except the read-only trace / speed checks over HTTPS.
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

function Get-WarpTunnelStats {
    $r = Invoke-WarpCli -Arguments @('tunnel', 'stats')
    $o = [ordered]@{ Transport = ''; Endpoint = ''; Latency = ''; Loss = ''; Colo = '' }
    if ($r.Output -match 'Tunnel Protocol:\s*(.+)') { $o.Transport = $Matches[1].Trim() }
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
    $o = [ordered]@{ Warp = ''; Colo = ''; Loc = ''; Ok = $false }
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
    param([int]$Bytes = 10000000)
    $v = curl.exe -s --max-time 30 -o NUL -w '%{speed_download}' ("https://speed.cloudflare.com/__down?bytes=$Bytes") 2>$null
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
    # The fix: MASQUE over HTTP/2 only + a forced endpoint that the DPI does not block, then connect.
    param([Parameter(Mandatory)][string]$Endpoint, [switch]$NoConnect, $Queue, [int]$TimeoutSec = 60)
    Invoke-WarpCli -Arguments @('disconnect') -Queue $Queue | Out-Null
    Invoke-WarpCli -Arguments @('tunnel', 'protocol', 'set', 'MASQUE') -Queue $Queue | Out-Null
    Invoke-WarpCli -Arguments @('tunnel', 'masque-options', 'set', 'h2-only') -Queue $Queue | Out-Null
    Invoke-WarpCli -Arguments @('tunnel', 'endpoint', 'set', $Endpoint) -Queue $Queue | Out-Null
    Invoke-WarpCli -Arguments @('mode', 'warp') -Queue $Queue | Out-Null
    if ($NoConnect) { return $null }
    Invoke-WarpCli -Arguments @('connect') -Queue $Queue | Out-Null
    $w = Wait-WarpConnected -Queue $Queue -TimeoutSec $TimeoutSec
    if ($w.Ok) { Write-PanelLog -Queue $Queue -Message ("OK: warp={0} colo={1} loc={2} ({3}s)" -f $w.Trace.Warp, $w.Trace.Colo, $w.Trace.Loc, $w.Seconds) }
    else { Write-PanelLog -Queue $Queue -Message ("FAILED on {0}: {1}" -f $Endpoint, $w.Reason) }
    return $w
}

function Set-WarpEndpoint {
    # Change only the endpoint and reconnect.
    param([Parameter(Mandatory)][string]$Endpoint, $Queue)
    Invoke-WarpCli -Arguments @('disconnect') -Queue $Queue | Out-Null
    Invoke-WarpCli -Arguments @('tunnel', 'endpoint', 'set', $Endpoint) -Queue $Queue | Out-Null
    Invoke-WarpCli -Arguments @('connect') -Queue $Queue | Out-Null
    $w = Wait-WarpConnected -Queue $Queue
    if ($w.Ok) { Write-PanelLog -Queue $Queue -Message ("OK: warp={0} colo={1} loc={2} ({3}s)" -f $w.Trace.Warp, $w.Trace.Colo, $w.Trace.Loc, $w.Seconds) }
    else { Write-PanelLog -Queue $Queue -Message ("FAILED on {0}: {1}" -f $Endpoint, $w.Reason) }
    return $w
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
    param([object[]]$Results)
    [ordered]@{ tested = (Get-Date).ToString('o'); results = @($Results) } | ConvertTo-Json -Depth 4 | Set-Content (Get-WarpResultsFile)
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
    # Endpoint list ordered best -> worst: working ones by ping, then untested, then failed.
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
            Rank     = $(if ($ok) { 0 } elseif ($r) { 2 } else { 1 })
            PingMs   = $(if ($ok -and $r.TunnelMs) { [int]$r.TunnelMs } else { $null })
            WebMs    = $(if ($ok -and $r.LatencyMs) { [int]$r.LatencyMs } else { $null })
        }
    }
    return @($rows | Sort-Object Rank, @{ e = { if ($_.PingMs) { $_.PingMs } else { 99999 } } }, @{ e = { if ($_.WebMs) { $_.WebMs } else { 99999 } } }, Index)
}

function Format-WarpEndpointLabel {
    param($Row)
    if (-not $Row.Tested) { return ('{0}   not tested' -f $Row.Endpoint) }
    if (-not $Row.Ok) { return ('{0}   failed' -f $Row.Endpoint) }
    return ('{0}   ping {1} ms - web {2} ms' -f $Row.Endpoint, $Row.PingMs, $Row.WebMs)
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
    # Applies one endpoint, waits for real traffic, measures ping (tunnel) and web latency. Leaves WARP on that endpoint.
    param([Parameter(Mandatory)][string]$Endpoint, $Queue, [string]$Prefix = '')
    Invoke-WarpCli -Arguments @('disconnect') | Out-Null
    Invoke-WarpCli -Arguments @('tunnel', 'endpoint', 'set', $Endpoint) | Out-Null
    Invoke-WarpCli -Arguments @('connect') | Out-Null
    $w = Wait-WarpConnected -TimeoutSec 40
    $ms = $null; $tun = $null
    if ($w.Ok) {
        $ms = Get-WebLatencyMs
        Start-Sleep 1
        $tun = Get-WarpTunnelLatencyMs
    }
    $res = [pscustomobject]@{
        Endpoint = $Endpoint; Ok = $w.Ok; ConnectSec = $w.Seconds; TunnelMs = $tun; LatencyMs = $ms
        Colo = $(if ($w.Trace) { $w.Trace.Colo } else { '' }); Loc = $(if ($w.Trace) { $w.Trace.Loc } else { '' })
        Reason = $w.Reason; Tested = (Get-Date -Format 's')
    }
    $msg = if ($res.Ok) { '{0}OK   {1,-22} ping {2,4} ms  web {3,5} ms  {4} {5}' -f $Prefix, $Endpoint, $tun, $ms, $res.Colo, $res.Loc } else { '{0}FAIL {1,-22} {2}' -f $Prefix, $Endpoint, $res.Reason }
    Write-PanelLog -Queue $Queue -Message $msg
    return $res
}

function Find-WarpBestEndpoint {
    # Tests each endpoint, saves the results (for sorting), then applies the Pakistan fix on the lowest-ping one and connects.
    param([Parameter(Mandatory)][string[]]$Endpoints, $Queue)
    $before = (Get-WarpConfig).Endpoint
    Set-WarpTestLock
    try {
        Invoke-WarpCli -Arguments @('tunnel', 'protocol', 'set', 'MASQUE') | Out-Null
        Invoke-WarpCli -Arguments @('tunnel', 'masque-options', 'set', 'h2-only') | Out-Null
        Invoke-WarpCli -Arguments @('mode', 'warp') | Out-Null
        Write-PanelLog -Queue $Queue -Message ('Testing {0} endpoints (about 5-40 s each)...' -f $Endpoints.Count)
        $results = @()
        $n = 0
        foreach ($e in $Endpoints) {
            $n++
            $results += Test-WarpEndpoint -Endpoint $e -Queue $Queue -Prefix ('[{0}/{1}] ' -f $n, $Endpoints.Count)
        }
        Save-WarpEndpointResults -Results $results
        $csv = Join-Path (Get-WarpPanelDataDir) ('endpoint_test_{0}.csv' -f (Get-Date -Format 'yyyy-MM-dd_HHmm'))
        $results | Export-Csv $csv -NoTypeInformation
        $ok = @($results | Where-Object { $_.Ok } | Sort-Object @{ e = { if ($_.TunnelMs) { $_.TunnelMs } else { 99999 } } }, @{ e = { if ($_.LatencyMs) { $_.LatencyMs } else { 99999 } } })
        if ($ok.Count) {
            $best = $ok[0].Endpoint
            Write-PanelLog -Queue $Queue -Message ('Best: {0} (ping {1} ms, web {2} ms). {3} of {4} worked. Applying the Pakistan fix on it...' -f $best, $ok[0].TunnelMs, $ok[0].LatencyMs, $ok.Count, $results.Count)
            Set-WarpPakistanFix -Endpoint $best -Queue $Queue | Out-Null
            return $best
        }
        Write-PanelLog -Queue $Queue -Message 'No endpoint worked. Restoring the previous one.'
        if ($before) { Set-WarpEndpoint -Endpoint $before -Queue $Queue | Out-Null }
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
