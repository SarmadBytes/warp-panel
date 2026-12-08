<#
Purpose : Turn one wgcf WARP profile (wgcf-profile.conf) into several tunnels, one per tested Karachi server,
          plus one .zip to import into WG Tunnel on Android. By default each tunnel sends AmneziaWG "junk packets"
          before the handshake, which gets past DPI that blocks plain WireGuard (seen in Pakistan, Dec 2026).
Usage   : .\New-PhoneTunnels.ps1 -Profile .\wgcf-profile.conf [-Name Ali] [-OutDir .\phone-tunnels] [-Plain]
          [-Endpoints '188.114.98.171:2408','...']
          -Name  : prefix for tunnel and zip names (one profile per phone, e.g. -Name Ali / -Name Sara)
          -Plain : no junk packets (plain WireGuard; needed for the official WireGuard app)
Prereq  : wgcf (https://github.com/ViRb3/wgcf): run `wgcf register` then `wgcf generate` first - once PER PHONE.
          Windows PowerShell 5.1 or PowerShell 7. No other tools.
Notes   : The output holds your WARP private key - never share or commit it.
          One WARP key = one phone. All tunnels in one zip share that key: turn on only ONE at a time.
          Junk packets: Jc=4 Jmin=40 Jmax=70, S1=S2=0, H1-H4=1-4 (the values that stay compatible with
          Cloudflare's plain WireGuard servers; same as WG Tunnel's "Amnezia compatibility mode").
#>
param(
    [Parameter(Mandatory)] [string]$Profile,
    [string]$Name = '',
    [string]$OutDir = (Join-Path (Get-Location) 'phone-tunnels'),
    [switch]$Plain,
    # Tested from Lahore on 8 Dec 2026 with junk packets: all land in Cloudflare Karachi (KHI). Your ISP may differ.
    [string[]]$Endpoints = @('188.114.98.171:2408', '188.114.99.124:2408', '188.114.96.228:2408', '188.114.97.249:2408', '188.114.96.228:500')
)
$ErrorActionPreference = 'Stop'

$text = Get-Content -LiteralPath $Profile -Raw
function Get-Field([string]$field) {
    $m = [regex]::Match($text, "(?m)^\s*$field\s*=\s*(.+?)\s*$")
    if (-not $m.Success) { throw "'$field' not found in $Profile - is this a wgcf-profile.conf?" }
    $m.Groups[1].Value
}
$privateKey = Get-Field 'PrivateKey'
$publicKey  = Get-Field 'PublicKey'
# Keep only the IPv4 address: IPv6 is often missing on Pakistani home lines and breaks some apps.
$ipv4 = ((Get-Field 'Address') -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+' } | Select-Object -First 1)
if (-not $ipv4) { throw "No IPv4 address in $Profile" }
$ipv4 = ($ipv4 -split '/')[0] + '/32'

$junk = if ($Plain) { @() } else { @('Jc = 4', 'Jmin = 40', 'Jmax = 70', 'S1 = 0', 'S2 = 0', 'H1 = 1', 'H2 = 2', 'H3 = 3', 'H4 = 4') }
$prefix = if ($Name) { "$Name-" } else { '' }

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$files = @()
$i = 0
foreach ($ep in $Endpoints) {
    $i++
    $tunnel = '{0}KHI-{1}-{2}' -f $prefix, $i, ($ep -replace '^188\.114\.|^162\.159\.', '' -replace '[.:]', '-')
    $conf = @(
        '[Interface]'
        "PrivateKey = $privateKey"
        "Address = $ipv4"
        'DNS = 1.1.1.1, 1.0.0.1'
        'MTU = 1280'
        $junk
        ''
        '[Peer]'
        "PublicKey = $publicKey"
        'AllowedIPs = 0.0.0.0/0'
        "Endpoint = $ep"
        'PersistentKeepalive = 25'
        ''
    ) -join "`n"
    $path = Join-Path $OutDir "$tunnel.conf"
    [IO.File]::WriteAllText($path, $conf)   # UTF-8 without BOM, LF - what Android apps expect
    $files += $path
}
$zip = Join-Path $OutDir ('WARP-KHI-{0}tunnels{1}.zip' -f $prefix, $(if ($Plain) { '-plain' } else { '' }))
if (Test-Path $zip) { Remove-Item $zip }
Compress-Archive -Path $files -DestinationPath $zip
Write-Host "Wrote $($files.Count) tunnels + $zip ($(if ($Plain) { 'plain WireGuard' } else { 'with junk packets' }))"
Write-Host 'Copy the .zip to the phone and import it in WG Tunnel (+ > Import from file). Turn on ONE tunnel at a time.'
