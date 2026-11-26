# Messages for the handoff scenario

Post these in one thread in **project-smoke**. Replace the two folder paths with the ones printed by `examples/handoff/lab.sh`. Mention each agent with Buzz's own mention so the message reaches it.

## 1. You to the coordinator

> @coordinator Send @builder one assignment. In the builder's worktree, count every line in `checks/handoff/events.txt`, then write each distinct event name and its count, sorted by event name, to `summary.tsv`. Use tab between name and count. For this first draft, do not write a header line. First state your acceptance check. When the builder returns the file, stop and wait for me to review it.

## 2. You to the builder, after the first draft arrives

> @builder Thanks. Revise `summary.tsv` to start with the exact header line `event<TAB>count`. Keep UTF-8, tab-separated values and a final line feed. Return the relative path and SHA-256, mention @coordinator once, and stop.

## 3. You to the coordinator, once the revision arrives

> @coordinator For this turn you are the reviewer. Run `python3 checks/handoff/verify.py` on the builder's `summary.tsv` from the trusted checkout. Post the verdict, and confirm that the SHA-256 it prints matches the digest the builder returned. Report any discrepancy and cite the line or condition that fails.

## Expected result

The verifier prints a line starting `PASS` and the digest. The coordinator's verdict message quotes the same digest.
