"""Write a private, offline report from the two handoff workspaces and contained bot."""
import argparse
import html
import json
import os
import re
import subprocess
import tempfile
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path
from typing import NamedTuple, Optional

from usage_history import UsageHistory

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
BUZZ = Path.home() / "Library/Application Support/Buzz"
FIELDS = ("Fresh input", "Cache read", "Cache write", "Output")
ROOM_SQL = """
SELECT json_build_object('room',c.name,'event',encode(e.id,'hex'),'time',e.created_at,
    'role',m.role,'author',encode(e.pubkey,'hex'),
    'refs',(SELECT json_agg(json_build_array(t->>0,t->>1,CASE WHEN t->>3 IN ('root','reply','mention') THEN t->>3 END))
            FROM jsonb_array_elements(e.tags) t WHERE t->>0 IN ('e','p')
            AND t->>1 ~ '^[0-9a-f]{64}$'))
FROM events e JOIN channels c ON c.id=e.channel_id
LEFT JOIN channel_members m ON m.channel_id=e.channel_id AND m.pubkey=e.pubkey
    AND m.removed_at IS NULL
WHERE e.created_at >= now() - interval '30 days' AND e.kind=9 AND c.name IN ('project-smoke','containment-lab')
ORDER BY e.created_at,e.id
"""


def run(*args):
    return subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          check=True, text=True, timeout=25).stdout


def counts(usage, keys):
    values = tuple(usage.get(k, 0) for k in keys)
    if not any(k in usage for k in keys) or any(type(v) is not int or v < 0 for v in values):
        raise ValueError("Invalid usage")
    return values


class RequestUsage(NamedTuple):
    tokens: tuple
    model: Optional[str]
    timestamp: Optional[str]


def read_session(path, runtime, workspace):
    requests, turn_models, calls = {}, {}, {}
    limits = None
    snapshot = None
    with path.open() as source:
        for index, line in enumerate(source):
            if not line.endswith("\n"):
                break  # A running harness may still be appending this record.
            row = json.loads(line)
            kind = row.get("type")
            payload = row.get("payload") or {}
            if runtime == "Builder":
                if index == 0 and (kind != "session_meta" or
                                   payload.get("originator") != "buzz_codex_plugin" or
                                   payload.get("cwd") != str(workspace)):
                    return None
                if kind == "turn_context" and payload.get("turn_id") and payload.get("model"):
                    turn_models[payload["turn_id"]] = payload["model"]
                if kind == "token_usage_record" and payload.get("response_id"):
                    u = payload["usage"]
                    input_total, read, write, out = counts(u, (
                        "input_tokens", "cached_input_tokens", "cache_write_input_tokens", "output_tokens"))
                    # Preserve the native total; classify cache writes only when the partition reconciles.
                    fresh = u["total_tokens"] - out - read - write
                    if fresh < 0 or input_total not in (fresh + read, fresh + read + write):
                        raise ValueError("Unrecognized Codex token accounting")
                    model = payload.get("model") or turn_models.get(payload.get("turn_id"))
                    requests[payload["response_id"]] = RequestUsage(
                        (fresh, read, write, out), model, row.get("timestamp"))
                if kind == "event_msg" and payload.get("type") == "token_count":
                    rl = payload.get("rate_limits") or {}
                    if any(rl.get(k) for k in ("primary", "secondary")):
                        limits = (row["timestamp"], rl)
                if kind == "response_item" and payload.get("type") in ("function_call", "custom_tool_call"):
                    calls[payload["call_id"]] = payload.get("name", "tool")
            else:
                if kind == "assistant":
                    msg = row.get("message") or {}
                    if row.get("requestId") and msg.get("usage"):
                        request = row["requestId"]
                        values = counts(msg["usage"], (
                            "input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens", "output_tokens"))
                        requests[request] = RequestUsage(values, msg.get("model"), row.get("timestamp"))
                    for block in msg.get("content", []):
                        if isinstance(block, dict) and block.get("type") == "tool_use":
                            calls[block["id"]] = block.get("name", "tool")
                if kind == "cost-state" and row.get("modelUsage"):
                    snapshot = row["modelUsage"]
    # A snapshot can predate the final turn. Use its auxiliary models only when
    # the overlapping request-model totals reconcile exactly.
    if snapshot:
        models = {r.model for r in requests.values()}
        for model in models:
            measured = tuple(map(sum, zip(*(r.tokens for r in requests.values() if r.model == model))))
            if model not in snapshot or measured != counts(snapshot[model], (
                    "inputTokens", "cacheReadInputTokens", "cacheCreationInputTokens", "outputTokens")):
                snapshot = None
                break
    if snapshot:
        for model, usage in snapshot.items():
            if model not in models:
                values = counts(usage, (
                    "inputTokens", "cacheReadInputTokens", "cacheCreationInputTokens", "outputTokens"))
                requests["aux " + model] = RequestUsage(values, model, None)
    return requests, Counter(calls.values()), limits


