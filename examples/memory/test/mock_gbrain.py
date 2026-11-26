#!/usr/bin/env python3
"""A stand-in for GBrain's MCP endpoint, only for testing the example scripts.

It models just enough of the contract the scripts rely on: bearer tokens map to
roles, only the shared-curator may write shared-core, writes carry a request ID
and an optional expected revision, the first write is slow (write_pending), and
responses alternate between plain JSON and an SSE stream. It proves the scripts'
plumbing. It says nothing about the real GBrain, which checks/memory.py covers.
"""
import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

tokens_dir, port_file = Path(sys.argv[1]), Path(sys.argv[2])
roles = {(tokens_dir / f"{r}.token").read_text().strip(): r for r in ("coordinator", "builder", "shared-curator")}
pages, writes, state = {}, {}, {"calls": 0, "slow_used": False}


def result(payload, error=False):
    return {"content": [{"type": "text", "text": json.dumps(payload)}], "isError": error}


def handle(role, tool, args):
    if tool == "whoami":
        return result({"role": role})
    if tool == "put_page":
        if not (args["source_id"] == "shared-core" and role == "shared-curator"):
            return result({"error": "permission_denied"}, True)
        key = (args["source_id"], args["slug"])
        current = pages.get(key)
        if current and args.get("expected_revision") != current["revision"]:
            return result({"error": "revision_conflict"}, True)
        if not current and args.get("expected_revision"):
            return result({"error": "revision_conflict"}, True)
        revision = f"rev-{len(writes) + 1}"
        slow = not state["slow_used"]
        state["slow_used"] = True
        writes[args["request_id"]] = {"role": role, "key": key, "content": args["content"],
                                     "revision": revision, "polls": 0 if slow else 99}
        if slow:
            return result({"error": "write_pending"}, True)
        commit(args["request_id"])
        return result({"state": "committed", "revision": revision})
    if tool == "get_write_request":
        write = writes.get(args["request_id"])
        if not write or write["role"] != role:
            return result({"error": "not_found"}, True)
        write["polls"] += 1
        if write["polls"] > 2:
            commit(args["request_id"])
            return result({"request_id": args["request_id"], "state": "committed", "revision": write["revision"]})
        return result({"request_id": args["request_id"], "state": "queued" if write["polls"] == 1 else "running"})
    if tool == "get_page":
        page = pages.get((args["source_id"], args["slug"]))
        if args["source_id"] != "shared-core" or not page:
            return result({"error": "permission_denied"}, True)
        return result({"source_id": args["source_id"], "slug": args["slug"], **page})
    return result({"error": "unknown_tool"}, True)


def commit(request_id):
    write = writes[request_id]
    pages[write["key"]] = {"content": write["content"], "revision": write["revision"]}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def reply(self, code, body, content_type="application/json"):
        data = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        self.reply(200, '{"status":"ok"}') if self.path.startswith("/health") else self.reply(404, "{}")

    def do_POST(self):
        role = roles.get(self.headers.get("Authorization", "").removeprefix("Bearer "))
        if self.path != "/mcp" or role is None:
            return self.reply(401, '{"error":"unauthorized"}')
        rpc = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        params = rpc["params"]
        envelope = {"jsonrpc": "2.0", "id": rpc["id"], "result": handle(role, params["name"], params["arguments"])}
        state["calls"] += 1
        if state["calls"] % 2:
            self.reply(200, json.dumps(envelope))
        else:
            self.reply(200, f"event: message\ndata: {json.dumps(envelope)}\n\n", "text/event-stream")


server = HTTPServer(("127.0.0.1", 0), Handler)
port_file.write_text(str(server.server_port))
server.serve_forever()
