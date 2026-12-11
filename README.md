# WARP Panel 3

A small Windows control panel for the **official Cloudflare WARP client**, made for networks where WARP stopped connecting because of deep packet inspection (DPI) — tested in Pakistan, November 2026.

The panel controls the official client through `warp-cli`. Open Settings → Diagnostics to see commands and their output.

![WARP Panel](docs/screenshot-home.png)

## Updates 2026-12-12 (3.1)

- Cancel a test to restore your settings and reconnect if WARP was on.
- Repair now tries up to six routes without a speed test. Re-test all servers still measures speed.
- Auto-fix waits for a network, gives WARP time after sleep, and waits longer after each failed round.
- Each Auto-fix run gets three minutes. Slow client commands time out. Restore checks real traffic.
- Servers shows the current route, the fastest in the last test and when each route last worked. Recent failures get a one-hour break in the ranking.
- Home shows check and retry times. The panel keeps the newest 20 full-test CSV files.
- CI also checks the interface and first start offline.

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

**Update 2026-12-10 (same line, WARP+ account, WARP Panel 3.0 test):** all 13 WireGuard Karachi routes in [`endpoints.json`](endpoints.json) connect and keep **90-100% of the line's own speed**. MASQUE to `162.159.198.x` no longer connects at all, so it left the default list.

| Path (2026-12-10, 23:46 PKT) | Lands in | Ping | Down / up |
|---|---|---|---|
| Your line **without WARP** | - | 20 ms | 29-34 / 29-31 Mbps |
| **WireGuard to `188.114.96.0/22` and `162.159.193.218`** (13 routes) | **Karachi** | **25-28 ms** | **29-32 / 17-32 Mbps** |
| MASQUE over HTTP/2 to `162.159.198.27` / `.99` | - | fails | - |
| WireGuard port 500 / 4500 on `188.114.97-99.x` | - | fails | - |

Since about 8 Dec the ISP also drops some plain WireGuard handshakes, so a connect can take one extra try. The panel retries once per server before it calls a server failed.

**Update 2026-12-11 00:30–00:56 (same line, off-peak):**

| Path | Lands in | Ping | Down / up | Notes |
|---|---|---|---|---|
| No WARP | - | 19 ms | 50.4 / 49 Mbps | |
| **WireGuard `188.114.96.228:2371`** | **Karachi** | **25 ms** | **46.7 / 47 Mbps** | 93% of the line |
| MASQUE HTTP/2, 15 IPs in `162.159.198.0/24` | - | - | - | **0 of 15 connect** ("Failed to perform happy eyeballs"), although 217 of 256 IPs pass a plain TLS handshake |
| MASQUE HTTP/3, MASQUE on `188.114.96.228` / `162.159.193.218` | - | - | - | fail |

In a later sweep, 7 of 13 WireGuard servers failed to connect in a row and then worked again a few minutes later. Treat a "Failed" row as "failed at that moment", not "dead".

### DNS through WARP (2026-12-11, median lookup time)

| DNS | Through WARP | Without WARP | Blocks adult | Blocks ads |
|---|---|---|---|---|
| WARP default (Cloudflare 1.1.1.1) | **28 ms** | 20 ms | no | no |
| WARP + Families "malware" | **28 ms** | - | no | no |
| WARP + Families "malware + adult" | **28 ms** | 27 ms (1.1.1.3) | **yes** | no |
| Google 8.8.8.8 | 339 ms | 20 ms | no | no |
| AdGuard DNS 94.140.14.14 | **746 ms** (spikes to 4 s) | 106 ms | no | **yes** |
| AdGuard Family 94.140.14.15 | **639 ms** | 102 ms | **yes** | **yes** |

- In the normal WARP mode the client answers DNS itself (Windows shows `127.0.2.2`) and resolves at Cloudflare inside the tunnel. The family filter (**Settings → Family DNS filter**) is free and adds no delay.
- Using AdGuard with WARP is possible: switch WARP to mode `tunnel_only` and set Windows DNS to AdGuard (needs admin). But every new site waited 0.6–4 s for DNS in our test, so the panel does not offer it. For ad blocking, use an ad-blocking browser extension. For family filtering, use the built-in Families filter.

## The fix (works without this app)

Run in PowerShell or Command Prompt. Best on 2026-12-10 - WireGuard through Cloudflare Karachi:

```
warp-cli tunnel protocol set WireGuard
warp-cli tunnel endpoint set 188.114.96.228:2371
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
| Home | Connect or disconnect, see your route and traffic, switch to the next server, copy details or pause for gaming. **Test speed** measures download, upload and ping **with WARP and without WARP** (WARP is off for about 20 s), so you see what WARP costs you. Tunnel latency and loss on Home are client estimates. |
| Servers | Compare measured ping, loss, download and upload, and **vs direct** (download through WARP as a share of your line without WARP). Select a row, then click **Use selected server** to switch. **Test all servers** first measures your line without WARP, then each route, and connects to a verified winner. |
| Settings | Set auto-fix, the nightly server test (2-6 AM only), start with Windows, content filtering, protocol and mode. If another panel copy owns start-up or Auto-fix, Settings says which folder and offers **Use this copy**. Open Diagnostics to run `warp-cli` and copy the log. |

See the [server table](docs/screenshot-servers.png) and [settings page](docs/screenshot-settings.png). The screenshots use sample measurements.

**How speed is measured (v3):** 4 parallel downloads from `speed.cloudflare.com` for 6 seconds, then 4 parallel uploads for 6 seconds, timed from the first byte - the same idea as speed.cloudflare.com. Earlier versions downloaded one 5 MB file; on 2026-12-10 that read **13-15% lower** on the same connection (25.6 vs 29.2 Mbps, 23.4 vs 27.4 Mbps). One full test uses roughly 40 MB per server.

**Stop** is available in the shared progress bar and in the tray while a job runs. Stopping a route change or a server sweep restores the previous settings and leaves WARP paused. The server table keeps any rows measured before cancellation.

The first start reads the client and shows setup guidance. Connect explicitly from Home. Auto-connect and the nightly test are optional. The nightly test runs only between 2 and 6 AM, at least 18 hours after the last full test, and only while WARP is connected. A fresh profile needs a completed manual test first. Full tests interrupt traffic and take about 5-8 minutes.

The tray menu shows the connection state and route. It can open Servers, connect or disconnect, pause or resume for gaming, start a repair, and quit. Closing the window hides it in the tray.

## Install

1. Install Cloudflare WARP from <https://1.1.1.1/> and open it once (it registers your device).
2. Download this repo (Code → Download ZIP) and unzip it anywhere.
3. Double-click **`Start-WarpPanel.cmd`**.
4. Optional, in Settings: tick **Start with Windows** (opens in the tray at sign-in) and **Auto-fix** (checks WARP every minute and switches server if it fails).

**Upgrading from an older copy:** unzip v3 into the same folder, or open v3 from its new folder and click **Use this copy** in Settings, so Windows starts and repairs WARP with v3, not the old copy.

Needs Windows 10/11. Uses only Windows PowerShell 5.1 and WPF, which come with Windows — nothing else to install. No admin rights needed.

If Windows blocks the files after download: right-click the ZIP → Properties → **Unblock**, then unzip again.

## Files

| File | Purpose |
|---|---|
| `Start-WarpPanel.cmd` | Launcher (no console window) |
| `start-minimized.vbs` | Used by "Start with Windows" (opens in the tray) |
| `WarpPanel.ps1`, `lib/WarpPanel.xaml` | WPF event handling and layout |
| `lib/WarpPanel.psm1` | All `warp-cli` logic (status, fix, endpoint test) |
| `watchdog.ps1`, `watchdog-hidden.vbs` | Auto-fix check, run every minute by the scheduled task `WarpPanel-Watchdog` |
| `tests/` | Offline: `Test-V2Core.ps1`, `Test-V2Interface.ps1` (real WPF handlers on a fake client, run with `-STA`), `Test-HistoryConcurrency.ps1`, `Test-FirstStart.ps1`. `Test-WarpPanelGui.ps1 -Live` changes the installed client and needs a local Windows desktop. |
| `endpoints.json` | Server list: `wg:ip:port` = WireGuard, `ip:port` = MASQUE over HTTP/2, `h3:ip:port` = MASQUE over HTTP/3. Put your own copy in `%LOCALAPPDATA%\WarpPanel\endpoints.json` to override |
| `phone/` | Android guide: WARP over WireGuard to the same Karachi servers with the WG Tunnel app |

Logs and test reports: `%LOCALAPPDATA%\WarpPanel\`.

## Limits

- Results come from one ISP in Lahore. Other ISPs may block other things — use **Fix my connection**.
- Filtering and routing change over time. A server that works today may be blocked or slow next week; the server test and Next server help with that.
- Speeds on a ~30 Mbps line: WireGuard via Karachi 29-32 Mbps down on 2026-12-10 (90-100% of the line without WARP). MASQUE over HTTP/2 via Singapore gave 20-22 Mbps on 2026-11-01, 0.1-0.2 Mbps on 2026-11-20, and does not connect since 2026-12-08.
- The official client cannot send AmneziaWG junk packets, so on lines that drop plain WireGuard handshakes a connect may need a retry. The phone guide uses junk packets for that reason.
- Pages that are not hosted on Cloudflare can still take 1–3 s to start loading through WARP, even when the download speed is high (seen on 2026-11-20).
- Android: the 1.1.1.1 app has no endpoint or HTTP/2 setting, so this fix cannot be applied there. Use the phone guide instead: [phone/README.md](phone/README.md) runs WARP over WireGuard (with junk packets) to the same Karachi servers with the WG Tunnel app.

## Disclaimer

This tool only changes settings of Cloudflare's own WARP client, through Cloudflare's own command-line tool. It is not affiliated with Cloudflare. You are responsible for following the laws and rules of your country and your ISP.

## License

MIT — see [LICENSE](LICENSE).