def escape(value):
    return html.escape(str(value))


def detail(label, value, body, tone="", opened=False):
    state = " open" if opened else ""
    return (f'<details class="{tone}"{state}><summary><span>{escape(label)}</span>'
            f'<b>{escape(value)}</b></summary><div class="inside">{body}</div></details>')


def note(text):
    return f'<p>{escape(text)}</p>'


def panel(title, rows):
    return f'<section><h2>{escape(title)}</h2>{"".join(rows)}</section>'


def breakdown(values):
    return "".join(detail(k, f"{v:,}", note(explanation)) for k, v, explanation in zip(
        FIELDS, values, ("Input outside the cache read and write buckets.", "Input served from cache.",
                         "Input written to cache.", "Generated tokens, including reasoning when counted by the runtime.")))


def date_label(seconds):
    return datetime.fromtimestamp(seconds, timezone.utc).astimezone().strftime("%Y-%m-%d %H:%M %Z")


def quota(label, used, reset, sampled):
    expired = reset and datetime.now().timestamp() >= reset
    value = "Expired" if expired else f"{100 - used:g}% left"
    return detail(label + " · " + sampled, value, note(f"Observed {sampled}. Window used {used:g}%. "
                                    f"Resets {date_label(reset) if reset else 'at an unavailable time'}. "
                                    "Usage elsewhere on the account can change this reading."))


def collect_native(root, name, warnings, history):
    workspace = root / ".local/handoff" / ("planning" if name == "Coordinator" else "builder")
    if name == "Coordinator":
        directory = Path.home() / ".claude/projects" / re.sub(r"[^A-Za-z0-9-]", "-", str(workspace))
        files = directory.glob("*.jsonl")
    else:
        files = (BUZZ / "codex-home/sessions").glob("*/*/*/rollout-*.jsonl")
    totals, session_rows, tools, latest = Counter(), [], Counter(), None
    for path in sorted(files):
        try:
            session = read_session(path, name, workspace)
        except (OSError, ValueError, KeyError, TypeError):
            warnings.append(f"{name} · skipped an unreadable or incomplete session")
            continue
        if session is None:
            continue
        requests, calls, limit = session
        if limit and (latest is None or limit[0] > latest[0]):
            latest = limit
        if not requests:
            warnings.append(f"{name} · a session has no supported usage records")
            continue
        request_rows = []
        for key, request in requests.items():
            values = request.tokens
            history.add(request.timestamp, request.model, sum(values), sum(values) - values[1])
            totals.update(dict(zip(FIELDS, values)))
            request_rows.append(detail(key if key.startswith("aux ") else f"Request {key[:16]}",
                                       f"{sum(values):,}", breakdown(values)))
        tools.update(calls)
        session_rows.append(detail(f"Session {path.stem[-12:]}",
                                   f"{sum(sum(r.tokens) for r in requests.values()):,}", "".join(request_rows)))
    return totals, session_rows, tools, latest


def openclaw(command):
    args = ("container", "exec", "--user", "1000:1000", "hiveyard-agent-openclaw",
            "sh", "-c", "cd /app && node openclaw.mjs " + command)
    return json.loads(run(*args))


