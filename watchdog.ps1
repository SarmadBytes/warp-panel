# watchdog.ps1 - one health check of WARP. A scheduled task runs it every minute
# (WARP Panel -> Settings -> "Auto-fix" installs / removes the task).
#
# Holds watchdog.run while reading and writing the round shared with the panel.
# A failed round can span several checks. Only completed rounds increase back-off.
# Log: %LOCALAPPDATA%\WarpPanel\watchdog.log

param([ValidateRange(1,60)][int]$FailLimit = 2)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'lib\WarpPanel.psm1') -Force

$dir = Get-WarpPanelDataDir
# Ignore overlapping invocations, including manual runs. The OS releases the handle on exit.
try {
    $lease = [IO.File]::Open((Join-Path $dir 'watchdog.run'), 'OpenOrCreate', 'ReadWrite', 'None')
} catch [IO.IOException] { return }
try {
$log = Join-Path $dir 'watchdog.log'
$stateFile = Join-Path $dir 'watchdog.json'
Set-WarpRunDeadline ([datetime]::UtcNow.AddSeconds(180))
$state = Get-WarpWatchdogState
$now = Get-Date
$woke = $state.lastRun -and ($now - [datetime]$state.lastRun).TotalMinutes -gt 5
$state.lastRun = $now.ToString('o')

try {
    if (Test-WarpTestLock) { Add-WarpHistory test; return }
    if (Test-WarpPause) { Add-WarpHistory off; Reset-WarpBackoff $state; return }
    if ((Test-Path $log) -and (Get-Item $log).Length -gt 200KB) {
        $tail = @(Get-Content $log -Tail 500)
        Set-Content -LiteralPath $log -Value $tail
    }
    $network = Get-WarpNetworkSignature
    if ($network -ne $state.network) {
        Reset-WarpBackoff $state
        $state.network = $network
    }
    if (-not $network) {
        if (-not $state.offline) { Write-PanelLog -File $log -Message 'No network. Waiting.' }
        $state.offline = $true
        Add-WarpHistory offline
        return
    }
    $state.offline = $false
    $config = Get-WarpConfig
    if (-not (Test-WarpTunnelMode $config.Mode)) { Reset-WarpBackoff $state; return }
    if ($woke) { Write-PanelLog -File $log -Message 'Woke up, waiting one check.' }
    $s = Get-WarpStatus
    if ($s.State -eq 'Connected') {
        $tr = Get-WarpTrace -TimeoutSec 8
        if (-not $tr.Ok) { Start-Sleep 3; $tr = Get-WarpTrace -TimeoutSec 8 }
        if ($tr.Ok) {
            Add-WarpHistory ok
            Reset-WarpBackoff $state
            $current = ConvertTo-WarpServerId $config.Protocol $config.Endpoint $config.MasqueHttp
            Update-WarpRouteHealth $current $true -HealthyCheck
            return
        }
    }
    if (($state.nextTry -and $now -lt [datetime]$state.nextTry) -or ($woke -and $s.State -ne 'Disconnected')) {
        Add-WarpHistory problem
        return
    }
    if ($s.State -eq 'Disconnected' -and ($woke -or (-not $state.order.Count -and -not $state.round))) {
        Write-PanelLog -File $log -Message 'WARP was disconnected. Reconnecting.'
        $w = $null
        try {
            Invoke-WarpCliChecked -Arguments @('connect') -Watchdog | Out-Null
            $w = Wait-WarpConnected -TimeoutSec 20 -Watchdog
        } catch {
            if ((Test-WarpPause) -or (Test-WarpTestLock)) { return }
            Write-PanelLog -File $log -Message $_.Exception.Message
        }
        $current = ConvertTo-WarpServerId $config.Protocol $config.Endpoint $config.MasqueHttp
        if (-not $woke -or $w.Ok) { Save-WarpAttempt $current $w -LogFile $log }
        if ($w.Ok) {
            Add-WarpHistory fix
            Write-PanelLog -File $log -Message 'Reconnected.'
            Reset-WarpBackoff $state
            return
        }
        if ($woke) { Add-WarpHistory problem; return }
    } elseif (-not $state.order.Count -and -not $state.round) {
        $state.fails++
        Write-PanelLog -File $log -Message "Problem $($state.fails)/$FailLimit. No verified WARP traffic."
        if ($state.fails -lt $FailLimit) { Add-WarpHistory problem; return }
    }
    $state.nextTry = ''
    $list = @(Get-WarpSortedEndpoints -RepoRoot $PSScriptRoot | ForEach-Object { $_.Endpoint })
    $result = Invoke-WarpRound $state $list $log
    if ($result -eq 'partial') { Add-WarpHistory problem }
    else {
        Add-WarpHistory $result
        if ($result -eq 'fail') { Write-PanelLog -File $log -Message "All routes failed. Next try $($state.nextTry)." }
    }
} catch {
    Write-PanelLog -File $log -Message ('Error: ' + $_.Exception.Message)
} finally {
    Write-WarpJson -Path $stateFile -Value $state
}
} finally { $lease.Dispose() }
