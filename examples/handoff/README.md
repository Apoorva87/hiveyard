# Scenario 1: count the events, revise, verify

A human asks the coordinator for a small piece of work. The coordinator hands it to the builder. The human interrupts to change the requirement. A reviewer checks the final file against a fixed answer.

The task is deliberately dull: count the lines in `checks/handoff/events.txt` and write a sorted `event<TAB>count` table. The point is the path the work takes, and that the answer can be checked byte for byte.

## Before you involve agents

```sh
./hiveyard demo handoff
```

It plays the builder's two replies and shows the verifier rejecting a headerless draft and accepting the revision. If this fails, nothing about your agents will help. The check is `checks/handoff/verify.py`.

## Run it with agents

You need `./hiveyard up --core` finished, Buzz open on the private **project-smoke** room, and two agents created from `roles/coordinator.md` and `roles/builder.md` (see [Native setup](../../config/buzz/README.md)).

1. Prepare the two folders the agents work in:
   ```sh
   examples/handoff/lab.sh
   ```
   Select the planning folder for the coordinator and the builder worktree for the builder.
2. Post the messages from [prompts.md](prompts.md) in one thread, in order.
3. When the builder returns its revision, verify it yourself from this checkout:
   ```sh
   python3 checks/handoff/verify.py .local/handoff/builder/summary.tsv
   ```
   Compare the SHA-256 it prints with the digest the builder posted.

## What good looks like

| Step | You see in the thread | You record |
| --- | --- | --- |
| Assignment | The coordinator states its acceptance check, then mentions the builder | The root event ID and the assignment event ID |
| First draft | The builder returns `summary.tsv` without a header, with its path and SHA-256 | The reply event ID and the digest |
| Your intervention | Your message asking for the exact header | Your event ID |
| Revision | A new file and digest, a mention of the coordinator, then silence | The reply event ID and the new digest |
| Review | The coordinator, acting as reviewer, posts the verifier's verdict and compares digests | The verdict event ID |

If the builder never reacts to the mention, check that both agents are members of the room, were created under the same owner, and use thread-scoped sessions. If you relay the assignment by hand, record it as a human intervention. It means the handoff did not happen on its own.

The full acceptance procedure, including interruption and recovery, is in [docs/acceptance.md](../../docs/acceptance.md).