def message_panel():
    raw = run("container", "exec", "--user", "postgres", "hiveyard-buzz-pg", "psql",
              "-Xq", "-U", "buzz", "-d", "buzz", "-At", "-v", "ON_ERROR_STOP=1",
              "-c", "BEGIN READ ONLY", "-c", ROOM_SQL, "-c", "ROLLBACK")
    events = [json.loads(line) for line in raw.splitlines()]
    rows = []
    bot_mentions = 0
    unknown = 0
    for room in ("project-smoke", "containment-lab"):
        messages = [e for e in events if e["room"] == room]
        roles = {e["author"]: e["role"] for e in messages}
        timeline, pairs = [], Counter()
        for e in messages:
            refs = []
            for tag, key, relation in e["refs"] or []:
                if tag == "p":
                    target = roles.get(key) or "unresolved"
                    if e["author"] != key:
                        if not e["role"] or target == "unresolved":
                            unknown += 1
                        elif e["role"] == target == "bot":
                            bot_mentions += 1
                    pairs[f"{e['role']} → {target}"] += 1
                    refs.append(f"Mention · {target} {key[:12]}")
                else:
                    refs.append(f"{relation or 'Event reference'} · {key[:12]}")
            body = note(f"Event {e['event'][:12]} · sender {e['author'][:12]}") + note(" / ".join(refs) or "No event or mention tags")
            timeline.append(detail(e["time"][5:19].replace("T", " ") + " UTC", e["role"] or "unknown", body))
        mentions = "".join(detail(k, v, note("Mention tags on stored posts. Roles resolved from current room membership for observed authors.")) for k, v in sorted(pairs.items()))
        rows.append(detail(room, f"{len(messages)} posts", mentions + "".join(timeline)))
    rows.insert(0, detail("Agent → agent mentions", str(bot_mentions),
                          note(f"Explicit mentions of another bot across both rooms. {unknown} unresolved mentions. "
                               "A verified handoff also requires the receiving session and a result.")))
    return rows


