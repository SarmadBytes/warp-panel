<#
Purpose : Turn one wgcf WARP profile (wgcf-profile.conf) into several WireGuard tunnels, one per tested
          Karachi server, plus one .zip to import into WG Tunnel or the official WireGuard app on Android.
Usage   : .\New-PhoneTunnels.ps1 -Profile .\wgcf-profile.conf [-OutDir .\phone-tunnels] [-Endpoints '188.114.99.124:2408','...']
Prereq  : wgcf (https://github.com/ViRb3/wgcf): run `wgcf register` then `wgcf generate` first.
          Windows PowerShell 5.1 or PowerShell 7. No other tools.
Notes   : The output holds your WARP private key - never share or commit it.
          All tunnels use the same key: turn on only ONE at a time.
#>
param(
    [Parameter(Mandatory)] [string]$Profile,
    [string]$OutDir = (Join-Path (Get-Location) 'phone-tunnels'),
    # Tested from Lahore on 6 Dec 2026: all land in Cloudflare Karachi (KHI). Your ISP may differ.
    [string[]]$Endpoints = @('188.114.99.124:2408', '188.114.96.228:2408', '188.114.97.169:2408', '188.114.98.171:2408', '188.114.96.228:500')
)
$ErrorActionPreference = 'Stop'

$text = Get-Content -LiteralPath $Profile -Raw
function Get-Field([string]$name) {
    $m = [regex]::Match($text, "(?m)^\s*$name\s*=\s*(.+?)\s*$")
    if (-not $m.Success) { throw "'$name' not found in $Profile - is this a wgcf-profile.conf?" }
    $m.Groups[1].Value
}
$privateKey = Get-Field 'PrivateKey'
$publicKey  = Get-Field 'PublicKey'
# Keep only the IPv4 address: IPv6 is often missing on Pakistani home lines and breaks some apps.
$ipv4 = ((Get-Field 'Address') -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+' } | Select-Object -First 1)
if (-not $ipv4) { throw "No IPv4 address in $Profile" }
$ipv4 = ($ipv4 -split '/')[0] + '/32'

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$files = @()
$i = 0
foreach ($ep in $Endpoints) {
    $i++
    $name = 'KHI-{0}-{1}' -f $i, ($ep -replace '^188\.114\.|^162\.159\.', '' -replace '[.:]', '-')
    $conf = @(
        '[Interface]'
        "PrivateKey = $privateKey"
        "Address = $ipv4"
        'DNS = 1.1.1.1, 1.0.0.1'
        'MTU = 1280'
        ''
        '[Peer]'
        "PublicKey = $publicKey"
        'AllowedIPs = 0.0.0.0/0'
        "Endpoint = $ep"
        'PersistentKeepalive = 25'
        ''
    ) -join "`n"
    $path = Join-Path $OutDir "$name.conf"
    [IO.File]::WriteAllText($path, $conf)   # UTF-8 without BOM, LF - what Android apps expect
    $files += $path
}
$zip = Join-Path $OutDir 'WARP-KHI-tunnels.zip'
if (Test-Path $zip) { Remove-Item $zip }
Compress-Archive -Path $files -DestinationPath $zip
Write-Host "Wrote $($files.Count) tunnels + $zip"
Write-Host 'Copy the .zip to the phone and import it in WG Tunnel (+ > Import from file). Turn on ONE tunnel at a time.'
