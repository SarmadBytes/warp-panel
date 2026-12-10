"""Independently exercise the installed Windows WARP client. Run with Python 3.

Run from this checkout: python tests/Measure-LiveMatrix.py --live
Interrupts connectivity. Writes one JSON line per trial and restores the starting
configuration in finally. Only stable connected/disconnected consumer profiles
with recognized configuration are accepted. No external Python dependencies.
"""
import argparse
import datetime as dt
import ipaddress
import json
from pathlib import Path
import re
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "validation"
TRACE = "https://www.cloudflare.com/cdn-cgi/trace"


def run(args, timeout=12, data=None):
    p = subprocess.run(args, input=data, capture_output=True, timeout=timeout)
    return p.returncode, p.stdout.decode(errors="replace").strip()


def cli(*args):
    rc, out = run(["warp-cli", *args])
    if rc:
        raise RuntimeError(f"warp-cli {' '.join(args)} failed ({rc})")
    return out


def field(text, label, default=None):
    m = re.search(r"(?im)^.*?" + re.escape(label) + r":[ \t]*([^\r\n]+)", text)
    return m[1].strip() if m else default


def settings():
    s = cli("settings")
    mode = field(s, "Mode")
    protocol = field(s, "WARP tunnel protocol")
    http = field(s, "HTTP Version")
    versions = {"MASQUE (HTTP/2)": "h2-only", "MASQUE (HTTP/3)": "h3-only"}
    option = versions.get(http) or ("h3-with-h2-fallback" if "fallback" in (http or "").lower() else None)
    if mode.lower() != "warp" or protocol not in ("MASQUE", "WireGuard") or not option:
        raise ValueError("Unrecognized starting configuration; leaving client alone.")
    return dict(mode=mode, protocol=protocol, http=option, endpoint=field(s, "Override WARP endpoint"),
                protocol_default=bool(re.search(r"(?im)^\((?:default|not set)\)\s+WARP tunnel protocol:", s)),
                http_default=bool(re.search(r"(?im)^\((?:default|not set)\)\s+MASQUE Protocol Settings:", s)))


def restore(before, state):
    cli("disconnect")
    for family, key, default in [("masque-options", "http", "http_default"), ("protocol", "protocol", "protocol_default")]:
        cli("tunnel", family, *(["reset"] if before[default] else ["set", before[key]]))
    cli("tunnel", "endpoint", *(["set", before["endpoint"]] if before["endpoint"] else ["reset"]))
    if state == "Connected":
        cli("connect")
    deadline = time.monotonic() + 40
    while field(cli("status"), "Status update") != state and time.monotonic() < deadline:
        time.sleep(0.5)
    if settings() != before or field(cli("status"), "Status update") != state:
        raise RuntimeError("Starting configuration or connection state did not restore.")


def candidates():
    ids = json.loads((ROOT / "endpoints.json").read_text(encoding="utf-8-sig"))["endpoints"]
    ids += [f"wg:188.114.96.228:{p}" for p in [2408, 500, 854, 894, 908, 1180, 1701, 2371, 3138, 4500, 7559, 8886]]
    ids += [f"wg:162.159.{n}.1:2408" for n in [192, 193, 195]]
    ids += [f"{prefix}162.159.{n}.2:443" for n in [198, 197] for prefix in ["", "h3:", "auto:"]]
    ids += [f"h3:162.159.197.2:{p}" for p in [500, 1701, 4500, 4443, 8443, 8095]]
    ids += ["188.114.96.228:443", "h3:188.114.96.228:443",
            "wg:[2606:4700:100::1]:2408", "[2606:4700:102::2]:443", "h3:[2606:4700:102::2]:443"]
    return list(dict.fromkeys(ids))


def trace():
    rc, out = run(["curl.exe", "-qfsS", "--noproxy", "*", "--max-time", "4", TRACE])
    return dict(line.split("=", 1) for line in out.splitlines() if "=" in line) if not rc else {}


def transfer(upload=False):
    count = 500000 if upload else 2000000
    direction = "upload" if upload else "download"
    flags = ["--data-binary", "@-", "-H", "Content-Type: application/octet-stream"] if upload else []
    url = "https://speed.cloudflare.com/" + ("__up" if upload else f"__down?bytes={count}")
    rc, out = run(["curl.exe", "-qfsS", "--noproxy", "*", "--max-time", "10", "-o", "NUL",
                   "-w", "%{http_code} %{size_" + direction + "} %{speed_" + direction + "}", *flags, url],
                  data=bytes(count) if upload else None)
    parts = out.split()
    if rc or len(parts) != 3 or not parts[0].startswith("2") or float(parts[1]) != count:
        return None
    return round(float(parts[2]) * 8 / 1e6, 2)


def matches_transport(transport, protocol, option):
    if protocol.lower() not in transport.lower():
        return False
    if option == "h2-only":
        return bool(re.search(r"TCP|HTTP/2", transport, re.I))
    if option == "h3-only":
        return bool(re.search(r"UDP|QUIC|HTTP/3", transport, re.I))
    return True