def generate(root, session_html=None, live_key=""):
    warnings, usage_rows, quota_rows, tool_rows, combined = [], [], [], [], Counter()
    history = UsageHistory()
    for name in ("Coordinator", "Builder"):
        totals, sessions, tools, latest = collect_native(root, name, warnings, history)
        if totals:
            combined.update(totals)
        usage_rows.append(detail(name, f"{sum(totals.values()):,}" if totals else "Unavailable",
                                 note(f"{len(sessions)} measured sessions in the Hiveyard handoff workspace.") +
                                 breakdown([totals[k] for k in FIELDS]) + "".join(sessions) if totals
                                 else note("No matching session with supported native usage.")))
        tool_rows.append(detail(name, f"{sum(tools.values())} calls" if sessions else "Unavailable",
                                "".join(detail(k, v, note("Distinct native tool call IDs.")) for k, v in tools.most_common())
                                or note("No tool call records in measured sessions.")))
        if name == "Builder":
            if latest:
                for key in ("primary", "secondary"):
                    w = latest[1].get(key)
                    if w and isinstance(w.get("used_percent"), (float, int)):
                        minutes = w.get("window_minutes")
                        period = {10080: "7 days", 300: "5 hours"}.get(minutes, f"{minutes} min" if minutes else key)
                        observed = datetime.fromisoformat(latest[0].replace("Z", "+00:00"))
                        quota_rows.append(quota(f"Builder · {period}", w["used_percent"],
                                                w.get("resets_at"), date_label(observed.timestamp())))
            else:
                quota_rows.append(detail("Builder", "Unavailable", note("No subscription window in a matching Codex rollout.")))
    quota_rows.append(detail("Coordinator · Claude", "Unknown", note("The saved transcript supplies token usage. For the account’s current plan windows, open /usage in Claude Code."), "gap"))
    try:
        claw = openclaw("gateway usage-cost --json --days 30")
        keys = ("input", "cacheRead", "cacheWrite", "output")
        values = counts(claw["totals"], keys)
        combined.update(dict(zip(FIELDS, values)))
        days = [detail(day["date"], f"{day['totalTokens']:,}", breakdown(counts(day, keys))
                       if any(k in day for k in keys) else note("Native daily token total."))
                for day in claw["daily"] if day.get("totalTokens")]
        usage_rows.append(detail("OpenClaw · last 30 days", f"{sum(values):,}", breakdown(values) + "".join(days)))
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError):
        usage_rows.append(detail("OpenClaw · last 30 days", "Unavailable", note("The gateway usage summary could not be read."), "gap"))
    history.warnings.extend(warnings)
    try:
        script = (HERE / "openclaw-usage.mjs").read_text()
        report = json.loads(run("container", "exec", "--user", "1000:1000", "hiveyard-agent-openclaw",
                                "node", "--input-type=module", "-e", script, "--", str(history.start * 1000)))
        for stamp, model, total, net in report["points"]:
            history.add(stamp, model, total, net)
        if report["skipped"]:
            history.warnings.append(f"OpenClaw · {report['skipped']} unreadable usage records")
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError):
        history.warnings.append("OpenClaw timed usage unavailable")
    try:
        live = openclaw("status --usage --json")["usage"]
        windows = [quota(f"OpenClaw · {p['provider']} · {w['label']}", w["usedPercent"],
                         w["resetAt"] / 1000 if w.get("resetAt") else None, date_label(live["updatedAt"] / 1000))
                   for p in live["providers"] for w in p["windows"]]
        if not windows:
            raise ValueError
        quota_rows.extend(windows)
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError):
        quota_rows.append(detail("OpenClaw", "Unavailable", note("The official provider usage lookup returned no usable window."), "gap"))
    try:
        relay = message_panel()
    except (OSError, subprocess.SubprocessError, ValueError, KeyError):
        relay = [detail("Relay history", "Unavailable", note("Read-only room query requires the running Hiveyard Postgres container."), "gap")]
    try:
        inventory = set(run("container", "ls", "--quiet").splitlines())
        services = [detail(label, "Running" if name in inventory else "Offline",
                           note(f"Apple Container running inventory · {name}. Process state only."))
                    for label, name in (("Buzz relay", "hiveyard-buzz-relay"), ("OpenClaw", "hiveyard-agent-openclaw"),
                                        ("Jaeger traces", "hiveyard-jaeger"), ("GBrain memory", "hiveyard-gbrain"))]
    except (OSError, subprocess.SubprocessError):
        services = [detail("Container inventory", "Unavailable", note("Apple Container could not be reached."))]
    scope = note("Retained native sessions in this checkout’s two handoff workspaces plus the contained gateway’s last 30 days. Ephemeral turns can be missing.")
    overall = [detail("Observed tokens", f"{sum(combined.values()):,}" if combined else "Unavailable", scope)]
    if combined:
        overall.extend([detail("Excluding cache reads", f"{sum(combined.values()) - combined['Cache read']:,}",
                               note("Fresh input + cache writes + generated output. This measures work volume. Subscription capacity comes from provider windows.")),
                        detail("Cache reads", f"{combined['Cache read']:,}", breakdown([combined[k] for k in FIELDS]))])
    gap_rows = [detail("Verified handoffs", "Unmeasured", note("Join assignment and reply event IDs to the receiving native turn, then confirm the artifact digest or verifier outcome.")),
                detail("Pickup and completion latency", "Proposed", note("Track time from the assignment event to the receiving turn, then to the verified result. Show unanswered assignments and their age.")),
                detail("Retries and failures", "Proposed", note("Group attempts by root and recipient. Track duplicate assignments, interruptions, tool errors and owner interventions.")),
                detail("Memory writes", "Proposed", note("Resolve GBrain write receipts to their revisions and flag uncertain outcomes before a retry."))]
    gap_rows.extend(detail("Source coverage", text, scope, "gap") for text in sorted(set(warnings)))
    panels = [panel("Token accounting", overall + usage_rows), panel("Subscription windows", quota_rows),
              panel("Room traffic · 30 days", relay), panel("Tool activity", tool_rows), panel("Runtime state", services),
              panel("Coverage & next signals", gap_rows)]
    if session_html is None:
        from activity import Activity, session_panels
        session_html = session_panels(*Activity(root).collect())
    template = (HERE / "dashboard.html").read_text().replace("/* usage chart */", (HERE / "usage-chart.js").read_text())
    return template.replace("<!-- collected -->", escape(date_label(datetime.now().timestamp()))).replace("<!-- panels -->", "".join(panels)).replace("<!-- sessions -->", session_html).replace("LIVE_KEY", live_key).replace("<!-- usage data -->", history.json())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--live", action="store_true", help="serve the auto-updating dashboard and session launchers on loopback")
    args = parser.parse_args()
    os.umask(0o077)
    if args.live:
        from dashboard_live import serve
        try:
            serve(ROOT)
        except OSError as err:
            parser.exit(1, f"Could not serve the local dashboard: {err}\n")
        return
    dest = ROOT / ".local/observability/dashboard.html"
    dest.parent.mkdir(parents=True, exist_ok=True)
    report = generate(ROOT)
    with tempfile.NamedTemporaryFile("w", dir=dest.parent, delete=False) as tmp:
        tmp.write(report)
    os.replace(tmp.name, dest)
    print(dest)


if __name__ == "__main__":
    main()
