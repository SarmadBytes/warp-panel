# WARP Panel

A small Windows control panel for the **official Cloudflare WARP client**, made for networks where WARP stopped connecting because of deep packet inspection (DPI) — tested in Pakistan, November 2026.

The panel controls the official client through `warp-cli`. Open Settings → Diagnostics to see commands and their output.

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

![Home with sample data](docs/screenshot-home.png)

| Page | What you can do |
|---|---|
| Home | Connect or disconnect, see your route and traffic, run a download test, switch to the next server, copy details or pause for gaming. Tunnel latency and loss on Home are client estimates. |
| Servers | Compare measured ping, loss, download and upload. Select a row, then click **Use selected server** to switch. **Test all servers** checks each configured route and connects to a verified winner. |
| Settings | Set auto-fix, daily testing, startup, content filtering, protocol and mode. Open Diagnostics to run `warp-cli` and copy the log. |

See the [server table](docs/screenshot-servers.png) and [settings page](docs/screenshot-settings.png). The screenshots use sample measurements.

**Stop** is available in the shared progress bar and in the tray while a job runs. Stopping a route change or a server sweep restores the previous settings and leaves WARP paused. The server table keeps any rows measured before cancellation.

The first start reads the client and shows setup guidance. Connect explicitly from Home. Auto-connect and daily testing are optional. After a v4 upgrade, wait at least 24 hours before automatic testing. A fresh profile needs a completed manual test first. Full tests interrupt traffic and can take several minutes.

The tray menu shows the connection state and route. It can open Servers, connect or disconnect, pause or resume for gaming, start a repair, and quit. Closing the window hides it in the tray.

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
| `WarpPanel.ps1`, `lib/WarpPanel.xaml` | WPF event handling and layout |
| `lib/WarpPanel.psm1` | All `warp-cli` logic (status, fix, endpoint test) |
| `watchdog.ps1`, `watchdog-hidden.vbs` | Auto-failover check, run by the scheduled task `WarpPanel-Watchdog` |
| `tests/` | `Test-WarpPanel.ps1` uses offline fixtures by default. `Test-WarpPanelGui.ps1 -Live` changes the installed client and requires separate approval and a local Windows desktop. |
| `endpoints.json` | Server list: `wg:ip:port` = WireGuard, `ip:port` = MASQUE over HTTP/2. Put your own copy in `%LOCALAPPDATA%\WarpPanel\endpoints.json` to override |

Logs and test reports: `%LOCALAPPDATA%\WarpPanel\`.

## Limits

- Results come from one ISP in Lahore. Other ISPs may block other things — use **Fix my connection**.
- Filtering and routing change over time. A server that works today may be blocked or slow next week; the server test and Next server help with that.
- Speeds on a 30 Mbps line: WireGuard via Karachi 18–28 Mbps (2026-11-20). MASQUE over HTTP/2 via Singapore gave 20–22 Mbps on 2026-11-01, but 0.1–0.2 Mbps on 2026-11-20 when the ISP route to `162.159.x.x` was bad.
- Pages that are not hosted on Cloudflare can still take 1–3 s to start loading through WARP, even when the download speed is high (seen on 2026-11-20).
- Android: the 1.1.1.1 app has no endpoint or HTTP/2 setting, so this fix cannot be applied there. A router-level setup is the way to cover phones (planned).

## Disclaimer

This tool only changes settings of Cloudflare's own WARP client, through Cloudflare's own command-line tool. It is not affiliated with Cloudflare. You are responsible for following the laws and rules of your country and your ISP.

## License

MIT — see [LICENSE](LICENSE).
