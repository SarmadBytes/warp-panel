# The story behind WARP Panel

WARP Panel started with a connection problem in Pakistan.

On 1 November 2026, the official Cloudflare WARP client stopped connecting
reliably on a fiber connection in Lahore. The same problem affected both
Windows and Android.

Changing the tunnel protocol and testing alternative Cloudflare endpoints
restored a working connection.

That discovery became a small Windows application for managing the
official client, testing routes and recovering from failures.

## Timeline

| Date | Version | Milestone |
|---|---|---|
| 1 Nov 2026 | Investigation | Found working MASQUE over HTTP/2 endpoints. |
| 4 Nov 2026 | 1.0.0 | Published the first Windows control panel. |
| 21 Nov 2026 | 1.1.0 | Introduced WireGuard routes through Karachi. |
| 6 Dec 2026 | 1.2.0 | Added full server testing and fixed Auto-fix. |
| 6–8 Dec 2026 | Android | Published the phone guide and updated tunnel configuration. |
| 6–10 Dec 2026 | 2.0.0 | Developed and tested a separate interface rebuild. |
| 10 Dec 2026 | 3.0.0 | Released the redesigned panel and direct-line speed comparison. |
| 11 Dec 2026 | 3.0.1 | Updated the default catalog using live measurements. |
| 11 Dec 2026 | 3.0.2 | Published DNS and MASQUE findings. |
| 12 Dec 2026 | 3.1.0 | Improved recovery, cancellation and route health reporting. |

## 1.0 — Finding a working connection

On 1 November 2026, WireGuard, MASQUE over HTTP/3 and the default
MASQUE over HTTP/2 endpoint all failed on the test connection.

An endpoint sweep on 1 November using the official client in HTTP/2-only
mode found that **47 of 51 tested addresses** in the
`162.159.198.0/24` MASQUE range connected.

The following day, the previously failing default endpoint worked again.

The first public version therefore included endpoint selection, automatic
failover, system tray controls, diagnostics and family filtering.

## 1.1 and 1.2 — A connected tunnel can still be unusable

By 20 November 2026, the MASQUE route through Singapore had become
extremely slow.

| Route tested on 20 Nov 2026 | Ping | Download |
|---|---:|---:|
| MASQUE over HTTP/2 through Singapore | 270–430 ms | 0.1–0.2 Mbps |
| WireGuard through Karachi | ~27 ms | 18–28 Mbps |

WireGuard had become usable again on several Cloudflare routes through
Karachi. Version 1.1 made those routes the first choice.

Version 1.2 expanded server testing to measure download, upload, ping,
packet loss and page response for every configured server.

An Android companion guide followed. On 8 December, intermittent WireGuard
handshake failures led to updated guidance on separate device registrations
and AmneziaWG junk packets.

## 2.0 — Rebuilding and testing the interface

The 2.0 development build introduced a redesigned interface and more
offline testing.

On 6 December 2026, a live validation matrix covered 64 trials across
59 distinct protocol and endpoint combinations. Each trial applied the
settings, read them back and checked Cloudflare's traffic trace. A verified
connection then ran three pings, a 2 MB download and a 0.5 MB upload.

Of those, 23 established a verified connection. Repeats count separately.

Later testing exposed two limits: one failed attempt could exclude a
working route, and the speed test underestimated throughput.

This work became part of version 3.0. There was no public 2.0 release.

## 3.0 — Measuring the connection more accurately

Version 1.2 and the 2.0 build measured download speed using a single 5 MB
file. Connection setup and the initial increase in TCP transfer speed affected
the result.

At 11:56 PM on 10 December 2026, two back-to-back comparisons on the same
active WARP connection and the same route set the single-file method
against four parallel downloads over six seconds.

| Test | Single 5 MB download | Parallel downloads |
|---|---:|---:|
| First comparison | 25.6 Mbps | 29.2 Mbps |
| Second comparison | 23.4 Mbps | 27.4 Mbps |

The older method read **12–15% lower** in both comparisons.

Version 3.0 introduced parallel download and upload measurements, a
direct-line baseline and a retry for unsuccessful server connections.

The panel's own with-and-without-WARP test (WARP+ account, same minute,
four parallel streams) recorded these results on the same line.

| Connection | Download | Upload | Ping |
|---|---:|---:|---:|
| Direct | 34.2 Mbps | 29.2 Mbps | 20 ms |
| WARP+ through Karachi | 31.9 Mbps | 20.9 Mbps | 25 ms |

All 13 WireGuard routes in the updated catalog connected in that evening's
server test (11:46 PM). Connections stayed intermittent: in a later sweep on
11 December (00:48–00:56), 6 of 13 connected.

## 3.0.1 and 3.0.2 — Following changing network conditions

MASQUE connection failures had been observed since 8 December 2026.

On 11 December (00:29–00:56), the official client failed to connect to all
15 tested MASQUE HTTP/2 addresses in `162.159.198.0/24`, even though a
separate TLS handshake sweep succeeded on 217 of 256 addresses in that
range.

MASQUE was removed from the default catalog. Custom routes remained
available.

DNS testing in the same session measured a median first-lookup time of
28 ms through WARP for both standard Cloudflare DNS and its Families
filtering options.

## 3.1 — Making recovery more predictable

Version 3.1 separated quick repairs from full performance tests.

It added connection restoration after cancellation, time limits for
recovery operations, increasing delays between failed attempts and a
record of when each route last worked.

The offline test suite runs against a fake client, so it never changes the installed WARP client.

## What comes next

The next planned milestone is an interface redesign.


## About these measurements

The results above come from one fiber connection in Lahore, Pakistan,
measured on the dates shown (some with a WARP+ account).
Network filtering, routing, congestion and client behavior can change
over time.

Performance on another connection may differ.

See the [changelog](../CHANGELOG.md) for individual release changes
and the [README](../README.md) for installation and usage.