def trial(server, window):
    start = time.monotonic()
    scheme, endpoint = next(((key, server[len(key):]) for key in ("wg:", "h3:", "auto:") if server.startswith(key)), ("", server))
    protocol = "WireGuard" if scheme == "wg:" else "MASQUE"
    option = {"h3:": "h3-only", "auto:": "h3-with-h2-fallback", "": "h2-only"}.get(scheme)
    row = dict(time=dt.datetime.now().astimezone().isoformat(timespec="seconds"), server=server, verified=False)
    cli("disconnect")
    cli("tunnel", "protocol", "set", protocol)
    if option:
        cli("tunnel", "masque-options", "set", option)
    automatic = endpoint == "default"
    cli("tunnel", "endpoint", *(["reset"] if automatic else ["set", endpoint]))
    cfg = settings()
    if cfg["endpoint"] != (None if automatic else endpoint) or cfg["protocol"] != protocol or (option and cfg["http"] != option):
        raise RuntimeError("client did not apply requested settings")
    cli("connect")
    deadline = time.monotonic() + window
    requested_ip = None if automatic else ipaddress.ip_address(endpoint.rsplit(":", 1)[0].strip("[]"))
    while time.monotonic() < deadline:
        status = cli("status")
        row["state"] = field(status, "Status update")
        row["reason"] = field(status, "Reason", "")
        if row["state"] == "Connected":
            rc, stats = run(["warp-cli", "tunnel", "stats"])
            peers = (field(stats, "Endpoints", "")).split(",")
            row["transport"] = field(stats, "Tunnel Protocol", "")
            row["peers"] = [v.strip() for v in peers if v.strip()]
            tr = trace()
            row.update(warp=tr.get("warp"), colo=tr.get("colo"))
            same_peer = (automatic and any(p not in ("::", "0.0.0.0") for p in row["peers"])) or any(str(requested_ip).lower() == p.strip("[]").lower() for p in row["peers"])
            if not rc and same_peer and matches_transport(row["transport"], protocol, option) and tr.get("warp") in ("on", "plus"):
                row["connect_s"] = round(time.monotonic() - start, 1)
                row["estimated_loss"] = field(stats, "Estimated loss")
                _, ping = run(["ping.exe", "-4", "-n", "3", "-w", "900", "1.1.1.1"])
                times = [int(n) for n in re.findall(r"(?i)time[=<](\d+)ms", ping)]
                row.update(ping_replies=len(times), ping_ms=round(sum(times)/len(times), 1) if times else None)
                row.update(down_mbps=transfer(), up_mbps=transfer(True))
                end_stats = run(["warp-cli", "tunnel", "stats"])[1]
                end_peers = [p.strip().strip("[]").lower() for p in field(end_stats, "Endpoints", "").split(",")]
                expected_peers = {p.strip("[]").lower() for p in row["peers"]} - {"::", "0.0.0.0"}
                peer_confirmed = bool(expected_peers.intersection(end_peers)) if automatic else str(requested_ip).lower() in end_peers
                row["verified"] = (peer_confirmed and matches_transport(field(end_stats, "Tunnel Protocol", ""), protocol, option)
                                   and trace().get("warp") in ("on", "plus"))
                row["reason"] = "" if row["verified"] else "route changed during measurements"
                break
        time.sleep(0.5)
    if not row["verified"] and not row.get("reason"):
        row["reason"] = "requested peer and WARP trace unconfirmed before deadline"
    row["elapsed_s"] = round(time.monotonic() - start, 1)
    return row


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--live", action="store_true", required=True)
    p.add_argument("--window", type=int, default=22)
    p.add_argument("--server", action="append")
    p.add_argument("--skip-measured", type=Path, metavar="JSONL_OR_DIR", action="append", default=[],
                   help="Skip endpoints already recorded in these JSONL files or directories")
    p.add_argument("--name", default="matrix")
    args = p.parse_args()
    if not re.fullmatch(r"[a-zA-Z0-9_-]+", args.name) or not 5 <= args.window <= 120:
        p.error("invalid output name or connection window")
    cases = args.server or candidates()
    done = set()
    for source in args.skip_measured:
        files = sorted(source.glob("*.jsonl")) if source.is_dir() else [source]
        for file in files:
            done.update(json.loads(line)["server"] for line in file.read_text(encoding="utf-8-sig").splitlines() if line.strip())
    cases = [case for case in dict.fromkeys(cases) if case not in done]
    if not cases:
        print("All requested cases are already recorded.")
        return
    before = settings()
    state = field(cli("status"), "Status update")
    if state not in ("Connected", "Disconnected"):
        raise RuntimeError("Client must be in a stable starting state.")
    OUT.mkdir(exist_ok=True)
    with (OUT / (args.name + ".jsonl")).open("x", encoding="utf-8", buffering=1) as f:
        try:
            for i, case in enumerate(cases, 1):
                try:
                    row = trial(case, args.window)
                except (RuntimeError, ValueError, subprocess.TimeoutExpired) as e:
                    row = dict(server=case, verified=False, reason=str(e))
                print(json.dumps(row), file=f, flush=True)
                print(f"{i}/{len(cases)} {case} verified={row['verified']}", flush=True)
        finally:
            restore(before, state)
            print("Starting configuration and state verified after restore.", flush=True)


if __name__ == "__main__":
    main()
