"""Join room-scoped Buzz bindings to metadata from the native runtimes."""
from collections import defaultdict
from dataclasses import dataclass
from datetime import datetime
from functools import lru_cache
from pathlib import Path
from urllib.parse import unquote
from uuid import UUID
import json
import re
import subprocess
import time

from dashboard import BUZZ, date_label, detail, note, openclaw, panel, run

STATE = Path.home() / "Library/Application Support/xyz.block.buzz.desktop/agents/state"
READ_ERRORS = (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError)
ROOMS = "SELECT json_build_array(id,name) FROM channels WHERE name IS NOT NULL"


@dataclass
class Session:
    room: str
    agent: str
    runtime: str
    sid: str
    thread: str
    seen: float
    status: str
    info: str = ""
    workspace: Path = None


@lru_cache(maxsize=256)
def native_activity(path, mtime, size, runtime):
    """Only derived metadata survives a refresh. Size and nanosecond mtime key the cache."""
    last, state, model = 0, "Outcome unknown", ""
    calls, results = set(), set()
    with path.open() as stream:
        for line in stream:
            if not line.endswith("\n"):
                break
            row = json.loads(line)
            ts = row.get("timestamp")
            if isinstance(ts, str):
                last = max(last, datetime.fromisoformat(ts.replace("Z", "+00:00")).timestamp())
            p = row.get("payload") or {}
            if runtime == "Codex":
                if row.get("type") == "turn_context":
                    model = p.get("model") or model
                if row.get("type") == "event_msg":
                    state = {"task_started": "Turn started", "task_complete": "Turn completed",
                             "turn_aborted": "Turn interrupted"}.get(p.get("type"), state)
                if row.get("type") == "response_item":
                    if p.get("type") in ("function_call", "custom_tool_call"):
                        calls.add(p.get("call_id"))
                    elif p.get("type") in ("function_call_output", "custom_tool_call_output"):
                        results.add(p.get("call_id"))
            else:
                msg = row.get("message") or {}
                if row.get("type") == "assistant":
                    model = msg.get("model") or model
                    reason = msg.get("stop_reason")
                    state = {"end_turn": "Turn completed", "tool_use": "Tool requested",
                             "max_tokens": "Output limit reached"}.get(reason, "Assistant update")
                for block in msg.get("content", []) if isinstance(msg.get("content"), list) else []:
                    if not isinstance(block, dict):
                        continue
                    if block.get("type") == "tool_use":
                        calls.add(block.get("id"))
                    if block.get("type") == "tool_result":
                        results.add(block.get("tool_use_id"))
                        state = "Tool error recorded" if block.get("is_error") else "Tool returned"
    missing = len((calls - results) - {None})
    count = len(calls - {None})
    return last, state, f"{model or 'Model unknown'} · tool calls {count} · {missing} without a recorded result."


