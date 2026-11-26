# Examples

Two scenarios that exercise the whole idea. Both use synthetic data, and both have a script you can run before you involve a single agent.

| Scenario | What it shows | Run first, no agents needed | Needs |
| --- | --- | --- | --- |
| [Handoff](handoff/README.md) | A coordinator hands work to a builder, a human steps in, a reviewer checks the artifact against a fixed answer. | `./hiveyard demo handoff` | `./hiveyard up --core`, Buzz, two agents |
| [Memory promotion](memory/README.md) | Each agent can read and write only where its grant allows. A shared fact only exists once a curator commits it and returns a receipt. | `examples/memory/selftest.sh` (stand-in service) | `./hiveyard up --full` for the live run |

Do the handoff first. The memory scenario reuses the same room and agents.

Every script prints one status word per line (`pass`, `fail`, `wait`, `ask`, `step`) on stderr and keeps command output on stdout, so you can pipe the output you care about.
