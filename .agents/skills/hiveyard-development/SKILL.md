---
name: hiveyard-development
description: Modify or extend Hiveyard’s framework, including service lifecycle, OpenClaw configuration, operator commands, dashboard accounting and memory integration.
---

Read [CLAUDE.md](../../../CLAUDE.md) for the shared checkout rules and current deployment evidence. Work in a separate Git worktree and merge the intended changes into main. Inspect other branches before interpreting a live feature that differs from main. A worktree isolates source edits, but the Mac’s containers, volumes, ports, Buzz login and private agent directories are shared.

Choose the source that owns the behavior:

| Change | Start here | Verify |
| --- | --- | --- |
| Operator commands or health | `hiveyard`, `checks/health.py`, `site/help.html` | Exercise the public command, exit status and plain output. HTML code examples marked `data-command` also supply the terminal reference. |
| Add or change a service | `infra/apple-container/`, `observability/jaeger.sh`, `versions.lock` | Check creation, repeat startup, stopped state and volume reuse. Use `python3 -m unittest discover -s checks` for lifecycle fixtures. |
| Change the contained agent | `agents/agent`, `agents/openclaw/generate.sh`, `runspec.sh`, `supervisor.mjs` under `agents/openclaw/` | Change the source that renders config or run arguments. Run the matching `agents/test/test_*.sh` with the stubs before applying it to a live agent. |
| Change accounting or launchers | `observability/dashboard.py`, `activity.py`, `dashboard_live.py` under `observability/` | Check both static and live rendering. Test deduplication and time bucketing with `python3 -m unittest discover -s observability`. Verify launch actions separately from report refresh. |
| Change memory grants or agent access | `config/gbrain/provision.sh`, the two `attach-*` installers and [Team memory](../../../docs/memory.md) | Verify each expected identity, writable source, cross-source denial and committed write receipt. |

Apple Container gives each guest its own loopback. Published Mac ports, guest ports and the relay’s TLS hostname can differ. OpenClaw’s default network must be first for its model connection. The read-only guest config is generated on the Mac. Scope changes to the relevant service so that verification in a worktree does not unintentionally recreate the live deployment.

For a public commit, stage only the intended files and run `bash agents/test/test_privacy.sh` after staging. Keep live evidence such as private transcripts, tokens, account identifiers and generated dashboard snapshots outside Git. Report whether the evidence came from a fixture, the actual service, or an agent turn.
