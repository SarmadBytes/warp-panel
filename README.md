# WARP Panel

[![CI](https://github.com/SarmadBytes/warp-panel/actions/workflows/ci.yml/badge.svg)](https://github.com/SarmadBytes/warp-panel/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)
![Platform: Windows](https://img.shields.io/badge/platform-Windows%2010%2F11-0078D6)
![PowerShell 5.1](https://img.shields.io/badge/PowerShell-5.1-5391FE)

A Windows tray app and control panel for the **official Cloudflare WARP client**. It tests the available servers, compares each one with your own line, and repairs the connection when WARP fails.

It is written in Windows PowerShell 5.1 and WPF, so there is nothing extra to install. It controls the official client through `warp-cli` and does not replace it.

![WARP Panel Home](docs/screenshot-home.png)

More screenshots: [Servers](docs/screenshot-servers.png) and [Settings](docs/screenshot-settings.png). The screenshots use sample measurements.

## Why WARP Panel?

On some networks the official client gets stuck on "Connecting" or shows "Failed to perform happy eyeballs". This was first seen on a fiber line in Lahore, Pakistan, on 1 November 2026. Changing the tunnel protocol and the endpoint fixed it, but the best choice kept changing over the following weeks. WARP Panel automates that work: it measures routes, picks a working one and recovers when conditions change.

The full story, with dated measurements, is in [docs/HISTORY.md](docs/HISTORY.md).

## Features

- **Connect, disconnect and switch route** from one window or from the system tray.
- **Servers table** with ping, loss, download, upload and **vs direct** (speed through WARP as a share of your line without WARP).
- **Test speed** with four parallel transfers, with and without WARP.
- **Repair now** for a quick fix and **Re-test all servers** for a full measurement.
- **Auto-fix** that checks WARP every minute and recovers it in the background.
- **Pause for gaming** to turn WARP off until you connect again.
- **Family DNS filter** (Cloudflare 1.1.1.1 for Families) inside WARP.
- **Diagnostics** to run `warp-cli` commands and copy the log.
- No admin rights needed.

## Requirements

- Windows 10 or Windows 11
- Windows PowerShell 5.1 and WPF (both ship with Windows)
- The official Cloudflare WARP client from <https://1.1.1.1/>, opened once so it registers the device

## Installation

1. Install the official WARP client from <https://1.1.1.1/> and open it once.
2. On the repository page choose **Code > Download ZIP** and unzip it anywhere. Alternatively, run `git clone https://github.com/SarmadBytes/warp-panel.git`.
3. Unblock the files, because Windows may block scripts downloaded from the internet. In PowerShell, run this in the folder:

   ```powershell
   Get-ChildItem -Recurse | Unblock-File
   ```

4. Double-click **`Start-WarpPanel.cmd`**. It opens the panel without a console window.
5. Optional, in **Settings**: tick **Start with Windows** (opens in the tray at sign-in) and **Auto-fix** (recovers WARP when it fails).

On first start the panel reads the client and shows short setup guidance. It does not connect by itself. Press the main button on **Home** to connect.

## Quick start

1. On **Home**, press the main button to connect. It uses your current WARP settings.
2. Open **Servers** and press **Re-test all servers** to measure every route. This interrupts traffic for about 5 to 8 minutes. Press **Cancel** in the progress bar to stop the test and reconnect.
3. Select a row and press **Use selected server** to switch.
4. If WARP gets stuck, press **Repair now** on **Home**.

## Updating

1. Download the new ZIP (or run `git pull` in your clone) and unzip it into the same folder, or into a new folder.
2. If you use a new folder, open the new copy, go to **Settings** and press **Use this copy for Auto-fix and start-up**. This makes Windows start and repair WARP with the new copy and not the old one.

Your settings, history and test reports are stored in `%LOCALAPPDATA%\WarpPanel` and are kept when you replace the program folder.

## Using WARP Panel

### Home

Shows the connection state, the route (server, public IP, estimated tunnel latency and loss) and traffic (live rate, this session, last speed test). A 48-segment strip shows the last 24 hours: green working, amber checking or repaired, red failed, grey off or offline.

| Button | What it does |
|---|---|
| **Repair now** | Tries up to six routes without a speed test. |
| **Next server** | Switches to the next route. |
| **Test speed** | Measures download, upload and ping with WARP and without WARP. WARP is off for about 20 seconds. |
| **Pause for gaming** | Turns WARP off until you connect again. |
| **Copy details** | Copies the current connection details. |

### Servers

| Column | Meaning |
|---|---|
| Server, City | The route and where it lands |
| Result, Last OK | The last test result and when the route last worked |
| Ping, Loss | Latency and packet loss |
| Down, Up | Speed in Mbps |
| vs direct | Download through WARP as a share of your line without WARP |

Buttons: **Re-test all servers** and **Use selected server**. The page also shows the current route, the fastest route in the last test and when each route last worked. A route that failed recently gets a one-hour break in the ranking.

![Servers](docs/screenshot-servers.png)

### Settings

| Setting | What it does |
|---|---|
| **Auto-fix** | Recovers the connection when WARP fails. Checks every minute. |
| **Nightly server test** | Tests all servers once a night, between 2 and 6 AM, while WARP is connected. It keeps the fastest route. It cuts traffic for a few minutes. |
| **Start with Windows** | Opens in the system tray at sign-in. |
| **Connect when the panel opens** | Connects at start. A manual pause stays in effect until you connect again. |
| **Family DNS filter** | **Off**, **Block malware**, or **Block malware + adult**. Applies only while WARP is connected. |
| **Advanced connection settings** | **Protocol** (WireGuard, MASQUE), **MASQUE HTTP** and **Mode**. Press **Use recommended server** to go back to the catalog default. Changes can interrupt the connection. |
| **Diagnostics** | Run `warp-cli` arguments (for example `tunnel stats`), see the activity log and press **Copy log**. |

![Settings](docs/screenshot-settings.png)

### System tray

Closing the window hides it in the tray. The tray menu shows the state and route and offers **Open WARP Panel**, **Servers**, connect or disconnect, **Pause for gaming**, **Repair now** and **Quit**. While a job runs you can also stop it from the tray.

## How it works

The panel runs `warp-cli` for every action: protocol, endpoint, mode, connect and status. It checks that traffic really passes through WARP before it calls a route working. **Cancel** during a speed test, server test or Repair restores the previous settings and reconnects if WARP was on. **Stop** during a connect or a server switch leaves WARP off on purpose.

### Automatic recovery

Auto-fix runs from a scheduled task named `WarpPanel-Watchdog`. It waits for a network, gives WARP time after sleep, and waits longer after each failed round. Each run gets three minutes and slow client commands time out. After a repair it checks real traffic. A manual pause stops Auto-fix from reconnecting.

### Speed testing

The test uses four parallel downloads from `speed.cloudflare.com` for six seconds, then four parallel uploads for six seconds, timed from the first byte. **Re-test all servers** first measures your line without WARP, then each route, so **vs direct** has a baseline. A server that fails to connect is retried once before it is marked failed.

## Measured results

One fiber line in Lahore, Pakistan, measured with WARP Panel 3.0 using four parallel streams for six seconds each way:

| Date | Connection | Down | Up | Ping |
|---|---|---:|---:|---:|
| 10 Dec 2026 | Direct, no WARP | 34.2 Mbps | 29.2 Mbps | 20 ms |
| 10 Dec 2026 | WARP+ via Karachi (WireGuard) | 31.9 Mbps | 20.9 Mbps | 25 ms |
| 10 Dec 2026 | WARP connected: single 5 MB download vs parallel (earlier vs current method) | 25.6 vs 29.2 Mbps | - | - |

Results depend on your ISP, route and time of day. More dated measurements, including MASQUE and DNS tests, are in [docs/HISTORY.md](docs/HISTORY.md).

## Android companion guide

The Android workflow is separate from the Windows app. It uses the WG Tunnel app to run WARP over WireGuard to the same servers. See [phone/README.md](phone/README.md).

## Privacy and local data

Everything stays on your PC in `%LOCALAPPDATA%\WarpPanel`: settings, connection history (`history.csv`), route health, saved test results and the newest 20 full-test CSV reports. The panel has no accounts and no analytics. Speed tests contact `speed.cloudflare.com`. WARP itself is handled by the official client.

## FAQ and troubleshooting

**WARP is stuck on Connecting.** Press **Repair now** on Home. If it still fails, open **Settings > Diagnostics**, run `tunnel stats` or `status`, and press **Copy log**. Enabling **Auto-fix** keeps trying in the background.

**Why does a working server sometimes fail a test?** Some networks drop handshakes at times. A route may fail once and work minutes later. Treat "failed" as "failed at that moment". The panel retries once and gives recent failures a one-hour break.

**Why is my speed different from the table above?** ISP routing, congestion, your line speed and the time of day all change results. Compare using **vs direct**.

**Repair now or Re-test all servers?** **Repair now** tries up to six routes without a speed test. **Re-test all servers** measures everything and interrupts traffic for about 5 to 8 minutes.

**What happens if I cancel a test?** The previous settings are restored. If WARP was on, the panel reconnects.

**Why does WARP turn off during Test speed?** The panel first measures your line without WARP, for about 20 seconds, then restores the connection.

**Why are Start with Windows or Auto-fix unavailable?** Another copy of the panel owns them. Settings names the folder. Press **Use this copy for Auto-fix and start-up**.

**Does the Family DNS filter block ads?** No. It blocks malware, and optionally adult content. In our 11 Dec 2026 test it added no delay (28 ms median first lookup through WARP, with or without the filter).

**Can I use my own server list?** Yes. Copy `endpoints.json` to `%LOCALAPPDATA%\WarpPanel\endpoints.json` and edit it. Formats: `wg:ip:port` for WireGuard, `ip:port` for MASQUE over HTTP/2, `h3:ip:port` for MASQUE over HTTP/3. Delete your copy to return to the supplied list.

## Uninstall and restore

1. Open **Settings** and untick **Start with Windows** and **Auto-fix**.
2. Right-click the tray icon and choose **Quit**.
3. Delete the program folder.
4. Optional: delete `%LOCALAPPDATA%\WarpPanel` to remove settings and history.
5. Optional: reset the official client to its defaults:

   ```powershell
   warp-cli tunnel endpoint reset
   warp-cli tunnel masque-options reset
   warp-cli tunnel protocol reset
   ```

## Versions and project history

- [CHANGELOG.md](CHANGELOG.md): every version from 1.0.0 (4 Nov 2026) to today, with Git tags `v1.0.0` ... `v3.1.0`
- [docs/HISTORY.md](docs/HISTORY.md): the project story and the measurements behind each version
- [Tags](https://github.com/SarmadBytes/warp-panel/tags): browse or download any earlier version

## Development and testing

| Path | Purpose |
|---|---|
| `WarpPanel.ps1`, `lib/WarpPanel.xaml` | Interface and event handling |
| `lib/WarpPanel.psm1` | All `warp-cli` logic |
| `watchdog.ps1` | Auto-fix check |
| `endpoints.json` | Default server list |
| `tests/` | Offline tests |

CI (GitHub Actions, `windows-latest`) parses every PowerShell file and runs the offline core, history, interface and first-start tests. `tests/Test-WarpPanelGui.ps1 -Live` changes the installed client, so run it only on a local Windows desktop.

## Contributing

Open an issue for connection problems. Include the Windows version, panel version and the Diagnostics log. Remove IP addresses, account details and other personal data from screenshots and logs before you post them.

## Disclaimer

WARP Panel is an independent project and is not affiliated with Cloudflare. It only changes settings of the official WARP client through `warp-cli`. Network availability varies, and you are responsible for following your local laws and ISP rules.

## License

Released under the [MIT License](LICENSE).
