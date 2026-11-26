#!/usr/bin/env python3
"""Exercise the two agent grants and a curator promotion over the native MCP endpoint."""
import argparse
import json
import os
from pathlib import Path
import re
import socket
import sys
import time
from urllib.error import HTTPError, URLError
from urllib.request import HTTPRedirectHandler, ProxyHandler, Request, build_opener
import uuid
from output import report

URL = "http://127.0.0.1:3131/mcp"
class LocalEndpoint(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


http = build_opener(ProxyHandler({}), LocalEndpoint())


class ToolError(RuntimeError):
    def __init__(self, payload):
        self.code = payload.get("error") or payload.get("code")
        if isinstance(self.code, dict):
            self.code = self.code.get("code")
        super().__init__(f"GBrain returned {self.code}")


def call(tokens, role, tool, **arguments):
    rpc_id = str(uuid.uuid4())
    rpc = {"jsonrpc": "2.0", "id": rpc_id, "method": "tools/call",
           "params": {"name": tool, "arguments": arguments}}
    request = Request(URL, data=json.dumps(rpc).encode(), headers={
        "Authorization": "Bearer " + tokens[role],
        "Accept": "application/json, text/event-stream", "Content-Type": "application/json",
    })
    with http.open(request, timeout=35) as response:
        if response.headers.get_content_type() == "text/event-stream":
            messages = [json.loads(line[5:]) for line in response if line.startswith(b"data:")]
            envelope = next(m for m in messages if m.get("id") == rpc_id)
        else:
            envelope = json.load(response)
    if envelope.get("id") != rpc_id or "error" in envelope:
        raise RuntimeError(f"{role} {tool} failed at JSON-RPC level")
    result = envelope["result"]
    payload = json.loads(result["content"][0]["text"])
    if result.get("isError"):
        raise ToolError(payload)
    return payload


def expect_denial(tokens, role, tool, **arguments):
    try:
        call(tokens, role, tool, **arguments)
    except ToolError as error:
        if error.code == "permission_denied":
            return
        raise
    raise RuntimeError(f"{role} unexpectedly succeeded at the restricted {tool} call")


def read(tokens, role, source, slug, marker):
    page = call(tokens, role, "get_page", source_id=source, slug=slug, include_content=True)
    if page.get("source_id") != source or marker not in page["content"] or not page.get("revision"):
        raise RuntimeError(f"{role} did not read the expected {source} fixture and revision")
    return page


def write(tokens, role, source, slug, content, revision=None):
    request_id = str(uuid.uuid4())
    args = {"source_id": source, "slug": slug, "content": content, "content_origin": "tool_output",
            "request_id": request_id, "wait_ms": 25000}
    if revision is not None:
        args["expected_revision"] = revision
    print(f"{role} {source}/{slug} request_id={request_id}", flush=True)
    try:
        call(tokens, role, "put_page", **args)
    except ToolError as error:
        if error.code != "write_pending":
            raise
    except (socket.timeout, TimeoutError):
        pass  # Only the same principal's receipt can resolve an ambiguous write.
    deadline = time.monotonic() + 45
    while True:
        receipt = call(tokens, role, "get_write_request", request_id=request_id)
        if receipt.get("request_id") != request_id:
            raise RuntimeError("GBrain returned a different receipt")
        state = receipt.get("state")
        if state == "committed" and receipt.get("revision"):
            print(f"committed revision={receipt['revision']}", flush=True)
            return receipt["revision"]
        if state not in ("queued", "running", "recovering") or time.monotonic() >= deadline:
            raise RuntimeError(f"{role} request {request_id} ended or timed out at {state}")
        time.sleep(min(3, max(0.2, (receipt.get("retry_after_ms") or 1000) / 1000)))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verify", metavar="RUN_ID", help="read existing fixtures after restart")
    options = parser.parse_args()
    run_id = options.verify if options.verify is not None else uuid.uuid4().hex
    if not re.fullmatch("[0-9a-f]{32}", run_id):
        parser.error("RUN_ID must be the 32-character smoke run ID")
    private = Path(os.environ.get("HIVEYARD_PRIVATE_DIR", Path.home() / ".hiveyard")) / "gbrain"
    roles = ["builder", "coordinator"] if options.verify else ["builder", "coordinator", "shared-curator"]
    tokens = {role: (private / f"{role}.token").read_text().strip() for role in roles}
    if len(set(tokens.values())) != len(roles) or not all(tokens.values()):
        raise ValueError("Expected distinct nonempty role credentials")
    print(f"run_id={run_id}", flush=True)
    slug = f"notes/hiveyard-smoke-{run_id}"
    for role, peer in (("builder", "coordinator"), ("coordinator", "builder")):
        source = f"agent-{role}"
        marker = f"Hiveyard {role} smoke {run_id}"
        if not options.verify:
            write(tokens, role, source, slug, marker)
        read(tokens, role, source, slug, marker)
        expect_denial(tokens, peer, "get_page", source_id=source, slug=slug, include_content=True)
        report("pass", "memory", f"{peer} denied access to {source}")
    # This synthetic public fact carries no private evidence or link to a private page.
    shared = f"Hiveyard shared smoke {run_id}"
    evidence = f"Evidence: accepted synthetic team fixture {run_id}."
    if not options.verify:
        expect_denial(tokens, "builder", "put_page", source_id="shared-core",
                      slug=slug + "-denied", content="Synthetic write-boundary test.",
                      request_id=str(uuid.uuid4()), content_origin="tool_output")
        write(tokens, "shared-curator", "shared-core", slug, shared)
        page = read(tokens, "shared-curator", "shared-core", slug, shared)
        updated = write(tokens, "shared-curator", "shared-core", slug,
                        page["content"].replace(shared, shared + "\n\n" + evidence, 1), page["revision"])
        if updated == page["revision"]:
            raise RuntimeError("Shared revision did not advance")
    for role in ("builder", "coordinator"):
        read(tokens, role, "shared-core", slug, evidence)
    results = call(tokens, "builder", "search", query=run_id, match="keyword",
                   source_ids=["shared-core"], fields="full")
    if not any(row.get("source_id") == "shared-core" and row.get("slug") == slug for row in results):
        raise RuntimeError("Keyword search did not return the shared fixture")
    expect_denial(tokens, "builder", "search", query=run_id, source_ids=["agent-coordinator"])
    report("pass", "memory", "Verified agent grants and shared promotion")
    print(f"Keep this memory run ID for the restart check: {run_id}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, HTTPError, URLError, ValueError, KeyError, IndexError, StopIteration, RuntimeError) as exc:
        report("fail", "memory", str(exc))
        sys.exit(1)
