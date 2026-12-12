# Changelog

All notable changes to WARP Panel are documented here.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Version numbers follow [Semantic Versioning](https://semver.org/).

Early releases have been assigned consistent version numbers retrospectively.
Their original names (the commit titles) are shown in brackets for reference.
Each released version has an annotated Git tag (`v1.0.0` ... `v3.1.0`) on the commit that represents it.

Dates are commit dates in Pakistan time (UTC+5).

## [Unreleased]

### Planned

- Redesign the Windows interface to make connection status, server selection
  and recovery actions easier to understand.

## [3.1.0] - 2026-12-12 [WARP Panel 3.1]

### Added

- **Repair now** checks up to six routes without running a full speed test.
- Route health information on the Servers page, including the current route,
  the fastest route from the last test and the last successful connection.
- Auto-fix check and retry times on the Home page.
- Offline interface and first-start checks in continuous integration.

### Changed

- Cancelling a speed test, server test or repair restores the previous
  settings and attempts to reconnect if WARP was connected before the action.
- Auto-fix waits for network availability and gives WARP time to recover
  after the computer wakes from sleep.
- Auto-fix increases the delay between unsuccessful recovery attempts.
- Each Auto-fix run has a three-minute execution budget.
- Recently failed routes receive a one-hour penalty when ranking servers.
- Full server test history retains the 20 most recent CSV reports.
- **Repair now** and **Re-test all servers** are separate actions.

### Fixed

- Slow client commands can no longer wait indefinitely.
- Connection restoration checks that traffic is passing through WARP.
- Cancelling a test no longer unnecessarily disconnects an existing
  connection.
- Improved server table readability at the default window size.

## [3.0.2] - 2026-12-11 [v3: DNS + MASQUE findings, clearer Family DNS filter]

### Added

- Published DNS lookup measurements through WARP, with and without the
  Families filter (median first-lookup time, measured on 11 December 2026).
- Documented MASQUE connection tests from 11 December 2026: the official
  client connected to none of 15 tested HTTP/2 addresses.
- Explained the difference between family filtering and advertising
  blocking.

### Changed

- Renamed **Content filter** to **Family DNS filter**.
- Clarified the available malware and adult-content filtering options.
- Updated the Settings screenshot and DNS guidance.

## [3.0.1] - 2026-12-11 [v3: server list from the 10 Dec live test]

### Added

- Published direct-line and WireGuard performance measurements from the
  10 December 2026 live test on one Lahore fiber line.
- Documented the new speed test method and its comparison with the
  previous method.
- Added upgrade guidance for users with an existing installation.

### Changed

- Updated the default catalog to the 13 WireGuard routes that connected
  through Cloudflare Karachi in the 10 December 2026 server test.
- Updated the Home and Servers screenshots.
- Updated offline checks to match the new server catalog.

### Removed

- Removed two MASQUE routes from the default catalog after repeated
  connection failures on the test network. Custom MASQUE routes remain
  supported.

## [3.0.0] - 2026-12-10 [WARP Panel 3.0]

### Added

- Redesigned Windows interface using native WPF controls and a dedicated
  XAML layout.
- Separate Home, Servers and Settings pages.
- A server comparison table with download, upload, ping and packet loss.
- A direct-line speed measurement before a full server test.
- A **vs direct** column showing each route's download speed relative to
  the connection without WARP.
- A note that nightly server testing remains optional.
- A Home speed test that measures the connection with and without WARP.
- A **Use this copy** option for transferring startup and Auto-fix
  settings from an older installation.
- Offline client fixtures, interface tests, first-start tests and
  concurrent history tests.

### Changed

- Replaced the single-file speed test with four parallel transfers from
  speed.cloudflare.com for six seconds in each direction.
- Server testing retries an unsuccessful connection before marking the
  route as failed.
- First start displays setup guidance and waits for the user to connect.
- Automatic server testing is restricted to the 02:00–06:00 local-time
  window, while connected, with at least 18 hours between full tests.
- A new profile requires a completed manual server test before automatic
  testing can begin.
- Integrated the interface, tray controls and recovery work developed
  during the 2.0 development cycle.

### Fixed

- Reduced the speed measurement error caused by timing a single short
  download. On 10 December 2026 the old method read 12–15% lower than the
  new one on the same connection (two back-to-back comparisons).
- Prevented simultaneous history writes from losing recorded events.
- Another copy of the panel could silently control Windows startup and
  Auto-fix. Settings now names the folder that does.

## 2.0.0 - 2026-12-06 to 2026-12-10 [V2 development build]

**Development milestone. No standalone public release or Git tag.**

### Added

- A redesigned WPF interface with dedicated Home, Servers and Settings
  pages.
- A validation matrix covering WireGuard and MASQUE connection options
  (64 trials on 6 December 2026).
- Offline interface fixtures and isolated test directories.
- Shared progress and cancellation controls.
- Protection against concurrent writes to connection history.

### Changed

- Separated interface layout from connection management.
- Introduced passive first-start behavior.
- Improved validation of the selected route and protocol.
- Failed route changes restore the previous connection settings.

### Known limitations

- The speed test still used a single short download.
- A failed connection attempt could exclude a working server.
- An older installation could prevent the new copy from managing startup
  and Auto-fix.

The completed work was incorporated into 3.0.0, which addressed these
limitations.

## 1.2 series - 2026-12-06 to 2026-12-08 [Android companion updates]

These updates followed the 1.2.0 desktop release and were committed
separately.

### Added

- **2026-12-06** — Added an Android setup guide and a local tunnel
  configuration generator for WG Tunnel.
- **2026-12-08** — Added AmneziaWG junk packet support to the phone
  configuration workflow.
- **2026-12-08** — Added guidance on separate device registrations and
  WARP+ configuration.

### Changed

- Updated the Android guide and configuration generator to address
  intermittent WireGuard handshake failures.

Commits: [a20d1d1](https://github.com/SarmadBytes/warp-panel/commit/a20d1d1)
and [3456462](https://github.com/SarmadBytes/warp-panel/commit/3456462).

## [1.2.0] - 2026-12-06 [v4.1]

### Added

- Full testing of every configured server.
- Download, upload, ping, packet loss and page response measurements.
- Per-server results in the server selection list.
- A catalog of 15 routes selected from a 30-server test on
  6 December 2026: 13 WireGuard routes through Karachi and two MASQUE
  backup routes.
- A retry when the client remains in the Connecting state after rapid
  server changes.

### Changed

- Server selection now considers transfer speed and packet loss.
- Expanded interface tests and refreshed the screenshots.

### Fixed

- Fixed a file-locking problem that prevented Auto-fix from completing
  after trimming its log and connection history.

## [1.1.0] - 2026-11-21 [v4]

### Added

- WireGuard routes through Cloudflare Karachi.
- A **Stop** action in the main window and system tray.
- Connection details including protocol, server, location, latency,
  packet loss and live traffic.
- Session data usage and the most recent speed test result.
- **Next server** and **Copy details** actions.
- An optional **Connect when the panel opens** setting.

### Changed

- Prefer WireGuard routes through Karachi, with MASQUE over HTTP/2
  available as a fallback.
- Rank tested servers by measured download speed.
- Test actual connections before selecting a server.
- Keep completed measurements when a server test is stopped.

## [1.0.0] - 2026-11-04 [Initial public release]

### Added

- Windows control panel for the official Cloudflare WARP client.
- Connection management through the official `warp-cli` interface.
- Manual endpoint selection and automatic endpoint testing.
- MASQUE over HTTP/2 support for networks where the default connection
  failed.
- Automatic reconnection and server failover.
- System tray controls and optional startup with Windows.
- Pause for gaming and connection repair actions.
- Cloudflare Families content filtering.
- Connection diagnostics, logs and speed testing.
- First-start setup, automated checks and installation documentation.

[Unreleased]: https://github.com/SarmadBytes/warp-panel/compare/v3.1.0...main
[3.1.0]: https://github.com/SarmadBytes/warp-panel/compare/v3.0.2...v3.1.0
[3.0.2]: https://github.com/SarmadBytes/warp-panel/compare/v3.0.1...v3.0.2
[3.0.1]: https://github.com/SarmadBytes/warp-panel/compare/v3.0.0...v3.0.1
[3.0.0]: https://github.com/SarmadBytes/warp-panel/compare/v1.2.0...v3.0.0
[1.2.0]: https://github.com/SarmadBytes/warp-panel/compare/v1.1.0...v1.2.0
[1.1.0]: https://github.com/SarmadBytes/warp-panel/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/SarmadBytes/warp-panel/tree/v1.0.0
