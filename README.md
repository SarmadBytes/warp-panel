# WARP Panel

A small Windows control panel for the **official Cloudflare WARP client**, made for networks where WARP stopped connecting because of deep packet inspection (DPI) — tested in Pakistan, November 2026.

It does **not** replace WARP and does not use any third-party VPN. It only clicks the settings that `warp-cli` already has but the WARP app does not show: the tunnel endpoint, MASQUE over HTTP/2, and the protocol. Every button shows the exact `warp-cli` command and its output, so you can see what happens.

![WARP Panel](docs/screenshot-home.png)

## The problem

Since late 2026 many users in Pakistan see WARP stuck on **"Connecting"** or **"Unable – Failed to perform happy eyeballs"**, on both Windows and Android. Freelancers lose client calls, uploads and Git pushes.

What we measured on a Lahore fiber line (2026-11-01):

| Path | Result |
|---|---|
| WireGuard (UDP 2408 / 500) | Blocked |
| MASQUE over HTTP/3 (QUIC, UDP 443) | Blocked |
| MASQUE over HTTP/2 (TCP 443) to the default endpoint `162.159.198.2` | Blocked |
| **MASQUE over HTTP/2 to other endpoints in `162.159.198.0/24`** | **Works** — 47 of 51 tested IPs |

The WARP client always falls back to `162.159.198.2`, so it never finds the working path on its own.

Filtering changes day to day: on 2026-11-02 the same line also connected through `162.159.198.2`, and connects took 5–30 s (the client retries about every 6 s). That is why the panel has **Fix my connection** and **Auto-fix**.

**Update 2026-11-20 (same line):** the ISP route to Cloudflare's `162.159.x.x` addresses, where all MASQUE endpoints live, became very bad: about 70% packet loss and 270 ms ping to Singapore. MASQUE still showed "Connected" but carried 0.1–0.2 Mbps, and most pages did not open. At the same time Cloudflare's Karachi addresses `188.114.96.0/22` answered in 25 ms, and **WireGuard to them works again**:

| Path (2026-11-20, 30 Mbps fiber) | Lands in | Ping | Download |
|---|---|---|---|
| **WireGuard to `188.114.96.0/22`** (UDP 2408, 500, 1701, 4500, 854) | **Karachi** | **~27 ms** | **18–28 Mbps** |
| MASQUE over HTTP/2 to `162.159.198.0/24` | Singapore | 270–430 ms | 0.1–0.2 Mbps |
| MASQUE over HTTP/2 or HTTP/3 to `188.114.96.0/22` | - | fails | - |
| WireGuard to `162.159.192.1:2408` (client default) | - | fails | - |

So the panel now tries **WireGuard on the Karachi addresses first** and keeps MASQUE as the fallback.

## The fix (works without this app)

Run in PowerShell or Command Prompt. Best on 2026-11-20 - WireGuard through Cloudflare Karachi:

```
warp-cli tunnel protocol set WireGuard
warp-cli tunnel endpoint set 188.114.96.1:2408
warp-cli mode warp
warp-cli connect
```

If WireGuard is blocked on your line, use MASQUE over HTTP/2 (the 2026-11-01 fix):

```
warp-cli tunnel protocol set MASQUE
warp-cli tunnel masque-options set h2-only
warp-cli tunnel endpoint set 162.159.198.160:443
warp-cli mode warp
warp-cli connect
```

Check it: open <https://www.cloudflare.com/cdn-cgi/trace> — you want `warp=on`. `colo=KHI` means Karachi.

Undo: `warp-cli tunnel endpoint reset`, `warp-cli tunnel masque-options reset` and `warp-cli tunnel protocol reset`.

Side note: websites still see your real country (`loc=PK`), whether the traffic leaves Cloudflare in Karachi or in Singapore. This is normal WARP behaviour, so banks, Upwork and Google do not flag your account as "logged in from abroad".

## What the panel adds

![Home](docs/screenshot-home.png) ![Settings](docs/screenshot-settings.png)

![Server list after a full test](docs/screenshot-servers.png)

**Home** (same layout as the Cloudflare One Client): one button, the state, and a details card - server and protocol, city (Karachi / Singapore), the IP websites see, ping and packet loss, live download / upload speed, data used this session, last speed test. Links: **Test speed**, **Next server**, **Copy details**, **Pause for gaming**, **Fix my connection**.

**Stop, always:** while anything runs (connecting, testing, switching server), the main button and the tray menu item are **Stop**. It ends the job at once and turns WARP off. A stopped server test puts back the server you had before and keeps the results it already measured.

