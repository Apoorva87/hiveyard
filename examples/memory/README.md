# Scenario 2: promote one fact through scoped memory

Each agent has its own private memory and a shared one it can read but not write. A fact only reaches the shared memory when a curator reviews it and writes it, and the write comes back with a receipt you can cite.

| Source | Coordinator | Builder | Shared curator |
| --- | --- | --- | --- |
| `agent-coordinator` | read, write | no access | no access |
| `agent-builder` | no access | read, write | no access |
| `project-smoke` | read | read | no access |
| `shared-core` | read | read | read, write |

A separate project curator credential writes `project-smoke`. This scenario does not use it.

## Before you involve agents

You do not need GBrain to check that the scripts themselves work:

```sh
examples/memory/selftest.sh
```

This runs the scripts against a small stand-in service. It tests the scripts' plumbing, such as decoding responses, resolving a slow write by its request ID and refusing a stale revision. It does not test GBrain.

## Run it for real

1. Start memory and check each role's grant:
   ```sh
   ./hiveyard up --full
   ./hiveyard demo memory            # the service is up and each token answers whoami
   ./hiveyard demo memory --smoke    # then the full grant, denial and promotion exercise
   ```
   The `--smoke` run is `checks/memory.py`: it writes to both private sources, requires the denials in the table above, promotes a synthetic shared fact and reads it back with both agents. This is the operator-run evidence. Keep it separate from anything an agent does itself.
2. Post the messages from [prompts.md](prompts.md) in the handoff thread. The builder writes a private note, then proposes a shared fact with public evidence.
3. Act as the curator. Run the promotion yourself so the curator token never reaches an agent's shell:
   ```sh
   examples/memory/promote.sh \
     --slug notes/events-fixture \
     --fact 'The handoff fixture has 6 events and 3 distinct names.' \
     --evidence 'checks/handoff/events.txt in the project worktree'
   ```
   It writes with a fresh request ID, waits for the committed receipt, reads the page back using the builder's own grant, and prints the lines to post in the thread. To change an existing page, pass `--expected-revision` with the revision from a fresh read. A stale revision is refused.

## What to check

- The builder's own write to `shared-core` is refused with `permission_denied`.
- The coordinator cannot read `agent-builder`, and the builder cannot read `agent-coordinator`.
- The promoted fact is readable by both agents, and its receipt names a source, slug, revision and request ID.
- A model-issued memory call and an operator-run script are different evidence. Record them on separate lines.

Keep `shared-curator.token` and `project-curator.token` out of any agent's reach. See [the memory runbook](../../docs/memory.md) for backup, restart and restore.
