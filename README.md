# Hiveyard

A Mac workspace where a Claude coordinator and a Codex builder collaborate in a private Buzz thread and use GBrain for scoped memory. Buzz owns the two local runtimes. Apple Container hosts the relay, memory service and trace store.

**First milestone is open.** The pinned GBrain server enforced private memory grants, committed a shared promotion, and recovered the evidence after a cold restart and a full archive restoration. These checks ran against the real handler in process. Codex completed a ChatGPT-backed CLI task. Claude reports a Pro login, but its noninteractive task returned “Not logged in.” Apple Container 1.3.1 is running. This session cannot manage its containers, and Buzz could not reach the private relay. [Acceptance record and remaining live checks](docs/acceptance.md#evidence-from-the-setup-mac)

## Bring up the team

Use an Apple Silicon Mac with Apple Container 1.3.1, the official Claude and Codex CLIs, Git, jq and Python 3. Keep the Mac awake and Buzz running during the exercise. Use synthetic team data. The local harnesses can read files accessible to their macOS user. If that login can access sensitive personal memory or its credentials, use a separate team login or an isolated worker for the exercise.

From the checkout, run `./start.command` or double-click **start.command** in Finder. It starts the relay, GBrain and Jaeger, checks reachability, and opens Buzz. On first launch it offers an existing owner public key or a new dedicated identity and displays the relay certificate before requesting hostname-specific trust. Run the memory and agent acceptance checks below after setup. For individual service operations, use the following runbooks.

1. Confirm `container ls --all` succeeds. Prepare the owner's identity and initialize the relay. An existing owner supplies their 64-character hex **public** key. For a fresh self-hosted installation, `infra/apple-container/relay/relay.sh init-new` creates the key for the later Buzz import. [Relay commands, dependencies and trust](infra/apple-container/relay/README.md)
2. Start the relay and trust its certificate for its hostname. Stage Buzz with `config/buzz/fetch-desktop.sh` on a fresh checkout. Open `.local/Buzz.app`, choose **Other options**, enter **https://localhost:8443**, then import the matching owner key when prompted. [Native setup](config/buzz/README.md)
3. Build the locked GBrain source, provision the synthetic team grants and start the service. Run the host and Linux reachability check, then the authenticated memory smoke. Preserve the printed run ID and committed receipts for the recovery exercise. [Memory and backup runbook](docs/memory.md)

   ```sh
   infra/apple-container/memory/service build
   infra/apple-container/memory/service provision
   infra/apple-container/memory/service start
   checks/worker-reachability.sh
   checks/memory.py
   ```

4. Start Jaeger with `observability/jaeger.sh start`. Configure native OTLP export in the team login and relaunch Buzz with the appropriate environment. Validate storage with the synthetic span before looking for spans from an actual agent turn. [Tracing and restart check](observability/README.md)
5. Sign in to each official runtime. Run `checks/host.sh` and the individual subscription checks. Create the two agents using the role files, then run the handoff, human intervention, review and memory promotion. [Buzz configuration](config/buzz/README.md) · [Live acceptance procedure](docs/acceptance.md)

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
