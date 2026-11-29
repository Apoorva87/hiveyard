#!/usr/bin/env python3
"""Read-only health checks for the local Hiveyard stack."""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from html.parser import HTMLParser
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
PRIVATE = Path(os.environ.get("HIVEYARD_PRIVATE_DIR", Path.home() / ".hiveyard"))
GUEST = ["container", "exec", "--user", "1000:1000", "hiveyard-agent-openclaw"]


def run(*args, data="", env=None):
    p = subprocess.run(args, cwd=ROOT, input=data, text=True, stdout=subprocess.PIPE,
                       stderr=subprocess.DEVNULL, timeout=10, check=True, env=env)
    return p.stdout


def http(url, *flags):
    return run("curl", "--disable", "--noproxy", "*", "-fsS", "--max-time", "4", *flags, url)


def guarded(check, failure, level):
    try:
        detail = check()
        if detail:
            return "OK", detail
    except (OSError, subprocess.SubprocessError, ValueError, LookupError, TypeError, AttributeError):
        pass
    return level, failure


def desktop_app():
    names = run("ps", "-U", str(os.getuid()), "-o", "comm=").splitlines()
    return any(p.strip() == "Buzz" or p.endswith("/Buzz.app/Contents/MacOS/Buzz") for p in names) and "process running"


def relay():
    state = Path(os.environ.get("HIVEYARD_RELAY_STATE",
                 Path(os.environ.get("XDG_STATE_HOME", Path.home()/".local/state")) / "hiveyard/relay"))
    # The public certificate pins the relay on this Mac. Override the hostname for custom deployments.
    host = os.environ.get("HIVEYARD_RELAY_HOST", "localhost")
    if not re.fullmatch(r"[a-zA-Z0-9.-]+", host):
        return False
    status = http("https://" + host + ":8443/_readiness", "--cacert", str(state/"root.crt"),
                  "--resolve", f"{host}:8443:127.0.0.1", "-o", os.devnull, "-w", "%{http_code}")
    return status == "200" and "TLS and readiness passed"


def subscription(runtime):
    script = '''. config/buzz/runtime.sh
binary=$(managed_binary "$1") || exit 1
if [[ $1 == codex ]]; then export CODEX_HOME="$buzz_data/codex-home"; fi
"${1}_plan" "$binary"'''
    run("bash", "-c", script, "health", runtime)
    return "Buzz-managed CLI signed in"


def channel():
    state = json.loads(run(*GUEST, "node", "/app/openclaw.mjs", "channels", "status", "--probe", "--json"))
    accounts = state["channelAccounts"]["buzz"]
    return any(a.get("configured") and a.get("running") and a.get("connected") and
               (a.get("probe") or {}).get("ok") for a in accounts) and "gateway and Buzz connected"


def desktop():
    script = """const s = require('net').connect(5900,'127.0.0.1'); let banner = '';
s.setTimeout(2000, () => process.exit(1)); s.on('error', () => process.exit(1));
s.on('data', b => { banner += b.toString(); if (banner.length >= 12) process.exit(banner.startsWith('RFB 003.008\\n') ? 0 : 1); });
s.on('end', () => process.exit(1));"""
    run(*GUEST, "node", "-e", script)
    return "TigerVNC answered in guest"


def brain():
    h = json.loads(http("http://127.0.0.1:3131/health?deep=1"))
    return h.get("status") == "ok" and h.get("deep") is True and h.get("engine") == "pglite" and "PGLite deep health passed"


def grant(role):
    if role == "openclaw":
        claim = json.loads(run(*GUEST, "node", "/config/gbrain-call.mjs", "whoami"))
    else:
        output = run("config/gbrain/call", "whoami", data="{}", env=dict(os.environ,
                     ROLE_TOKEN_FILE=str(PRIVATE / "gbrain" / (role + ".token")), GBRAIN_URL="http://127.0.0.1:3131/mcp"))
        event = next((s[5:] for s in output.splitlines() if s.startswith("data:")), output)
        claim = json.loads(json.loads(event)["result"]["content"][0]["text"])
    source = "agent-" + role
    expected = {source, "shared-core"} if role == "openclaw" else {source, "shared-core", "project-smoke"}
    return (claim["access"]["member"] == role and claim["write_source"] == source and
            set(claim["read_sources"]) == expected and "scoped grant confirmed")


def jaeger():
    state = json.loads(http("http://127.0.0.1:16686/api/v3/services"))
    return isinstance(state, dict) and (not state or isinstance(state.get("services"), list)) and "query API answered on 16686"


