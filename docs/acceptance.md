# Run the first collaboration

Use a private Buzz room and synthetic fixtures. Keep this checkout as the trusted source of the checker. Create a separate worktree and a planning folder in the team account. Run these commands from the repository root and select the respective folders in Buzz.

```sh
lab="$HOME/hiveyard-smoke"
mkdir -p "$lab/planning"
git worktree add --detach "$lab/builder" HEAD
```

## One root, two agents, one human intervention

1. In **project-smoke**, start a thread addressed to the coordinator. Ask it to send the builder one assignment to count every line in `checks/handoff/events.txt`, then write the event names and counts in sorted order to `summary.tsv` in its assigned worktree. Ask for an initial draft without a header and a pause for human review. Record the community, room, signed root event ID and both agent public identities privately.
2. The coordinator mentions the builder using Buzz's native message tool. The builder returns the artifact or its accessible path and digest in the same thread. Record both event IDs. A handoff passes when the receiving agent actually executes the assignment. If the mention fails, check membership, common owner attestation and session state. Record any human-relayed assignment as a separate intervention.
3. Reply as the human in the same thread. Mention the builder and request the exact header `event<TAB>count`, UTF-8 and a final LF. The builder returns the revised artifact and digest, mentions the coordinator and stops.
4. Assign the reviewer instructions to the coordinator for this turn. Run `python3 checks/handoff/verify.py "$lab/builder/summary.tsv"` from the trusted checkout. Compare the printed SHA-256 to the returned digest. Post the verdict as the reviewer in the same thread.
5. Ask the builder for a memory proposal using this public fixture as evidence. The human selects a trusted curator and the shared-core credential for this action. Record the signed proposal message, generate a fresh request UUID and write through GBrain. For an update, use the revision from a fresh authorized read. Resolve a timeout by looking up that UUID. Post the source, slug, revision, committed request ID and the safe evidence reference in the thread. Verify the result with the builder's own grant.

Record an outcome for each step. `checks/memory.py` independently verifies the native grant and receipt mechanics. An operator-run smoke and a model-issued memory call provide different evidence. Keep them as separate entries.

## Interruption and recovery

- In the same thread, give a harmless follow-up and use Buzz's **Interrupt** action during the turn. Record the signed trigger, native session/turn ID, last tool output if any, and terminal or interrupted state. Inspect the native transcript while it is available. Cross-check the root ID and tool-call ID before recording an association. [Transcript and trace procedure](../observability/README.md)
- Record an existing signed relay event, a memory smoke run ID and the synthetic Jaeger storage trace ID before stopping services. Confirm each stop and start succeeds. Reopen that relay event, run `checks/memory.py --verify RUN_ID` and look up the original synthetic trace with `checks/trace-smoke.py TRACE_ID`. Check any actual model trace separately in Jaeger using its own trace ID.
- Reopen the Buzz thread. Record whether each native session resumed, and the new session ID if the harness created one. Before replaying a command with effects, check its receipt, the returned artifact, and the external destination. The owner decides about any still-ambiguous effect. A new attempt gets its own number.
- Exercise the memory archive against an empty restore destination using the memory runbook. Keep the recovery record with the private backup. The published repo should contain only scripts, configuration and synthetic fixtures.

## Completion record

Keep one private record per attempt. Include the Buzz root and handoff event IDs, agent identities, managed CLI versions, session and tool IDs, artifact path and SHA-256, memory receipt and revision, observed trace/span IDs, human intervention, and outcome. Record the runtime's reported usage only when available. Mark unavailable read payloads, unresumable sessions and missing trace links explicitly.

The Hermes trial opens after the local pair completes this sequence. Its evidence must include its own official login, separate Buzz identity and GBrain grant, a returned artifact, and independent start/stop. Evaluate OpenClaw only for a distinct capability. The macOS VM remains a separate optional track.

## Evidence from the setup Mac

These checks used synthetic fixtures on November 25–26, 2026. The first Buzz thread is still outstanding.

| Check | Observed result |
| --- | --- |
| Native CLI subscriptions | Codex returned the expected answer using ChatGPT sign-in. Claude reported a first-party Pro login, but its noninteractive turn returned “Not logged in.” |
| GBrain authorization and receipts | The pinned Express MCP handler processed real bearer credentials against PGLite using an in-process request transport. Each agent could read its own write and received an explicit denial for the peer's private page. GBrain denied the builder's shared write and private cross-source search. Both agents read the curator’s revised shared fact and its evidence. |
| GBrain recovery | A new process reopened the database and passed the same read-only smoke run. The curator recovered its original receipt. The builder could not retrieve that receipt, and a stale curator update returned `revision_conflict` with the committed page intact. A full GBrain archive restored into a fresh destination contained the revised shared fact and both private fixtures. |
| Native memory evidence | Smoke run `bd778a777c2742fba5fdfd150ce92241`, final shared receipt `c0534df7-be88-47ea-af21-f9abd191c7b6`, revision `3a025a30-7ab6-477e-a4fb-7346bf909250`. These IDs belong to the disposable test brain. |
| Apple Container and relay | The owner's launcher initialized the private bucket and matching Buzz identity. The relay passed TLS readiness from the Mac and a Linux client. A second Mac request verified the exported CA and received HTTP 200. |
| GBrain image | The BuildKit VM started after the owner disabled Rosetta. Its first ARM64 build reached the CLI smoke check and failed because the image lacked `src/cli.ts`. The corrected build context contains the pinned entry point, and the extracted source passed the same command on macOS. |
| Tracing | The native Jaeger binary validated its configuration and reopened its Badger files. |

Live GBrain reachability, relay event survival, OTLP span retention, and the two Buzz-managed agents' handoff, intervention, interruption and trace correlation need a deployment run.
