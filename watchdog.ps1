# watchdog.ps1 - one health check of WARP. A scheduled task runs it every minute
# (WARP Panel -> "Auto-failover" checkbox installs / removes the task).
#
# What it does on each run:
#   - The panel is testing endpoints right now                -> nothing.
#   - You paused WARP on purpose (Disconnect / Game mode)    -> nothing.
#   - Connected and traffic really goes through WARP          -> nothing (healthy).
#   - Disconnected for any other reason                      -> reconnects; if that fails, starts the failover loop.
#   - Stuck "Connecting" / "Unable", or connected but no WARP traffic, 2 checks in a row
#                                                             -> failover loop.
# Failover loop: tries the endpoints in ping order (best first), starting after the current one.
# After the last endpoint it wraps around to the best one. It stops at the first endpoint that
# carries traffic. If all fail, the next run starts again from the best endpoint.
# Log: %LOCALAPPDATA%\WarpPanel\watchdog.log

param([int]$FailLimit = 2)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'lib\WarpPanel.psm1') -Force

$dir = Get-WarpPanelDataDir
$log = Join-Path $dir 'watchdog.log'
$stateFile = Join-Path $dir 'watchdog.json'
$state = @{ fails = 0; allFailed = $false }
if (Test-Path $stateFile) { try { $j = Get-Content $stateFile -Raw | ConvertFrom-Json; $state.fails = [int]$j.fails; $state.allFailed = [bool]$j.allFailed } catch { } }
function Save-State { $state | ConvertTo-Json | Set-Content $stateFile }

if ((Test-Path $log) -and (Get-Item $log).Length -gt 200KB) { $keep = @(Get-Content $log -Tail 500); Set-Content $log $keep }  # read fully first: piping into the same file locks it

function Start-Failover([string]$Why) {
    Write-PanelLog -File $log -Message "Failover: $Why"
    $list = @(Get-WarpSortedEndpoints -RepoRoot $PSScriptRoot | ForEach-Object { $_.Endpoint })
    # After a full failed round, start again from the best endpoint instead of after the current one.
    $after = if ($state.allFailed) { $null } else { Get-WarpCurrentServer }
    $ok = Connect-WarpFailover -Endpoints $list -After $after -LogFile $log
    Add-WarpHistory $(if ($ok) { 'fix' } else { 'fail' })
    $state.allFailed = -not $ok
    $state.fails = 0
    Save-State
}

try {
    if (Test-WarpTestLock) { Add-WarpHistory test; return }
    if (Test-WarpPause) { Add-WarpHistory off; if ($state.fails) { $state.fails = 0; Save-State }; return }

    $s = Get-WarpStatus
    if ($s.State -eq 'Disconnected') {
        Write-PanelLog -File $log -Message "WARP was disconnected ($($s.Reason)). Reconnecting."
        Invoke-WarpCli -Arguments @('connect') | Out-Null
        $w = Wait-WarpConnected -TimeoutSec 40
        if ($w.Ok) { Add-WarpHistory fix; Write-PanelLog -File $log -Message "Reconnected (colo=$($w.Trace.Colo) loc=$($w.Trace.Loc))"; $state.fails = 0; $state.allFailed = $false; Save-State; return }
        Start-Failover "reconnect failed: $($w.Reason)"
        return
    }

    if ($s.State -eq 'Connected') {
        $tr = Get-WarpTrace -TimeoutSec 8
        if (-not $tr.Ok) { Start-Sleep 3; $tr = Get-WarpTrace -TimeoutSec 8 }
        if ($tr.Ok) {
            Add-WarpHistory ok
            if ($state.fails -or $state.allFailed) { Write-PanelLog -File $log -Message "Healthy again: warp=$($tr.Warp) colo=$($tr.Colo)"; $state.fails = 0; $state.allFailed = $false; Save-State }
            return
        }
        $why = 'connected but no WARP traffic'
    }
    else { $why = "$($s.State) $($s.Reason)".Trim() }

    $state.fails++
    Write-PanelLog -File $log -Message ('Problem {0}/{1}: {2}' -f $state.fails, $FailLimit, $why)
    if ($state.fails -lt $FailLimit) { Add-WarpHistory problem; Save-State; return }
    Start-Failover $why
}
catch {
    Write-PanelLog -File $log -Message ('Error: ' + $_.Exception.Message)
}
