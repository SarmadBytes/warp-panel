# Test-WarpPanel.ps1 - runs the same code every panel button uses, on the real WARP client, and prints PASS/FAIL.
# Usage   : powershell -ExecutionPolicy Bypass -File tests\Test-WarpPanel.ps1 [-Good 162.159.198.10:443] [-Blocked 162.159.198.2:443]
# Prereq  : WARP installed. Your internet drops on and off for ~5 minutes. Ends with the fix applied on -Good.

# -Blocked: a Cloudflare web edge (not a MASQUE server), so it always fails
param([string]$Good = '162.159.198.10:443', [string]$Second = '162.159.198.27:443', [string]$Blocked = '162.159.198.1:443')

$Root = Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $Root 'lib\WarpPanel.psm1') -Force
$q = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
$results = New-Object System.Collections.ArrayList

function Check([string]$Name, [bool]$Pass, [string]$Detail) {
    [void]$results.Add([pscustomobject]@{ Test = $Name; Result = $(if ($Pass) { 'PASS' } else { 'FAIL' }); Detail = $Detail })
    '{0}  {1,-34} {2}' -f $(if ($Pass) { 'PASS' } else { 'FAIL' }), $Name, $Detail
}
function Flush { $l = $null; while ($q.TryDequeue([ref]$l)) { '      ' + $l } }

# Connect / Disconnect buttons
Invoke-WarpCli -Arguments @('disconnect') -Queue $q | Out-Null; Start-Sleep 2
$s = Get-WarpStatus; Check 'Disconnect' ($s.State -eq 'Disconnected') "$($s.State) $($s.Reason)"
Invoke-WarpCli -Arguments @('connect') -Queue $q | Out-Null
$w = Wait-WarpConnected; Check 'Connect' $w.Ok ("{0}s {1}" -f $w.Seconds, $w.Reason)

# Endpoint picker -> Apply
$w = Set-WarpEndpoint -Endpoint $Second -Queue $q
$c = Get-WarpConfig; Check "Apply endpoint $Second" ($w.Ok -and $c.Endpoint -eq $Second) "ok=$($w.Ok) config=$($c.Endpoint)"

# Apply Pakistan fix
$w = Set-WarpPakistanFix -Endpoint $Good -Queue $q
$c = Get-WarpConfig
Check 'Apply Pakistan fix' ($w.Ok -and $c.Endpoint -eq $Good -and $c.MasqueHttp -match 'HTTP/2\)$' -and $c.Mode -eq 'Warp') "ok=$($w.Ok) $($c.Protocol) $($c.MasqueHttp) $($c.Mode) $($c.Endpoint)"

# Speed test
[void](Wait-WarpConnected); $mbps = Measure-WarpSpeed; $ms = Get-WebLatencyMs
Check 'Speed test' ($mbps -gt 0) "$mbps Mbps, $ms ms"

# Apply settings (protocol / transport / mode) - same values, round trip
foreach ($a in @(@('tunnel', 'protocol', 'set', 'MASQUE'), @('tunnel', 'masque-options', 'set', 'h2-only'), @('mode', 'warp'))) { Invoke-WarpCli -Arguments $a -Queue $q | Out-Null }
$w = Wait-WarpConnected; Check 'Apply settings' $w.Ok $w.Reason

# Run warp-cli box
$r = Invoke-WarpCli -Arguments @('tunnel', 'stats') -Queue $q
Check 'Run warp-cli (tunnel stats)' ($r.Output -match 'Tunnel Protocol') ($r.Output -split "`n" | Select-Object -First 1)

# Find best endpoint (3 endpoints incl. a blocked one)
$best = Find-WarpBestEndpoint -Endpoints @($Blocked, $Good, $Second) -Queue $q
$c = Get-WarpConfig; $tr = Get-WarpTrace
Check 'Find best endpoint' ($best -and $best -ne $Blocked -and $c.Endpoint -eq $best -and $tr.Ok) "best=$best config=$($c.Endpoint) warp=$($tr.Warp)"

# Watchdog: healthy -> no change
$wd = Join-Path $Root 'watchdog.ps1'
$before = (Get-WarpConfig).Endpoint
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $wd
Check 'Watchdog: healthy = no change' ((Get-WarpConfig).Endpoint -eq $before) "endpoint $before"

# Watchdog: user disconnected -> no reconnect
Invoke-WarpCli -Arguments @('disconnect') | Out-Null; Start-Sleep 2
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $wd
Check 'Watchdog: respects disconnect' ((Get-WarpStatus).State -eq 'Disconnected') (Get-WarpStatus).State

# Watchdog: blocked endpoint -> switches after 2 checks
Invoke-WarpCli -Arguments @('tunnel', 'endpoint', 'set', $Blocked) | Out-Null
Invoke-WarpCli -Arguments @('connect') | Out-Null; Start-Sleep 25
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $wd
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $wd
$c = Get-WarpConfig; $tr = Get-WarpTrace
Check 'Watchdog: failover from blocked' ($c.Endpoint -ne $Blocked -and $tr.Ok) "now $($c.Endpoint) warp=$($tr.Warp)"
'      watchdog.log:'; Get-Content (Join-Path (Get-WarpPanelDataDir) 'watchdog.log') -Tail 5 -ErrorAction SilentlyContinue | ForEach-Object { '      ' + $_ }

# Undo (Cloudflare defaults) then re-apply fix
Reset-WarpDefaults -Queue $q
$c = Get-WarpConfig
Check 'Undo (defaults)' (-not $c.Endpoint -and $c.MasqueHttp -match 'fallback') "endpoint='$($c.Endpoint)' $($c.MasqueHttp)"

# Auto-failover checkbox: task create + remove
$tn = 'WarpPanel-Watchdog-Test'
try {
    $act = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument ('"{0}"' -f (Join-Path $Root 'watchdog-hidden.vbs'))
    $trg = New-ScheduledTaskTrigger -Once -At (Get-Date).AddHours(1) -RepetitionInterval (New-TimeSpan -Minutes 5)
    Register-ScheduledTask -TaskName $tn -Action $act -Trigger $trg -Force | Out-Null
    $ok = [bool](Get-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue)
    Unregister-ScheduledTask -TaskName $tn -Confirm:$false
    Check 'Auto-failover task create/remove' ($ok -and -not (Get-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue)) 'no admin'
}
catch { Check 'Auto-failover task create/remove' $false $_.Exception.Message }

# End in the working state
$w = Set-WarpPakistanFix -Endpoint $Good -Queue $q
Check 'Final: fix restored' $w.Ok ("warp={0} colo={1} loc={2}" -f $w.Trace.Warp, $w.Trace.Colo, $w.Trace.Loc)

''
'{0} of {1} passed' -f @($results | Where-Object Result -eq 'PASS').Count, $results.Count
