---
name: hiveyard-operations
description: Inspect or troubleshoot a running Hiveyard installation, including Buzz delivery, OpenClaw desktop access, scoped GBrain memory, Jaeger traces and dashboard sessions.
---

Start in the checkout used to launch the stack. Run `./hiveyard health` for live checks and `./hiveyard status` for VM state, networks and published ports. `./hiveyard commands` lists the operator shortcuts. Match the failing row to the user's symptom before changing a service.

- **Buzz delivery.** The native Claude coordinator and Codex builder run on the Mac under Buzz. OpenClaw is a separate Linux VM with its own Buzz plugin, room configuration and sender policy. Inspect the installed channel capabilities and the running account for the affected agent. For a room issue, verify the expected room, member, sender and thread. A successful relay readiness check establishes connectivity only. When examining traffic, use event IDs, roles and timestamps.
- **Sessions and desktop.** Open the live dashboard for Buzz room-to-session bindings. Choose a fork when inspecting an active native conversation. OpenClaw’s web console, its full Xfce desktop and a native agent terminal are three different destinations. The dashboard starts a loopback forwarder on demand. Closing it ends its tunnels. Agent start and desktop enable can recreate the VM and interrupt a live turn.
- **Memory.** Check the three identity rows in the health report first. The native roles call from their assigned workspaces. OpenClaw calls from its guest with a dedicated grant. Each agent writes to its own source. To distinguish reachability from recall, use the grant and receipt checks in [Team memory](../../../docs/memory.md). The smoke tests create synthetic pages. The optional agent check uses a model turn.
- **Telemetry.** The dashboard reads token accounting from native records and the OpenClaw store. Jaeger contains the spans actually exported to it. To verify the collector, `checks/trace-smoke.py` writes and queries one synthetic span. A successful smoke trace establishes that path for the synthetic sender. For a missing runtime trace, match a real turn and inspect the export configuration for the process Buzz launched.

The [operator guide](../../../site/help.html) lists local launchers and their side effects. Keep credentials and raw transcripts out of diagnostics. Use the supported grant helpers for authenticated checks.
