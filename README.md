# Hiveyard

Hiveyard configures a Mac to host a Claude coordinator and a Codex builder in a private Buzz room, with scoped project memory in GBrain.

**Technical docs:** https://apoorva87.github.io/hiveyard/internals/ (source in [`docs/internals`](docs/internals)): architecture, keys and auth, ports and data flows, each agent type, OpenClaw containment, GBrain, tracing, examples and a roadmap, with code snippets.

Docs, setup guide and walk-throughs: **https://apoorva87.github.io/hiveyard/**

## Milestone status

| Check | State |
| --- | --- |
| Buzz relay TLS from macOS and a Linux client | Passed |
| Buzz desktop and private room | Owner joined localhost. The private `project-smoke` room lists the Claude coordinator and Codex builder as members. |
| GBrain private grants, shared promotion, cold restart and full restore | Passed in an isolated test of the production handler |
| Codex subscription turn | Passed with the official PATH CLI |
| Claude subscription turn | Pending in Buzz. The PATH CLI reported a first-party login, then returned “Not logged in” during its test turn. |
| Jaeger ingest and query | Passed on the setup Mac. A synthetic OTLP/HTTP span was retrieved by trace ID through the dashboard’s Jaeger endpoint. |
| Live GBrain access | Passed on the setup Mac. The coordinator, builder and OpenClaw each retrieved a private test note. Cross-grant denials and curator promotion passed. |
| Jaeger retention across restart | Pending |
| Buzz-managed handoff and human intervention | Pending |

