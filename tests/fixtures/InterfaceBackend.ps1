# Sourced into a private copy of the app module for the interface suite only.
# Runspaces share process-local state. No CLI, socket or PowerShell provider writes.
$script:model = [AppDomain]::CurrentDomain.GetData('WarpPanelUiFixture')
function Get-WarpNetworkSignature { 'fixture' }
function Get-WarpCliPath { 'warp-cli (test fixture)' }
function Invoke-WarpCli {
    param([string[]]$Arguments, $Queue)
    $cmd = $Arguments -join ' '
    $s = $script:model
    $s.Commands.Enqueue($cmd)
    if ($s.ServiceDown) { return [pscustomobject]@{ Output='Unable to connect to the WARP daemon'; ExitCode=1; Command=$cmd } }
    $out = 'Success'
    switch -Regex ($cmd) {
        '^status$' { $out = 'Status update: ' + $s.State }
        '^registration show$' { $out = 'Device is registered' }
        '^settings$' {
            $out = "(consumer overrides) Mode: $($s.Mode)`n(consumer overrides) WARP tunnel protocol: $($s.Protocol)`n(user set) MASQUE Protocol Settings:`n  HTTP Version: $($s.Http)`n(user set) Override WARP endpoint: $($s.Endpoint)"
        }
        '^tunnel stats$' {
            $transport = if ($s.Protocol -eq 'WireGuard') { 'WireGuard' } else { 'MASQUE (HTTPS via TCP)' }
            $peer = $s.Endpoint.Split(':')[0]
            $out = "Tunnel Protocol: $transport`nEndpoints: $peer, ::`nSent: 8MB; Received: 28MB`nEstimated latency: 27ms`nEstimated loss: 0.00%"
        }
        '^connect$' { Start-Sleep -Milliseconds 90; $s.State = 'Connected' }
        '^disconnect$' { $s.State = 'Disconnected' }
        '^mode (.+)$' { $s.Mode = $Matches[1] }
        '^tunnel protocol set (.+)$' { $s.Protocol = $Matches[1] }
        '^tunnel endpoint set (.+)$' {
            if ($Matches[1] -eq $s.RejectEndpoint) { return [pscustomobject]@{ Output='Endpoint rejected'; ExitCode=1; Command=$cmd } }
            $s.Endpoint = $Matches[1]
        }
        '^tunnel masque-options set (.+)$' {
            $s.Http = switch ($Matches[1]) {
                'h2-only' { 'MASQUE (HTTP/2)' }
                'h3-only' { 'MASQUE (HTTP/3)' }
                default { 'MASQUE (HTTP/3 with HTTP/2 fallback)' }
            }
        }
        '^dns families (.+)$' { $s.Family = $Matches[1] }
        default { throw "Unmodelled fixture command: $cmd" }
    }
    if ($Queue) { Write-PanelLog -Queue $Queue -Message ("> warp-cli $cmd") }
    [pscustomobject]@{ Output=$out; ExitCode=0; Command=$cmd }
}
function Get-WarpFamilies { $script:model.Family }
function Get-WarpTrace {
    param($TimeoutSec)
    $ok = $script:model.State -eq 'Connected' -and (Test-WarpTunnelMode $script:model.Mode)
    $colo = if ($script:model.Protocol -eq 'MASQUE') { 'SIN' } else { 'KHI' }
    [pscustomobject]@{ Ok=$ok; Warp=$(if ($ok) {'on'} else {'off'}); Ip='192.0.2.18'; Colo=$colo; Loc='PK' }
}
function Measure-WarpSpeed {
    param($Streams,$Seconds)
    if ($script:model.DelayTransfer) { Start-Sleep -Seconds 12 }
    if ($script:model.Protocol -eq 'MASQUE') { return 15.4 }
    $port = [int]($script:model.Endpoint -split ':' | Select-Object -Last 1)
    40.2 - ($port % 10) / 10
}
function Get-WebLatencyMs { 52 }
function Invoke-WarpCurlTransfers { throw 'Unexpected network access in fixture' }
function Measure-WarpUpload {
    param($Streams,$Seconds)
    if ($script:model.Protocol -eq 'MASQUE') { 4.5 } else { 10.8 }
}
function Measure-WarpPingLoss {
    param($Target,$Count,$TimeoutMs)
    $ms = if ($script:model.Protocol -eq 'MASQUE') { 104 } else { 27 }
    [pscustomobject]@{ PingMs=$ms; LossPct=0 }
}
function Invoke-WarpCurl { throw 'Unexpected network access in fixture' }
Export-ModuleMember -Function *
