# WARP on Android through Karachi (WG Tunnel + junk packets)

The 1.1.1.1 app on Android has no endpoint setting, so on many Pakistani lines it connects the slow way (Singapore) or gets stuck on "Connecting". This guide runs the same WARP service (free or WARP+) over WireGuard to the tested **Cloudflare Karachi (KHI)** servers, with **AmneziaWG junk packets** so DPI doesn't drop the connection.

## Why junk packets (8 Dec 2026)

From early December 2026 our Lahore fiber line started dropping most **plain WireGuard** handshakes to Cloudflare. A server would connect once, then fail on the next reconnect ("Handshake failure" in WG Tunnel). Junk packets are a few random UDP packets sent before the handshake. Cloudflare ignores them, but they hide the WireGuard fingerprint from DPI.

Laptop test, one server at a time, same WARP key, Lahore home fiber, 8 Dec 2026 evening:

| Setup | Connected | Down / up (Mbps) |
|---|---|---|
| Plain WireGuard | about 1 in 3 | 16–30 / 5–28 when it connects |
| Plain WireGuard + WARP "reserved" bytes | 2 of 6 | no better |
| **WireGuard + junk packets** | **16 of 16** (all Karachi) | **21–31 / 5–28** |
| No tunnel (same line, same time) | — | 22.9 down |

Phone result (6 Dec, before the DPI change, plain WireGuard): 38.8 / 37.2 Mbps on speed.cloudflare.com, 43 ms, Karachi. Clash Meta for Android on the same servers gave only ~10 Mbps, so use WG Tunnel. Your ISP may differ.

## What you need

- **WG Tunnel** from the Play Store (open source, free): <https://wgtunnel.com>. Its engine is AmneziaWG, so it understands junk packets. The official **WireGuard** app does not: for it, build with `-Plain`.
- **wgcf** on a PC (open source, unofficial WARP CLI): <https://github.com/ViRb3/wgcf/releases>
- This folder's `New-PhoneTunnels.ps1` (Windows PowerShell 5.1 or 7)

## Steps (repeat for each phone)

1. Make a free WARP device **for this phone** with wgcf, in its own folder:
   ```powershell
   .\wgcf.exe register
   .\wgcf.exe generate
   ```
   This writes `wgcf-account.toml` and `wgcf-profile.conf`. Keep both private.
2. Optional, WARP+: if you have a WARP+ key, bind it **now, before the first connect** (Cloudflare bug: a device that already connected may stay `warp=on`), then generate again:
   ```powershell
   .\wgcf.exe update --license-key "YOUR-WARP-PLUS-KEY"
   .\wgcf.exe generate
   ```
   One WARP+ key covers up to 5 devices. Remove old ones in the 1.1.1.1 app (Menu → Account → Manage devices).
3. Build the tunnels (one per Karachi server), with a name for this phone:
   ```powershell
   .\phone\New-PhoneTunnels.ps1 -Profile .\wgcf-profile.conf -Name Ali
   ```
   You get `phone-tunnels\WARP-KHI-Ali-tunnels.zip` with 5 tunnels, junk packets on.
4. Copy the zip to the phone. In WG Tunnel: **+ → Import from file** → pick the zip. Delete any old tunnels for this phone.
5. Turn on **Ali-KHI-1**. Open `https://www.cloudflare.com/cdn-cgi/trace` and check `colo=KHI` and `warp=on` (or `warp=plus`).
6. Test speed with `https://speed.cloudflare.com`.

## Rules that matter

- **One WARP key per phone.** Two phones on one key fight: Cloudflare keeps one live session per key, and the loser shows "Handshake failure". Make a new wgcf device for each phone (step 1).
- **One tunnel on at a time** per phone. All 5 tunnels in a zip share that phone's key.
- **No "auto-fastest" across tunnels** for the same reason. If one slows down, switch to the next.
- **KHI-5 uses port 500.** Use it if your ISP blocks port 2408.
- **Games:** use WG Tunnel's split tunnel to keep games (for example PUBG) outside WARP.
- **Measuring speed:** with WARP on, Ookla and Fast.com may pick servers behind the tunnel and show fake pings. Use `speed.cloudflare.com`.
- **Adding WARP+ later does not change the zip.** The key stays the same; Cloudflare upgrades the account behind it.

## Security

The `.conf` and `.zip` files and `wgcf-account.toml` hold your WARP private key. Don't post them, and don't commit them (this repo's `.gitignore` blocks them).