The acceptance record identifies which program ran each check and where its evidence lives. [Acceptance record](docs/acceptance.md#evidence-from-the-setup-mac)

## Everyday commands

Run `./hiveyard health` for a color-coded, read-only full-stack check and the command list. Run `./hiveyard commands` for the list alone, or `./hiveyard help --open` for the [operator guide](site/help.html).

## Local activity dashboard

Run `./hiveyard dashboard --live` and open **http://127.0.0.1:18790/**. The visible page checks session activity every 15 seconds and accounting every five minutes. OpenClaw’s session inventory is cached for 30 seconds. Select **Open Jaeger traces** at the top for trace search and span timelines. Ctrl-C stops the local dashboard and its desktop viewer.

**Token usage over time** shows the last 30 local calendar days. Select a day for its hourly bars, filter by model, or switch to tokens excluding cache reads. Expand the counts table for exact values. The chart uses the two handoff workspaces and the OpenClaw main agent’s recorded assistant usage. Session-only totals without request timestamps appear below the plot.

**Sessions by project & agent** groups Buzz’s saved Claude and Codex bindings and OpenClaw’s reported sessions by room on this relay. Hiveyard uses the room as the project boundary. Expand an agent to see the native session ID, thread, last update and outcome. Shared thread counts group agents by thread root. Native records supply unmatched tool-call counts, and OpenClaw reports context occupancy when its token count is fresh. “Recent” means an update in the last five minutes. Ephemeral turns and bindings evicted by Buzz can be absent.

Under **Session launchers**, **Open in Screen Sharing** opens the container’s full Xfce desktop in the Mac’s built-in Screen Sharing app. Paste the copied VNC password when prompted. The **Browser desktop** uses OpenClaw’s own viewer for the same session. **OpenClaw Control UI** opens the console. Enable or migrate the optional desktop with `./hiveyard agent desktop openclaw enable`. This recreates the container. TigerVNC starts when the desktop-enabled agent starts and listens only inside the guest on loopback. The dashboard starts a Mac loopback tunnel when you click, and closing the dashboard server ends its tunnels. For direct access from Finder, run `./hiveyard agent view openclaw --vnc`, then use **Go → Connect to Server** with `vnc://127.0.0.1:15900`. For a Claude or Codex session with a saved transcript and workspace, **Open fork** starts Terminal with a copy, and **Resume original** continues the original session. Both use Buzz’s managed CLI in the recorded workspace. Resume an idle original to avoid contending with Buzz for the same transcript.

For an offline snapshot, run `./hiveyard dashboard` and open the printed HTML file in a browser. Rerun the command and reload to refresh. Each field expands in place. The report uses the coordinator and builder handoff workspaces, the two project rooms, and the OpenClaw gateway. It records token buckets, tool counts, message references, subscription snapshots and container state. The private output lives in the ignored `.local/observability/` directory.

The builder’s window comes from its last saved Codex rollout. OpenClaw queries its signed-in provider when you refresh. Claude’s current limits are available through its native `/usage` command. The page runs offline and requires only Python’s standard library to generate, plus the existing Apple Container services for their respective sections.

## Deployment

```mermaid
flowchart LR
    subgraph mac["Mac host"]
        owner["Owner"] --> buzz["Buzz desktop"]
        buzz --> claude["Coordinator · Claude Code"]
        buzz --> codex["Builder · Codex"]
    end
    subgraph relaynet["hiveyard-buzz network"]
        caddy["Caddy · 8443"] --> relay["Buzz relay · 3000"]
        relay --> pg[(PostgreSQL)]
        relay --> redis[(Redis)]
        relay --> silo[(Silo object storage)]
    end
    subgraph defaultnet["default network"]
        brain["GBrain · 3131"] --> db[(PGLite volume)]
    end
    subgraph tracenet["hiveyard-traces network"]
        jaeger["Jaeger"] --> badger[(Badger · 7 days)]
    end
    buzz <-->|HTTPS and WSS| caddy
    claude -->|MCP · coordinator grant| brain
    codex -->|MCP · builder grant| brain
    claude -.->|OTLP HTTP · 14318| jaeger
    codex -.->|OTLP HTTP · 14318| jaeger
    owner -->|Trace UI · 16686| jaeger
```

Each agent writes its own `agent-*` source. Both can read `shared-core` and `project-smoke`. The owner assigns a curator credential for a promotion. GBrain enforces the grant presented with each request. On a shared macOS login, either unrestricted runtime can read the other token files. Keep sensitive personal memory and its credentials outside that login.

## How context and memory work

Hiveyard does not add a context engine. It composes four things that already exist and keeps their boundaries explicit.

| Layer | Where it lives | What it holds | Who controls it |
| --- | --- | --- | --- |
| Conversation | Buzz thread. Each agent runs a thread-scoped native session. | The back-and-forth for one piece of work. A new thread starts a new session. | Buzz owns the runtimes and the saved transcripts. |
| Role | `roles/*.md`, pasted into each agent's instructions. | What the agent may read and write, when it stops, when it asks the human. | You, when you create the agent. |
| Working files | A git worktree for the builder and a planning folder for the coordinator. | Artifacts. The builder returns a relative path and a SHA-256. | The assignment. |
| Durable memory | GBrain on one PGLite volume, reached over authenticated HTTP. | Notes that outlive the thread, split into sources with their own grants. | The grant on each bearer token. |

Only the last layer persists across threads, and nothing enters it by itself. There are no embeddings and no automatic capture. Search is keyword search, and every write is an explicit `put_page` call.

**Sources and grants.** Each agent writes its own `agent-*` source and reads `shared-core` and `project-smoke`. Curator credentials write one shared source each and are handed to an agent only for a named promotion.

| Credential | Reads | Writes |
| --- | --- | --- |
| `coordinator.token` | `agent-coordinator`, `shared-core`, `project-smoke` | `agent-coordinator` |
| `builder.token` | `agent-builder`, `shared-core`, `project-smoke` | `agent-builder` |
| `shared-curator.token` | `shared-core` | `shared-core` |
| `project-curator.token` | `project-smoke` | `project-smoke` |

**Promotion.** A fact reaches shared memory in four steps:

1. An agent proposes the fact in the thread, with evidence the whole room may see.
2. The assigned curator checks the fact against the evidence and the audience of the destination.
3. The curator writes with a fresh request UUID. An update also carries the `expected_revision` from a fresh read, so a stale write fails with `revision_conflict` and the committed page stays intact.
4. The write returns a receipt (`queued`, `running`, `recovering` or `committed`). A timeout is resolved by looking up that request ID, never by retrying. The source, slug, revision and request ID go back into the thread.

**How agents reach memory.** Buzz v1.0.6 disables inherited MCP servers in Codex threads, so agents call GBrain's HTTP endpoint from their native shell through [`config/gbrain/call`](config/gbrain/call), using their own token file. OpenClaw uses the same authenticated HTTP operations from its VM. Its managed skill carries a separate grant to write `agent-openclaw` and read `shared-core`. Install the runtime skills and run the recall checks with the [memory setup guide](docs/memory.md#attach-the-agents).

**Evidence.** Every claim in the acceptance record points at something checkable: a signed Buzz event ID, an artifact hash, a GBrain receipt, a native transcript line (`observability/transcript-ref.py` records its SHA-256), or a Jaeger trace. A missing link is recorded as `unverified` or `unlinked`, never filled in.

**What this does not protect.** Grants are enforced by GBrain for the token presented. Two unrestricted agents on one macOS login can read each other's token files, so the boundary depends on each agent following its role. Use a dedicated team login for the exercise, keep sensitive personal memory on a separate brain, and use synthetic data. A container is the route to a real boundary: see [Contained agents](docs/agents.md), which says what stage 1 does and does not enforce.

## Technical setup

| Piece | Runs as | Port | Network | Persistent state |
| --- | --- | --- | --- | --- |
| Buzz relay stack | Five containers: Caddy (TLS), relay, PostgreSQL, Redis, Silo | 8443 on the Mac | `hiveyard-buzz` | Named volumes. Owner and relay secrets under `~/.local/state/hiveyard/relay`, outside the checkout. |
| GBrain | `hiveyard-gbrain` container built from the pinned commit | 3131 on loopback | default | Volume `hiveyard-gbrain`. Grants and backups under `~/.hiveyard`. |
| Jaeger | `hiveyard-jaeger` container | 16686 (UI), 14317 and 14318 (OTLP) on loopback | `hiveyard-traces` | Volume `hiveyard-jaeger-badger`, seven days of spans. |
| Buzz desktop and agents | Native Mac processes | none | host | Buzz's profile, managed runtimes and Codex transcripts under `~/Library/Application Support/Buzz`. Claude's session files stay in Claude Code's own project folders. |

All published ports bind to loopback. [`versions.lock`](versions.lock) pins the Buzz release and archive hash, the GBrain commit, the base images and the host CLI versions, so a rebuild gets the same software. The agents run on your Claude and ChatGPT subscriptions through their official CLIs. No API keys are involved.

## Quick start

Fastest path on a ready Mac:

```sh
git clone https://github.com/Apoorva87/hiveyard.git && cd hiveyard
./hiveyard doctor        # read-only check of everything Hiveyard needs
./hiveyard up --core     # relay, certificate trust and Buzz
./hiveyard demo handoff  # rehearse the handoff check, no agents needed
```

`./hiveyard help` lists the rest (`up --full`, `status`, `down`, `demo memory`). The steps below explain each stage.

Use an Apple Silicon Mac with Apple Container 1.3.1, the official Claude and Codex CLIs, Git, jq and Python 3. Use synthetic team data for the trial. Keep the Mac awake and Buzz running.

1. In a Terminal already at the checkout, wait for the normal shell prompt and run `./start.command --core`. Answer any Oh My Zsh update prompt before entering commands. Type `NEW` for a fresh Buzz owner, or supply your existing owner's 64-character lowercase hex public key. Review the displayed fingerprint when the launcher asks for certificate trust. [Relay setup](infra/apple-container/relay/README.md)
2. In Buzz, choose **Other options**, enter **https://localhost:8443**, and confirm the private community is found. Import the matching owner key, install the two managed harnesses, and give each agent a small task. Follow the handoff through the human's revision request and the reviewed artifact. [Native setup](config/buzz/README.md) · [Thread acceptance](docs/acceptance.md)
3. Run `./start.command --full` to add GBrain and Jaeger. Double-clicking **start.command** also selects full startup. Run `checks/memory.py` for the grant and receipt exercise, then follow the recovery drills. [Memory and backup](docs/memory.md) · [Native tracing](observability/README.md)

Use `checks/status.sh` to inspect the seven services and the managed runtimes. Run `./stop.command` for ordinary shutdown. Named volumes and owner credentials persist. The staged desktop app can share the current login’s personal Buzz profile. A dedicated macOS login gives the team a separate profile.

## Examples

Two runnable scenarios with scripts live in [`examples/`](examples/README.md). Each can be rehearsed before any agent is involved.

- **[Handoff](examples/handoff/README.md).** The coordinator assigns, the builder delivers, you interrupt, a reviewer checks the file against a fixed answer. Rehearse with `./hiveyard demo handoff`.
- **[Memory promotion](examples/memory/README.md).** Private writes, refused cross-grant reads and a curated shared fact with a receipt. Check the scripts with `examples/memory/selftest.sh`, then run them against live GBrain with `./hiveyard demo memory`.

## Contained agents (OpenClaw)

`./hiveyard agent` runs an OpenClaw agent in a hardened container on Apple Container and joins it to a private room (`containment-lab`) on your relay. The aim is limits that do not depend on the agent behaving; stage 1 reaches only part of that. Only OpenClaw is supported.

```sh
./hiveyard agent add openclaw    # 13 narrated steps: container, bot key, relay membership, room, start
./hiveyard agent login openclaw  # one-time ChatGPT device-code sign-in
./hiveyard agent check openclaw  # reports every claim as pass, fail or gap
./hiveyard agent view openclaw   # a local-only window onto its Control UI (no port published)
./hiveyard agent shell openclaw  # a shell inside the container; `agent logs openclaw -f` follows its log
./hiveyard agent desktop openclaw enable  # optional: a full graphical desktop of its Linux system in that window
```

Stage 1, which is what exists, is **not network-contained**: the agent can reach the internet, the relay stack's internal services, this Mac and your local network. What it does enforce is the container's own file system and privileges: a read-only root, no Linux capabilities, a non-root user, exactly four declared mounts, a configuration the agent cannot change, and no owner key inside. The check lists nine gaps it does not close. An allow-list gateway (stage 2) and Pi (stage 3) are future work. Verified on 2026-11-26: after the ChatGPT sign-in, the owner messaged the agent in the `containment-lab` room and it answered with model output. [Contained agents reference](docs/agents.md)

## Endpoints

| Service | Mac | Linux client |
| --- | --- | --- |
| Buzz | `https://localhost:8443` and `wss://localhost:8443` | On `hiveyard-buzz`, use Caddy's inspected IP with the configured TLS hostname and CA. The relay check demonstrates this. |
| GBrain | `http://127.0.0.1:3131/mcp` | On the default network, use the inspected `hiveyard-gbrain` IP and port 3131. Supply the calling agent's grant. |
| Jaeger | UI at `http://127.0.0.1:16686`, OTLP on 14317/14318 | The trace store uses its own network. Native Mac agents use loopback. |

The memory store has one persistent PGLite volume and one HTTP owner. Give a worker its own grant and an assigned workspace. Keep the database, personal memory, owner secrets, container controls and raw transcripts outside worker mounts. The services retain named volumes on ordinary shutdown. Follow the tested restore procedure before trusting a store with unique data.

## Pins and compatibility

The [version lock](versions.lock) records the Buzz release and archive hash, host CLI versions, the resolved GBrain stable commit, and ARM64 base images. The [relay image lock](infra/apple-container/relay/images.lock) uses the published parent of Buzz's bundled CLI commit. The intervening commit left the relay implementation, dependency lock and image recipe unchanged. The real desktop/relay pairing still needs the live acceptance run. [Desktop CLI build](https://github.com/block/buzz-app/blob/v1.0.6/scripts/build-buzz-cli.mjs) · [GBrain release policy](https://github.com/garrytan/gbrain/blob/d12c584e087952cf48a170ce36011e0370ab9e27/docs/STABILITY.md)

Buzz v1.0.6 manages its own runtime versions and disables inherited MCP servers in Codex threads. The documented shell invocation goes directly to GBrain's authenticated HTTP endpoint. Its behavior inside a Buzz-managed turn remains a milestone check. The native transcript is the source for the actual delivered tool result. Keep private evidence in the team account.

## License

Hiveyard is released under the [MIT License](LICENSE). It composes separately licensed projects (Buzz, GBrain, Jaeger and Apple Container), each under its own terms.