def native_sessions(rooms, root, gaps):
    sessions = []
    rollout_index = {p.stem[-36:]: p for p in (BUZZ / "codex-home/sessions").glob("*/*/*/rollout-*.jsonl")}
    for runtime, prefix in (("Claude", "buzz.claude-code.sessions.v1"), ("Codex", "buzz.codex.sessions.v18")):
        for binding in STATE.glob(prefix + "%3A*"):
            agent = unquote(binding.name).rsplit(":", 1)[-1]
            if not re.fullmatch("[a-f0-9]{64}", agent):
                continue
            try:
                bindings = json.loads(binding.read_text())
                if not isinstance(bindings, dict):
                    raise ValueError
            except READ_ERRORS:
                gaps.add(f"{runtime} binding unavailable")
                continue
            for route, data in bindings.items():
                try:
                    parts = json.loads(route) if runtime == "Codex" else route.split("/")
                    if not isinstance(parts, list) or not parts or parts[0] not in rooms:
                        continue
                    sid = str(UUID(data["threadId" if runtime == "Codex" else "id"]))
                    thread = next((p for p in parts[1:] if isinstance(p,str) and re.fullmatch(r"[a-f0-9]{64}", p)), "")
                    seen = float(data.get("at") or 0) / 1000
                    workspace = data.get("workspace")
                    if runtime == "Claude":
                        cfg = STATE / ("buzz.agent.v1%3A" + agent)
                        workspace = json.loads(cfg.read_text())["config"].get("workspace") if cfg.is_file() else None
                    cwd = Path(workspace) if workspace and Path(workspace).is_absolute() else None
                    label = runtime + " " + agent[:8]
                    if cwd == root / ".local/handoff/planning" and runtime == "Claude":
                        label = "Coordinator · " + label
                    if cwd == root / ".local/handoff/builder" and runtime == "Codex":
                        label = "Builder · " + label
                    session = Session(rooms[parts[0]], label, runtime, sid, thread, seen,
                                      "Binding only", "Native transcript unavailable.")
                    if runtime == "Claude" and cwd:
                        directory = Path.home() / ".claude/projects" / re.sub(r"[^A-Za-z0-9-]", "-", str(cwd))
                        path = directory / (sid + ".jsonl")
                    elif runtime == "Codex":
                        path = rollout_index.get(sid)
                    else:
                        path = None
                    if path and path.is_file():
                        stat = path.stat()
                        when, session.status, session.info = native_activity(path, stat.st_mtime_ns, stat.st_size, runtime)
                        session.seen = max(seen, when)
                        session.workspace = cwd if cwd and cwd.is_dir() else None
                    sessions.append(session)
                except (AttributeError, IndexError) + READ_ERRORS:
                    gaps.add(f"{runtime} session metadata incomplete")
    return sessions


class Activity:
    def __init__(self, root):
        self.root = root
        self.rooms = {}
        self.room_sample = 0
        self.openclaw_rows = []
        self.claw_sample = 0
        self.claw_gap = ""
        self.targets = {}

    def collect(self):
        now = time.time()
        gaps = set()
        if not self.room_sample or now - self.room_sample >= 60:
            try:
                raw = run("container", "exec", "--user", "postgres", "hiveyard-buzz-pg", "psql",
                          "-XqAt", "-U", "buzz", "-d", "buzz", "-v", "ON_ERROR_STOP=1",
                          "-c", "BEGIN READ ONLY", "-c", ROOMS, "-c", "ROLLBACK")
                self.rooms = dict(json.loads(line) for line in raw.splitlines())
                self.room_sample = now
            except READ_ERRORS:
                gaps.add("Relay room directory unavailable" + (" · using last known names" if self.rooms else ""))
        sessions = native_sessions(self.rooms, self.root, gaps)
        if not self.claw_sample or now - self.claw_sample >= 30:
            self.claw_gap = ""
            try:
                report = openclaw("sessions --json")
                self.openclaw_rows = []
                for row in report["sessions"]:
                    match = re.fullmatch(r"agent:([^:]+):buzz:group:buzz:([0-9a-f-]{36})(?::(.+))?", row.get("key",""))
                    if not match:
                        continue
                    agent, room, suffix = match.groups()
                    root = re.search(r"(?:^|:)([a-f0-9]{64})$", suffix or "")
                    info = row.get("model") or "Model unknown"
                    if row.get("totalTokensFresh") and row.get("contextTokens") and row.get("totalTokens") is not None:
                        info += f" · context {row['totalTokens']:,} / {row['contextTokens']:,} tokens ({row['totalTokens']/row['contextTokens']:.0%})"
                    if row.get("abortedLastRun"):
                        info += " · last run aborted"
                    self.openclaw_rows.append((room, agent, str(UUID(row["sessionId"])), root[1] if root else "",
                                               float(row.get("updatedAt") or 0)/1000, row.get("status") or "Unknown", info))
                if report.get("hasMore"):
                    self.claw_gap = "OpenClaw returned a partial session list"
            except READ_ERRORS:
                self.openclaw_rows = []
                self.claw_gap = "OpenClaw session inventory unavailable"
            self.claw_sample = now
        if self.claw_gap:
            gaps.add(self.claw_gap)
        for room, agent, sid, thread, seen, status, info in self.openclaw_rows:
            if room in self.rooms:
                sessions.append(Session(self.rooms[room], "OpenClaw · " + agent, "OpenClaw", sid, thread, seen, status, info))
        self.targets = {(s.runtime, s.sid): s for s in sessions if s.workspace}
        return sessions, gaps


