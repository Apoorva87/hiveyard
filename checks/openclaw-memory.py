#!/usr/bin/env python3
"""Check OpenClaw's GBrain grant from its VM and optionally recall a marker in a fresh agent turn."""
import argparse
import json
import secrets
import subprocess
import time
from uuid import UUID, uuid4

guest = ["container", "exec", "--interactive", "--user", "1000:1000", "hiveyard-agent-openclaw"]


def call(tool, args, denied=False):
    result = subprocess.run(guest + ["node", "/config/gbrain-call.mjs", tool],
                            input=json.dumps(args), capture_output=True, text=True, timeout=45)
    if denied:
        if result.returncode == 0 or "GBrain returned permission_denied" not in result.stderr:
            raise RuntimeError(f"{tool} did not return the expected permission denial")
        return
    if result.returncode:
        raise RuntimeError(f"OpenClaw's GBrain {tool} failed: {result.stderr.strip()}")
    return json.loads(result.stdout)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--agent", action="store_true", help="use one local gateway model turn, with chat delivery disabled")
    parser.add_argument("--shared-run", type=UUID, help="also read the shared fixture from checks/memory.py")
    options = parser.parse_args()
    source = "agent-openclaw"
    grant = call("whoami", {})
    if (grant["access"]["member"] != "openclaw" or grant["write_source"] != source or
            set(grant["read_sources"]) != {source, "shared-core"}):
        raise RuntimeError("Unexpected OpenClaw grant")
    run = uuid4().hex
    slug = "notes/hiveyard-smoke-" + run
    marker = secrets.token_hex(12)
    args = dict(source_id=source, slug=slug, content="Synthetic GBrain recall marker " + marker,
                content_origin="tool_output", request_id=str(uuid4()), wait_ms=25000)
    try:
        call("put_page", args)
    except RuntimeError as exc:
        if "write_pending" not in str(exc):
            raise
    read = dict(slug=slug, include_content=True)
    deadline = time.monotonic() + 45
    while True:
        receipt = call("get_write_request", {"request_id": args["request_id"]})
        if receipt["state"] not in ("queued", "running", "recovering") or time.monotonic() >= deadline:
            break
        time.sleep(1)
    if receipt.get("request_id") != args["request_id"] or receipt["state"] != "committed":
        raise RuntimeError("OpenClaw's write did not produce a committed receipt")
    page = call("get_page", dict(read, source_id=source))
    if (not receipt["revision"] or receipt["revision"] != page["revision"]
            or marker not in page["content"]):
        raise RuntimeError("OpenClaw private write or readback failed")
    call("get_page", dict(read, source_id="agent-builder"), denied=True)
    call("put_page", dict(args, source_id="shared-core", request_id=str(uuid4())), denied=True)
    print("PASS OpenClaw private write, matching committed receipt, recall and cross-grant denials.", flush=True)
    if options.shared_run:
        shared = call("get_page", dict(read, source_id="shared-core", slug="notes/hiveyard-smoke-" + options.shared_run.hex))
        if "accepted synthetic team fixture " + options.shared_run.hex not in shared["content"]:
            raise RuntimeError("Shared memory readback failed")
        print("PASS OpenClaw read the curator's revised shared note.", flush=True)
    if options.agent:
        prompt = (f"Use your hiveyard-gbrain skill to get the existing page {slug} from {source}. "
                  "Return only the stored recall marker, with no other text. Do not send any chat messages.")
        turn = subprocess.run(guest + ["node", "/app/openclaw.mjs", "agent", "--session-key",
                               "agent:main:hiveyard-gbrain-smoke-" + run, "--message", prompt,
                               "--thinking", "low", "--timeout", "150", "--json"],
                              capture_output=True, text=True, timeout=180, check=True)
        reply = json.loads(turn.stdout)
        payloads = reply.get("result", reply).get("payloads", [])
        if not any(p.get("text", "").strip() == marker for p in payloads):
            raise RuntimeError("The fresh agent turn did not return the stored marker")
        print("PASS A fresh OpenClaw agent turn retrieved the stored marker from GBrain.", flush=True)


if __name__ == "__main__":
    main()
