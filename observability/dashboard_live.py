"""Local, on-demand refresh and explicit macOS dashboard actions."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory
import hmac
import json
import signal
from threading import Lock
import secrets
import shlex
import socket
import subprocess
import time

from activity import Activity, session_panels
from dashboard import generate

PORT = 18790


def terminal_script(root, session, mode):
    runtime = {"Claude": "claude", "Codex": "codex"}[session.runtime]
    if mode not in ("fork", "resume"):
        raise ValueError("Unknown launch mode")
    lines = ["#!/bin/bash", "set -eu", 'export PATH="/opt/homebrew/bin:$PATH"',
             ". " + shlex.quote(str(root / "config/buzz/runtime.sh")),
             f'binary=$(managed_binary {runtime}) || {{ echo "Install the managed {runtime} runtime in Buzz."; exit 1; }}',
             "cd -- " + shlex.quote(str(session.workspace))]
    sid = shlex.quote(session.sid)
    if runtime == "claude":
        lines.append('exec "$binary" --resume ' + sid + (' --fork-session' if mode == "fork" else ''))
    else:
        lines.extend(['export CODEX_HOME="$buzz_data/codex-home"',
                      'exec "$binary" -c "sqlite_home=\\"$CODEX_HOME\\"" ' + mode + ' ' + sid])
    return "\n".join(lines) + "\n"


class Live:
    def __init__(self, root, scratch):
        self.root = root
        self.scratch = Path(scratch)
        self.activity = Activity(root)
        self.key = secrets.token_urlsafe(32)
        self.activity_lock = Lock()
        self.report_lock = Lock()
        self.viewer_lock = Lock()
        self.frame_lock = Lock()
        self.frame_time = self.start_attempt = float("-inf")
        self.frame_bytes = b""
        self.viewer = None
        self.viewer_port = None
        self.sessions_html = self.page_template = ""
        self.last_activity = self.last_report = 0

    def sessions(self):
        with self.activity_lock:
            if not self.sessions_html or time.monotonic() - self.last_activity >= 10:
                sessions, gaps = self.activity.collect()
                self.sessions_html = session_panels(sessions, gaps, live=True)
                self.last_activity = time.monotonic()
            return self.sessions_html

    def page(self):
        with self.report_lock:
            if not self.page_template or time.monotonic() - self.last_report >= 300:
                self.page_template = generate(self.root, session_html="<!-- live sessions -->", live_key=self.key)
                self.last_report = time.monotonic()
        return self.page_template.replace("<!-- live sessions -->", self.sessions())

    def frame(self):
        """Take a view-only frame on demand, reusing one sample across tabs."""
        with self.frame_lock:
            now = time.monotonic()
            if now - self.frame_time < 1:
                return self.frame_bytes
            command = ["container", "exec", "--user", "1000:1000", "hiveyard-agent-openclaw"]
            source = (self.root / "agents/openclaw/desktop/frame.py").read_bytes()
            result = subprocess.run([*command[:2], "--interactive", *command[2:], "python3", "-I", "-"],
                                    input=source, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=8)
            if result.returncode == 3 and now - self.start_attempt > 30:
                self.start_attempt = now
                # Ask the gateway to start its configured desktop. Its ticket stays in the guest.
                subprocess.run([*command, "node", "/app/openclaw.mjs", "gateway", "call", "desktop.observe",
                                "--params", '{"source":{"kind":"host"},"control":false}', "--json"],
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=15)
            if result.returncode or not result.stdout.startswith(b"\xff\xd8"):
                raise ValueError("Screen unavailable. Check that the container is running and its Xfce desktop layer is enabled.")
            self.frame_time = time.monotonic()
            self.frame_bytes = result.stdout
            return self.frame_bytes

    def open_viewer(self):
        if self.viewer is None or self.viewer.poll() is not None:
            with socket.socket() as sock:
                try:
                    sock.bind(("127.0.0.1", 18789))
                except OSError:
                    sock.bind(("127.0.0.1", 0))
                self.viewer_port = sock.getsockname()[1]
            log = self.scratch / "viewer.log"
            with log.open("wb") as output:
                self.viewer = subprocess.Popen([str(self.root / "hiveyard"), "agent", "view", "openclaw",
                                                "--port", str(self.viewer_port)], stdout=output,
                                               stderr=subprocess.STDOUT)
        # Confirm our own child bound the socket before offering the authenticated UI.
        expected = f"viewer: listening on 127.0.0.1:{self.viewer_port}".encode()
        with (self.scratch / "viewer.log").open("rb") as log:
            for _ in range(80):
                if self.viewer.poll() is not None:
                    raise ValueError("Viewer failed to start. Check that the OpenClaw container is running.")
                if expected in log.read():
                    return f"http://127.0.0.1:{self.viewer_port}/"
                time.sleep(.1)
        raise ValueError("Viewer is still starting. Try again in a moment.")

    def launch(self, action):
        mode = action.get("action")
        if mode in ("viewer", "interactive-desktop"):
            with self.viewer_lock:
                base = self.open_viewer()
            # The pinned Control UI identifies its own machine as the gateway source.
            return {"url": base + "focus/desktop/source/gateway" if mode == "interactive-desktop" else base}
        session = self.activity.targets.get((action.get("runtime"), action.get("sid")))
        if not session or not session.workspace.is_dir():
            raise ValueError("Session or workspace unavailable. Refresh the session list.")
        script = terminal_script(self.root, session, mode)
        # Unique private launch files let Terminal read each request independently.
        path = self.scratch / f"{session.runtime}-{secrets.token_hex(6)}.command"
        path.write_text(script)
        path.chmod(0o700)
        subprocess.run(["/usr/bin/open", "-a", "Terminal", str(path)], check=True, timeout=10)
        return {"message": f"Sent {session.runtime} {mode} to Terminal."}

    def close(self):
        if self.viewer is not None and self.viewer.poll() is None:
            self.viewer.terminate()
            self.viewer.wait(timeout=10)


def serve(root, port=PORT):
    with TemporaryDirectory(prefix="hiveyard-dashboard-") as scratch:
        live = Live(root, scratch)

        class Handler(BaseHTTPRequestHandler):
            def reply(self, status, content, mime):
                data = content if isinstance(content, bytes) else content.encode()
                self.send_response(status)
                self.send_header("Content-Type", mime if isinstance(content, bytes) else mime + "; charset=utf-8")
                self.send_header("Content-Length", str(len(data)))
                self.send_header("Cache-Control", "no-store")
                self.send_header("X-Frame-Options", "DENY")
                self.send_header("Referrer-Policy", "no-referrer")
                self.end_headers()
                try:
                    self.wfile.write(data)
                except (BrokenPipeError, ConnectionResetError):
                    pass

            def log_message(self, *_):
                pass

            def local(self):
                return self.headers.get("Host") == f"127.0.0.1:{self.server.server_port}"

            def do_GET(self):
                if not self.local():
                    return self.reply(403, "Loopback access required", "text/plain")
                if self.path == "/":
                    return self.reply(200, live.page(), "text/html")
                if self.path == "/desktop":
                    page = (root / "observability/desktop.html").read_text().replace("LIVE_KEY", live.key)
                    return self.reply(200, page, "text/html")
                if self.path == "/sessions":
                    return self.reply(200, live.sessions(), "text/html")
                self.reply(404, "Unknown page", "text/plain")

            def do_POST(self):
                if (not self.local() or self.headers.get("Origin") != f"http://127.0.0.1:{self.server.server_port}"
                        or not hmac.compare_digest(self.headers.get("X-Hiveyard-Key", ""), live.key)):
                    return self.reply(403, "Open the local dashboard to launch a session.", "text/plain")
                if self.path == "/desktop/frame":
                    try:
                        return self.reply(200, live.frame(), "image/jpeg")
                    except (OSError, ValueError, subprocess.SubprocessError):
                        return self.reply(503, "Screen unavailable. Check the OpenClaw container and its desktop layer.", "text/plain")
                if self.path != "/launch":
                    return self.reply(404, "Unknown action", "text/plain")
                try:
                    length = int(self.headers.get("Content-Length", "0"))
                    if not 0 < length <= 512:
                        raise ValueError("Invalid action")
                    action = json.loads(self.rfile.read(length))
                    if not isinstance(action, dict):
                        raise ValueError("Invalid action")
                    result = live.launch(action)
                except (ValueError, TypeError, KeyError, OSError, subprocess.SubprocessError) as err:
                    message = str(err) if type(err) is ValueError else "Unable to launch this session."
                    return self.reply(400, json.dumps({"message":message}), "application/json")
                self.reply(200, json.dumps(result), "application/json")

        with ThreadingHTTPServer(("127.0.0.1", port), Handler) as server:
            def stop(_signum, _frame):
                raise KeyboardInterrupt
            previous = signal.signal(signal.SIGTERM, stop)
            print(f"http://127.0.0.1:{server.server_port}/", flush=True)
            try:
                server.serve_forever()
            except KeyboardInterrupt:
                pass
            finally:
                signal.signal(signal.SIGTERM, previous)
                live.close()
