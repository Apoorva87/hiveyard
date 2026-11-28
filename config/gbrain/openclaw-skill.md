---
name: hiveyard-gbrain
description: Store or recall durable Hiveyard notes, look up curated shared memory, and verify write receipts using GBrain.
---

Use the shell tool to call the team GBrain service. Pipe one JSON object to `node /config/gbrain-call.mjs TOOL`. The helper uses this agent's own grant.

- Verify identity with `printf '{}' | node /config/gbrain-call.mjs whoami`. Read sources are `agent-openclaw` and `shared-core`. The write source is `agent-openclaw`.
- Search with `search` and arguments such as `{"query":"release checklist","match":"keyword","source_ids":["shared-core"]}`. Read a result with `get_page` and `{"source_id":"shared-core","slug":"notes/example","include_content":true}`.
- Store an authorized note with `put_page`. Supply `source_id`, `slug`, `content`, `content_origin:"tool_output"`, a fresh UUID in `request_id`, and `wait_ms:25000`. For edits supply the current `expected_revision`.
- Check `get_write_request` with the same request ID for a committed revision, including after a timeout. Only report a saved memory after the receipt confirms it.