**Settings** (Windows 11 settings-card layout, one page, no scrolling):

| Group | Setting |
|---|---|
| Connection | **Server** - all servers (WireGuard and MASQUE) sorted by measured download speed, fastest first; Re-test · **Content filter** - Off / Malware / Malware + adult (1.1.1.1 for Families) |
| Automatic | **Auto-fix** - every minute: reconnects if WARP drops, switches to the next server (fastest first, in a loop) if it stops carrying traffic. Never reconnects after you pause it · **Daily server test** · **Start with Windows** (tray) · **Connect when the panel opens** (off by default) |
| Expert | Protocol (MASQUE / WireGuard), transport (HTTP/2 / HTTP/3), mode · **Speed test** · **Reset to recommended** (= the Pakistan fix) |
| Diagnostics | Run any `warp-cli` command, live log, copy log |

**Server test** (Fix my connection / Re-test): real test of **every** server in the list - connect, 10 pings (ping + packet loss), 5 MB download, 2 MB upload, page response. Each result shows in the server dropdown (e.g. `WG 188.114.97.169:2408   KHI  41.4 / 9.7 Mbps  27 ms  0% loss` = city, download / upload, ping, packet loss). The fastest server with low loss is applied and WARP connects. About 12 seconds per server, 3-5 minutes in all.

**First start on a PC:** installs WARP if missing (official winget package), registers a free device (asks you first), runs the server test, applies the fastest server and connects. After that the panel never connects by itself unless you turn on **Connect when the panel opens**.

**Tray:** coloured dot (green / amber / red / grey), right-click menu, and a Windows notification when auto-fix switches server. Closing the window keeps it in the tray; **Quit** from the tray menu exits.

## Install

1. Install Cloudflare WARP from <https://1.1.1.1/> and open it once (it registers your device).
2. Download this repo (Code → Download ZIP) and unzip it anywhere.
3. Double-click **`Start-WarpPanel.cmd`**.

Needs Windows 10/11. Uses only Windows PowerShell 5.1 and WPF, which come with Windows — nothing else to install. No admin rights needed.

If Windows blocks the files after download: right-click the ZIP → Properties → **Unblock**, then unzip again.

## Files

| File | Purpose |
|---|---|
| `Start-WarpPanel.cmd` | Launcher (no console window) |
| `start-minimized.vbs` | Used by "Start with Windows" (opens in the tray) |
| `WarpPanel.ps1` | The GUI |
| `lib/WarpPanel.psm1` | All `warp-cli` logic (status, fix, endpoint test) |
| `watchdog.ps1`, `watchdog-hidden.vbs` | Auto-failover check, run by the scheduled task `WarpPanel-Watchdog` |
| `tests/` | `Test-WarpPanel.ps1` (every button's code on the real client) and `Test-WarpPanelGui.ps1` (clicks the real window: no auto-connect, Stop, details, Test speed, Next server, Stop test, full server test) |
| `endpoints.json` | Server list: `wg:ip:port` = WireGuard, `ip:port` = MASQUE over HTTP/2. Put your own copy in `%LOCALAPPDATA%\WarpPanel\endpoints.json` to override |

Logs and test reports: `%LOCALAPPDATA%\WarpPanel\`.

## Limits

- Results come from one ISP in Lahore. Other ISPs may block other things — use **Fix my connection**.
- Filtering and routing change over time. A server that works today may be blocked or slow next week; the server test and Next server help with that.
- Speeds on a 30 Mbps line: WireGuard via Karachi 18–28 Mbps (2026-11-20). MASQUE over HTTP/2 via Singapore gave 20–22 Mbps on 2026-11-01, but 0.1–0.2 Mbps on 2026-11-20 when the ISP route to `162.159.x.x` was bad.
- Pages that are not hosted on Cloudflare can still take 1–3 s to start loading through WARP, even when the download speed is high (seen on 2026-11-20).
- Android: the 1.1.1.1 app has no endpoint or HTTP/2 setting, so this fix cannot be applied there. Use the phone guide instead: [phone/README.md](phone/README.md) runs WARP over plain WireGuard to the same Karachi servers with the WG Tunnel app (38.8 / 37.2 Mbps on 2026-12-06).

## Disclaimer

This tool only changes settings of Cloudflare's own WARP client, through Cloudflare's own command-line tool. It is not affiliated with Cloudflare. You are responsible for following the laws and rules of your country and your ISP.

## License

MIT — see [LICENSE](LICENSE).