def session_panels(sessions, gaps, live=False):
    now = time.time()
    def recent(s):
        return 0 <= now - s.seen <= 300

    projects = defaultdict(lambda: defaultdict(dict))
    for s in sessions:
        projects[s.room][s.agent][s.sid] = s
    rows, launchers = [], []
    for project, agents in sorted(projects.items()):
        agent_rows = []
        shared = defaultdict(set)
        all_sessions = [s for group in agents.values() for s in group.values()]
        for agent, group in sorted(agents.items()):
            items = []
            for s in sorted(group.values(), key=lambda x: x.seen, reverse=True):
                if s.thread:
                    shared[s.thread].add(agent)
                body = note(f"{s.runtime} session {s.sid} · " + (f"thread {s.thread[:12]}" if s.thread else "room scope or thread unavailable"))
                body += note(f"Last update {date_label(s.seen) if s.seen else 'unknown'}. {s.info}")
                items.append(detail(s.sid[:12], s.status, body))
                if s.workspace and live:
                    form = ''.join(f'<button type="button" data-action="{mode}" data-runtime="{s.runtime}" data-sid="{s.sid}">{label}</button>'
                                   for mode, label in (("fork","Open fork"), ("resume","Resume original")))
                    launchers.append(detail(f"{project} / {agent}", s.sid[:12], body + form))
            agent_rows.append(detail(agent, f"{len(items)} saved · {sum(map(recent,group.values()))} recent", "".join(items)))
        shared_count = sum(len(a)>1 for a in shared.values())
        most_recent = max(s.seen for s in all_sessions)
        agent_rows.append(detail("Shared threads", shared_count,
                                 note("Thread roots with native sessions from two or more agents.") +
                                 "".join(note(f"{k[:12]} · {', '.join(sorted(v))}") for k,v in shared.items() if len(v)>1)))
        rows.append(detail(project, f"{len(all_sessions)} sessions · {sum(map(recent,all_sessions))} recent",
                           note("Latest update " + (date_label(most_recent) if most_recent else "unknown")) + "".join(agent_rows), opened=True))
    rows.extend(note(g) for g in sorted(gaps))
    if not projects and not gaps:
        rows.append(note("No room-linked sessions found."))
    rows.append(note("Recent = a recorded update within 5 minutes. Native outcomes describe the last recorded step."))
    if live:
        launchers.insert(0, '<button id="screen-sharing" type="button" data-action="screen-sharing">Open in Screen Sharing ↗</button> '
                         '<button type="button" data-action="interactive-desktop">Browser desktop ↗</button> '
                         '<button type="button" data-action="viewer">OpenClaw Control UI ↗</button>' +
                         note("Screen Sharing opens the full Xfce desktop on this Mac and copies its VNC password. The browser desktop shows the same session."))
        launchers.append(note("Fork opens a new Terminal conversation from that point. Resume continues the saved original. Use an idle session for direct resume. Buzz-only tools are available inside Buzz."))
    else:
        launchers.append(note("Start ./hiveyard dashboard --live to open the screen viewer or a native session in Terminal.") +
                         '<a href="http://127.0.0.1:18790/">Open live dashboard ↗</a> · '
                         '<a href="http://127.0.0.1:18790/desktop">Full OS screen ↗</a>')
    return panel("Sessions by project & agent", rows) + panel("Session launchers", launchers)
