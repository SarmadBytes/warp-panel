# WARP on Android through Karachi (WG Tunnel)

The 1.1.1.1 app on Android has no endpoint setting, so on many Pakistani lines it connects the slow way (Singapore) or gets stuck on "Connecting". This guide runs the same free WARP service over plain WireGuard to the tested **Cloudflare Karachi (KHI)** servers from the panel's server list.

## Result (6 Dec 2026, Lahore home fiber, Samsung S22 Ultra on 5 GHz Wi-Fi, about 9 PM)

| Setup | speed.cloudflare.com down / up | Latency |
|---|---|---|
| **WG Tunnel, server 188.114.99.124:2408** | **38.8 / 37.2 Mbps** | 43 ms (Karachi) |
| No tunnel (same line, same time) | 34.9 / 5.7 Mbps | 41 ms, 1.5% loss |
| Clash Meta for Android, same servers and key | ~10 Mbps | unstable, voice calls dropped |

The trace page `https://www.cloudflare.com/cdn-cgi/trace` showed `warp=on`, `colo=KHI`, `loc=PK`. Your ISP may differ.

Why not Clash Meta? It ran WireGuard inside a proxy core and was about 4× slower here. WG Tunnel runs WireGuard natively.

## What you need

- **WG Tunnel** from the Play Store (open source, free): <https://wgtunnel.com>. The official **WireGuard** app also imports the same files (fewer features).
- **wgcf** on a PC (open source, unofficial WARP CLI): <https://github.com/ViRb3/wgcf/releases>
- This folder's `New-PhoneTunnels.ps1` (Windows PowerShell 5.1 or 7)

## Steps

1. Make a free WARP device for the phone with wgcf:
   ```powershell
   .\wgcf.exe register
   .\wgcf.exe generate
   ```
   This writes `wgcf-account.toml` and `wgcf-profile.conf`. Keep both private.
2. Build the tunnels (one per Karachi server):
   ```powershell
   .\phone\New-PhoneTunnels.ps1 -Profile .\wgcf-profile.conf
   ```
   You get `phone-tunnels\WARP-KHI-tunnels.zip` with 5 tunnels.
3. Copy the zip to the phone. In WG Tunnel: **+ → Import from file** → pick the zip.
4. Turn on **KHI-1**. Open `https://www.cloudflare.com/cdn-cgi/trace` and check `warp=on` and `colo=KHI`.
5. Test speed with `https://speed.cloudflare.com`.

## Rules that matter

- **One tunnel on at a time.** All tunnels share one WARP key, and Cloudflare keeps one live session per key. Two at once (or the same key on a PC) fight and drop.
- **No "auto-fastest" across tunnels.** For the same reason, an app that tests all servers in parallel gets only one answer. Pick a tunnel by hand; if it slows down, switch to the next one.
- **KHI-5 uses port 500.** Use it if your ISP blocks port 2408.
- **Games:** use WG Tunnel's split tunnel to keep games (for example PUBG) outside WARP.
- **Measuring speed:** with WARP on, Ookla and Fast.com may pick servers behind the tunnel (Faisalabad, or India) and show fake high pings. Use `speed.cloudflare.com`.

## Security

The `.conf` and `.zip` files hold your WARP private key. Don't post them, and don't commit them (this repo's `.gitignore` blocks them).
