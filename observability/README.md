# Recover a Buzz handoff

Use a dedicated team macOS login for this milestone. Local model processes, transcripts and the Jaeger query UI are accessible to that user. Run the smoke task with non-sensitive project data. Keep sensitive personal brains, their transcripts and their credentials in a separate trust boundary.

## Start the trace store

From the repository root, run the following on the Mac.

```sh
(
  set -e
  observability/jaeger.sh start
  trace_id=$(checks/trace-smoke.py)
  observability/jaeger.sh stop
  observability/jaeger.sh start
  checks/trace-smoke.py "$trace_id"
)
```

The first check writes one synthetic span and queries it. After restart the second check looks up that same span without sending another. Wait for Jaeger startup if the connection is refused. Use `observability/jaeger.sh logs` for diagnostics. The lookup checks for the synthetic storage span carrying the original trace ID. The first lookup exercises ingest and query. The second lookup tests retention when the stop and start both succeed. For a real runtime turn, use Jaeger's UI to open its trace and record the native session or request ID that links the trace to the transcript.

Jaeger runs on its own Apple Container network, `hiveyard-traces`. The Mac reaches OTLP/gRPC on `127.0.0.1:14317`, OTLP/HTTP on `127.0.0.1:14318` and the UI on `http://127.0.0.1:16686`. Treat the guest address as reachable from the Mac and every container attached to that network. Keep general workers off it. The UI and receivers have no login. Badger retains spans for seven days on the named volume `hiveyard-jaeger-badger`. Stopping Jaeger keeps the volume. Keep its configuration directory in place for restart. [Jaeger Badger](https://www.jaegertracing.io/docs/2.23/storage/badger/) · [Apple Container networks](https://github.com/apple/container/blob/1.3.1/docs/networking.md#creating-and-using-a-separate-isolated-network)

## Enable native trace export

- **Claude Code.** Run `./start.command --core` with Buzz closed. The launcher sources `observability/claude-traces.env` and passes the trace settings explicitly through macOS LaunchServices. An already-running Buzz process keeps its original environment. This config enables traces and disables prompt text, tool contents, raw API bodies, logs and metrics. Start Jaeger before the turn whose spans you want to inspect. Verify the service and span IDs against the actual turn. [Claude observability](https://code.claude.com/docs/en/agent-sdk/observability)
- **Codex.** Merge the keys in `observability/codex-traces.toml` into the team login's user-level Codex config, then restart Buzz. The managed Codex home shares that config. A project-local TOML cannot configure telemetry. This change also covers other Codex sessions using that home. Use native counts for reported token usage. Record any usage gaps and keep API price estimates out of subscription cost reports. [Codex configuration](https://learn.chatgpt.com/docs/config-file/config-reference) · [Buzz Codex home](https://github.com/block/buzz-app/blob/v1.0.6/src/bundled/codex/README.md#conversation-storage)
- Jaeger accepts traces with this configuration. For interruptions, crashes or exporter failures, retain the Buzz event and native session IDs even if no trace arrived.

## Collect the first handoff

1. Use **Thread** session scope for both agents. Save the community, channel ID, root event ID and each agent's pubkey privately. Record the coordinator's actual assignment event, the builder's reply event and the owner's intervention in that thread. Keep separate attempt numbers for interruptions and retries.
2. Open each agent's transcript for that conversation in Buzz. For local Claude the source is the applicable Claude Code project/session JSONL. For Codex it is the saved rollout in Buzz's Codex home under `~/Library/Application Support/Buzz/codex-home`. Choose the operator-reviewed user prompt record with the Buzz routing section and the corresponding native tool call and result. Its root, membership key, session and turn provide the join. A timestamp alone cannot establish it. [Buzz transcripts and activity](https://github.com/block/buzz-app/blob/v1.0.6/docs/agents.md)
3. Take a private snapshot of each completed transcript under the source's access controls. Keep its pathname alongside the following local index. The helper reads only the named file. For example, set `transcript` to that snapshot, `prompt_line` to the native prompt's line number, and `result_line` to the corresponding tool output's line number.

   ```sh
   umask 077
   evidence=$(mktemp -d "${TMPDIR:-/tmp}/hiveyard-evidence.XXXXXX")
   observability/transcript-ref.py "$transcript" "$prompt_line" > "$evidence/refs.jsonl"
   observability/transcript-ref.py "$transcript" "$result_line" >> "$evidence/refs.jsonl"
   ```

   Move the index into the owner's private evidence directory before temporary files expire. Each row contains the native session, line number and SHA-256 of the original JSONL bytes including LF. Routing appears for recognized thread-scoped user prompts. Select a separate row for the tool call and match the native call ID to its returned output. Cross-check the Buzz routing against the signed relay history. The line reference permits later verification against the snapshot. A reported result hash here covers the containing record, including its metadata.
4. Record the artifact's path and SHA-256, native turn/request IDs, outcome and the runtime's reported usage when present. For a shared write also record the GBrain source, slug, request/receipt ID and native revision. Keep raw tool output inside the private snapshot. A delivered memory read requires the actual native response and evidence linking it to the call. Mark a missing, truncated or ambiguous response **unverified**. A later GBrain fetch describes a different read.
5. If the native trace records the session or request ID, copy its trace/span ID into the private index. Record **unlinked** when those IDs cannot be matched. Interrupt a harmless test turn and recover its last accepted prompt, tool or absence of tool output and any terminal event. Before retrying a mutation, inspect the original receipt and confirm its outcome. An uncertain external effect needs an owner decision.

Buzz v1.0.6 already carries routing in its native turn prompts. The initial check uses those saved records. A future passive hook can subscribe to `PostToolUse` through `ctx.agents.registerHook` with `host.agentHooks` for the two harnesses. Its trusted callback context gives the agent and session. Native payloads may contain secrets. The callback has no universal thread root, traceparent or span ID. Codex has no SessionEnd hook, and callback failures can fail open. Use the existing record when available and keep missing links explicit. [Buzz hook contract](https://github.com/block/buzz-app/blob/v1.0.6/docs/agent-tool-hooks.md) · [Claude prompt routing](https://github.com/block/buzz-app/blob/v1.0.6/src/bundled/claude-code/prompt.ts) · [Codex prompt routing](https://github.com/block/buzz-app/blob/v1.0.6/src/bundled/codex/prompt.ts)
