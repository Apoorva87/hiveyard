#!/usr/bin/env python3
"""Index one operator-selected native JSONL record, without copying its contents."""
import argparse
import hashlib
import json
import re
from itertools import islice
from uuid import UUID


def native_uuid(value):
    return str(UUID(value))


def event_context(text):
    # Quoted Buzz user content is escaped by the harness. Reject ambiguous sections.
    blocks = re.findall(r"^<context>\n(.*?)\n</context>$", text, re.M | re.S)
    if len(blocks) != 1:
        return {}
    body = blocks[0]
    if body.startswith("{"):
        route = json.loads(body)
        if not isinstance(route, dict):
            return {}
        root = route.get("session_thread") if route.get("session_scope") == "thread" else None
        agent = route.get("agent")
    else:
        lines = dict(row.split(": ", 1) for row in body.splitlines() if ": " in row)
        root, agent = lines.get("Thread root"), lines.get("Agent")
    if not re.fullmatch(r"[0-9a-f]{64}", root or ""):
        return {}
    if not re.fullmatch(r"[0-9a-f]{64}(?:@[A-Za-z0-9._~%\-]{1,512})?", agent or ""):
        return {}
    return {"buzz_root": root, "buzz_agent": agent}


def reference(file, line):
    with open(file, "rb") as stream:
        first = json.loads(stream.readline())
        stream.seek(0)
        raw = next(islice(stream, line - 1, line), b"")
    if not raw.endswith(b"\n"):
        raise ValueError("absent or incomplete line")
    row = json.loads(raw)
    if first.get("type") == "session_meta":
        runtime, session = "codex", native_uuid(first["payload"]["id"])
        item = row.get("payload", {})
        message = item if row.get("type") == "response_item" else {}
        ids = [item.get("call_id")] if item.get("type") in (
            "function_call", "function_call_output", "custom_tool_call", "custom_tool_call_output"
        ) else []
    else:
        runtime, session = "claude", native_uuid(row["sessionId"])
        message = row.get("message", {})
        ids = []
        if isinstance(message.get("content"), list):
            for block in message["content"]:
                if block.get("type") == "tool_use":
                    ids.append(block.get("id"))
                if block.get("type") == "tool_result":
                    ids.append(block.get("tool_use_id"))
    ref = {"runtime": runtime, "session": session, "line": line,
           "record_sha256": hashlib.sha256(raw).hexdigest()}
    # Only emit native IDs. Tool names, arguments, paths and results stay in the file.
    known = [v for v in ids if isinstance(v, str) and re.fullmatch(r"[A-Za-z0-9_-]{1,128}", v)]
    if known:
        ref["tool_ids"] = known
    if message.get("role") == "user":
        content = message.get("content", [])
        text = content if isinstance(content, str) else "\n".join(
            part["text"] for part in content if part.get("type") in ("text", "input_text")
        )
        ref.update(event_context(text))
    return ref


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("transcript")
    parser.add_argument("line", type=int, help="1-based line number from a private native transcript")
    args = parser.parse_args()
    if args.line < 1:
        parser.error("line must be positive")
    try:
        print(json.dumps(reference(args.transcript, args.line)))
    except (ValueError, KeyError, TypeError, AttributeError, OSError):
        raise SystemExit("Unable to identify a complete native record at that location.")