def ingest():
    for port in (14317, 14318):
        with socket.create_connection(("127.0.0.1", port), timeout=2):
            pass
    return "gRPC and HTTP ports listening"


def dashboard():
    headers = http("http://127.0.0.1:18790/desktop", "-D", "-", "-o", os.devnull)
    return " 302 " in headers.splitlines()[0] and "location: /#screen-sharing" in headers.lower() and "session launcher responding"


class CommandList(HTMLParser):
    """The command examples in the operator guide also serve as the terminal reference."""
    label = None

    def handle_starttag(self, tag, attrs):
        if tag == "code":
            self.label = dict(attrs).get("data-command")

    def handle_endtag(self, tag):
        if tag == "code":
            self.label = None

    def handle_data(self, data):
        if self.label:
            print(f"  {self.label:22}  {data}")


def commands():
    print("\nCommon commands")
    CommandList().feed((ROOT / "site/help.html").read_text())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--commands-only", action="store_true", help="show only the operator command reference")
    parser.add_argument("--color", choices=["auto", "always", "never"], default="auto")
    args = parser.parse_args()
    if args.commands_only:
        commands()
        return 0
    color = args.color == "always" or (args.color == "auto" and sys.stdout.isatty() and
                                      not os.environ.get("NO_COLOR") and os.environ.get("TERM") != "dumb")
    rows = []
    try:
        running = set(run("container", "list", "--quiet").splitlines())
    except (OSError, subprocess.SubprocessError):
        running = None
    rows.append(("Apple Container", "OK" if running is not None else "FAIL",
                 "inventory available" if running is not None else "inventory unavailable · run ./hiveyard doctor"))
    for suffix, name in (("buzz-pg","PostgreSQL"), ("buzz-redis","Redis"), ("buzz-silo","Silo object storage"),
                         ("buzz-relay","Buzz relay"), ("buzz-tls","Caddy TLS"), ("gbrain","GBrain VM"),
                         ("jaeger","Jaeger VM"), ("agent-openclaw","OpenClaw VM")):
        alive = running is not None and "hiveyard-" + suffix in running
        rows.append((name, "SKIP" if running is None else ("OK" if alive else "FAIL"),
                     "inventory unavailable" if running is None else ("VM running" if alive else "VM stopped or absent")))
    probes = [
        ("Relay HTTPS", relay, "check relay hostname, CA and port 8443", "FAIL"),
        ("Buzz desktop", desktop_app, "desktop process unavailable", "FAIL"),
        ("Claude coordinator", lambda: subscription("claude"), "check managed Claude login in Buzz", "FAIL"),
        ("Codex builder", lambda: subscription("codex"), "check managed Codex login in Buzz", "FAIL"),
        ("OpenClaw channel", channel, "Buzz connection unverified · check agent logs", "FAIL"),
        ("OpenClaw desktop", desktop, "optional TigerVNC desktop unavailable", "WARN"),
        ("GBrain database", brain, "deep health unavailable on port 3131", "FAIL"),
        *((f"GBrain / {role}", lambda r=role: grant(r), "expected agent grant unavailable", "FAIL")
          for role in ("coordinator", "builder", "openclaw")),
        ("Jaeger query", jaeger, "query API unavailable on port 16686", "FAIL"),
        ("Jaeger ingestion", ingest, "check listener ports 14317 and 14318", "FAIL"),
        ("Live dashboard", dashboard, "on demand · start with ./hiveyard dashboard --live", "WARN"),
    ]
    with ThreadPoolExecutor(max_workers=5) as pool:
        jobs = [(name, pool.submit(guarded, check, failure, level)) for name, check, failure, level in probes]
        rows.extend((name, *job.result()) for name, job in jobs)
    result = print_health(rows, color)
    commands()
    return result


def print_health(rows, color):
    print("Hiveyard health · full stack\n")
    counts = Counter()
    for name, level, info in rows:
        label = level.ljust(4)
        if color:
            shade = {"OK":32, "WARN":33, "FAIL":31, "SKIP":36}[level]
            label = f"\033[1;{shade}m{label}\033[0m"
        print(f"  {label}  {name:22}  {info}")
        counts[level] += 1
    print("\n" + " · ".join(f"{counts[s]} {s}" for s in ("OK","WARN","FAIL","SKIP")))
    return int(bool(counts["FAIL"]))


if __name__ == "__main__":
    sys.exit(main())
