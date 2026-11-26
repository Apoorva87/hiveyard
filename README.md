# Hiveyard

Hiveyard configures a Mac to host a Claude coordinator and a Codex builder in a private Buzz room, with scoped project memory in GBrain.

## Milestone status

| Check | State |
| --- | --- |
| Buzz relay TLS from macOS and a Linux client | Passed |
| Buzz desktop and private room | Owner joined localhost. The private `project-smoke` room lists the Claude coordinator and Codex builder as members. |
| GBrain private grants, shared promotion, cold restart and full restore | Passed in an isolated test of the production handler |
| Codex subscription turn | Passed with the official PATH CLI |
| Claude subscription turn | Pending in Buzz. The PATH CLI reported a first-party login, then returned “Not logged in” during its test turn. |
| Live GBrain reachability and Jaeger span retention | Pending |
| Buzz-managed handoff and human intervention | Pending |

The acceptance record identifies which program ran each check and where its evidence lives. [Acceptance record](docs/acceptance.md#evidence-from-the-setup-mac)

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
    claude -.->|OTLP HTTP · 4318| jaeger
    codex -.->|OTLP HTTP · 4318| jaeger
    owner -->|Trace UI · 16686| jaeger
```

Each agent writes its own `agent-*` source. Both can read `shared-core` and `project-smoke`. The owner assigns a curator credential for a promotion. GBrain enforces the grant presented with each request. On a shared macOS login, either unrestricted runtime can read the other token files. Keep sensitive personal memory and its credentials outside that login.

## Quick start

Use an Apple Silicon Mac with Apple Container 1.3.1, the official Claude and Codex CLIs, Git, jq and Python 3. Use synthetic team data for the trial. Keep the Mac awake and Buzz running.

1. In a Terminal already at the checkout, wait for the normal shell prompt and run `./start.command --core`. Answer any Oh My Zsh update prompt before entering commands. Type `NEW` for a fresh Buzz owner, or supply your existing owner's 64-character lowercase hex public key. Review the displayed fingerprint when the launcher asks for certificate trust. [Relay setup](infra/apple-container/relay/README.md)
2. In Buzz, choose **Other options**, enter **https://localhost:8443**, and confirm the private community is found. Import the matching owner key, install the two managed harnesses, and give each agent a small task. Follow the handoff through the human's revision request and the reviewed artifact. [Native setup](config/buzz/README.md) · [Thread acceptance](docs/acceptance.md)
3. Run `./start.command --full` to add GBrain and Jaeger. Double-clicking **start.command** also selects full startup. Run `checks/memory.py` for the grant and receipt exercise, then follow the recovery drills. [Memory and backup](docs/memory.md) · [Native tracing](observability/README.md)

Use `checks/status.sh` to inspect the seven services and the managed runtimes. Run `./stop.command` for ordinary shutdown. Named volumes and owner credentials persist. The staged desktop app can share the current login’s personal Buzz profile. A dedicated macOS login gives the team a separate profile.

## Endpoints

| Service | Mac | Linux client |
| --- | --- | --- |
| Buzz | `https://localhost:8443` and `wss://localhost:8443` | On `hiveyard-buzz`, use Caddy's inspected IP with the configured TLS hostname and CA. The relay check demonstrates this. |
| GBrain | `http://127.0.0.1:3131/mcp` | On the default network, use the inspected `hiveyard-gbrain` IP and port 3131. Supply the calling agent's grant. |
| Jaeger | UI at `http://127.0.0.1:16686`, OTLP on 4317/4318 | The trace store uses its own network. Native Mac agents use loopback. |

The memory store has one persistent PGLite volume and one HTTP owner. Give a worker its own grant and an assigned workspace. Keep the database, personal memory, owner secrets, container controls and raw transcripts outside worker mounts. The services retain named volumes on ordinary shutdown. Follow the tested restore procedure before trusting a store with unique data.

## Pins and compatibility

The [version lock](versions.lock) records the Buzz release and archive hash, host CLI versions, the resolved GBrain stable commit, and ARM64 base images. The [relay image lock](infra/apple-container/relay/images.lock) uses the published parent of Buzz's bundled CLI commit. The intervening commit left the relay implementation, dependency lock and image recipe unchanged. The real desktop/relay pairing still needs the live acceptance run. [Desktop CLI build](https://github.com/block/buzz-app/blob/v1.0.6/scripts/build-buzz-cli.mjs) · [GBrain release policy](https://github.com/garrytan/gbrain/blob/d12c584e087952cf48a170ce36011e0370ab9e27/docs/STABILITY.md)

Buzz v1.0.6 manages its own runtime versions and disables inherited MCP servers in Codex threads. The documented shell invocation goes directly to GBrain's authenticated HTTP endpoint. Its behavior inside a Buzz-managed turn remains a milestone check. The native transcript is the source for the actual delivered tool result. Keep private evidence in the team account.
