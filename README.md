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

Filtering changes day to day: on 2026-11-02 the same line also connected through `162.159.198.2`, and connects took 5–30 s (the client retries about every 6 s). That is why the panel has **Find best endpoint** and **Auto-failover**.

## The fix (works without this app)

Run in PowerShell or Command Prompt:

```
warp-cli tunnel protocol set MASQUE
warp-cli tunnel masque-options set h2-only
warp-cli tunnel endpoint set 162.159.198.10:443
warp-cli mode warp
warp-cli connect
```

Check it: open <https://www.cloudflare.com/cdn-cgi/trace> — you want `warp=on`.

Undo: `warp-cli tunnel endpoint reset` and `warp-cli tunnel masque-options reset`.

Side note: websites still see your real country (`loc=PK`), even though the traffic leaves Cloudflare in Singapore. This is normal WARP behaviour, so banks, Upwork and Google do not flag your account as "logged in from abroad".

## What the panel adds

![Home](docs/screenshot-home.png) ![Settings](docs/screenshot-settings.png)

**Home** (same layout as the Cloudflare One Client): one button, the state, best server + ping, the country websites see, auto-fix status, and two links - **Pause for gaming** and **Fix my connection**.

**Settings** (Windows 11 settings-card layout, one page, no scrolling):

| Group | Setting |
|---|---|
| Connection | **Server** - all servers sorted by ping, best first; Re-test · **Content filter** - Off / Malware / Malware + adult (1.1.1.1 for Families) |
| Automatic | **Auto-fix** - every minute: reconnects if WARP drops, switches to the next server (best ping first, in a loop) if it stops carrying traffic. Never reconnects after you pause it · **Daily server test** · **Start with Windows** (tray) |
| Expert | Protocol (MASQUE / WireGuard), transport (HTTP/2 / HTTP/3), mode · **Speed test** · **Reset to recommended** (= the Pakistan fix) |
| Diagnostics | Run any `warp-cli` command, live log, copy log |

**First start on a PC:** installs WARP if missing (official winget package), registers a free device (asks you first), tests all servers, picks the lowest ping, applies the fix and connects - by itself. Servers are re-tested every 24 hours.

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
| `tests/` | `Test-WarpPanel.ps1` (every button's code on the real client) and `Test-WarpPanelGui.ps1` (clicks the real window) |
| `endpoints.json` | Endpoint list. Put your own copy in `%LOCALAPPDATA%\WarpPanel\endpoints.json` to override |

Logs and test reports: `%LOCALAPPDATA%\WarpPanel\`.

## Limits

- Results come from one ISP in Lahore. Other ISPs may block other things — use **Find best endpoint**.
- Filtering changes over time. An endpoint that works today may be blocked next month; auto-failover helps with that.
- HTTP/2 over TCP is slower than QUIC: on a 30 Mbps line we measured 20–22 Mbps through WARP (direct: 28.6 Mbps), ~350–550 ms web latency via Singapore.
- Android: the 1.1.1.1 app has no endpoint or HTTP/2 setting, so this fix cannot be applied there. A router-level setup is the way to cover phones (planned).

## Disclaimer

This tool only changes settings of Cloudflare's own WARP client, through Cloudflare's own command-line tool. It is not affiliated with Cloudflare. You are responsible for following the laws and rules of your country and your ISP.

## License

MIT — see [LICENSE](LICENSE).
