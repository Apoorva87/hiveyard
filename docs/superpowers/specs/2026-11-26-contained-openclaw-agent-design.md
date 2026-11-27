# Contained OpenClaw agent: design

Status: approved by the owner on 2026-11-26 with the decisions recorded below. Stage 1 of a three-stage effort.

## Intent and why

The owner wants an agent they can be sure is contained: it can touch only the workspace it was given, it can use only the credentials it was given, and what it can reach on the network is something the owner decided. Today's Claude and Codex agents run as native Mac processes under Buzz with broad local permissions, so the memory grants are honour-system (see "What this does not protect" in the README and on the docs site). A container removes that dependence on the agent behaving.

OpenClaw is the first target because every piece of its route is official: its published image (`ghcr.io/openclaw/openclaw`), its documented read-only-root layout, and its official Buzz channel plugin (`@openclaw/buzz`), which connects the agent to a Buzz room directly over `wss://` with its own Nostr key and does not need the Buzz desktop app to host it. Pi follows later (stage 3) and needs us to write our own adapter.

The owner's rule: official routes only. Where something must be built, we build it, and we do not depend on third-party adapters (no `pi-acp`, no community `buzz-acp.py`).

## Stages

| Stage | Delivers | Containment claim it earns |
| --- | --- | --- |
| 1 (this document) | A hardened OpenClaw container that joins a test room on the Hiveyard relay and replies, using subscription login. A containment check that reports what is and is not enforced. | The container's own file system and privileges: read-only root, four declared mounts, no capabilities, immutable configuration, no owner key inside. It is NOT contained on the network, and its relay identity and model credential are NOT limited. The check lists each of these as a gap. |
| 2 | An allow-list gateway we write: DNS plus SNI pass-through on an internal network. | Network: the agent reaches only named hosts. |
| 3 | A contained Pi agent through an adapter we write, over the official `buzz-acp` harness. | Same claims, second runtime. |

Stages 2 and 3 get their own design documents. This document designs stage 1 and the seams stages 2 and 3 plug into.

## Goals (stage 1)

1. `./hiveyard agent add openclaw` sets up and starts one OpenClaw agent in a container, with a model-access mode chosen in setup: `subscription` (implemented), `apikey` and `local` (the setup interface and config shape exist; they are documented as not yet implemented and fail with a clear message).
2. The container runs with: read-only root filesystem, `--cap-drop ALL`, a non-root user, memory and CPU limits, a tmpfs for `/tmp`, and exactly these mounts and no others: its workspace (read-write), its state volume (read-write), the relay's public CA certificate (read-only), and its generated configuration (read-only).
3. The agent has its own Nostr identity. It is added to a dedicated test room with the Bot role by the owner, using the owner key on the host. The owner key never enters the container.
4. With the owner's one-time device-code login completed, an owner message that mentions the agent in the test room gets a reply from the agent.
5. `./hiveyard agent check openclaw` (a containment check) runs commands inside the running container and reports pass, fail or known-gap for each claim. Stage 1 is expected to report the known gaps listed under "Known gaps" and nothing else.
6. The model-access mode, the container name, the workspace path and the relay target live in one per-agent configuration file, so later stages and other runtimes reuse the same shape.

## Non-goals (stage 1)

- Restricting egress (stage 2). The agent has open internet access in stage 1.
- GBrain access. No GBrain token is mounted. A grant for this agent (`agent-openclaw`) comes with a later stage.
- Tracing to Jaeger.
- Implementing the `apikey` and `local` modes beyond the interface.
- Pi.
- Any change to the relay, to the Claude and Codex agents, to `project-smoke`, or to the main agent's milestone work.

## Anti-goals (a failure even if it technically works)

- Giving the container the owner key, a container-control socket, the host home directory, or any GBrain token.
- Calling the agent "contained" anywhere while egress is open. Every user-facing statement says what is and is not enforced.
- Depending on an unofficial or third-party component.
- Disturbing the live relay, its rooms or the main agent's evidence.

## Constraints

- Apple Container 1.3.1 on an Apple Silicon Mac. Each container is its own lightweight VM. Available hardening flags: `--read-only`, `--cap-drop`, `--user`, `--memory`, `--cpus`, `--tmpfs`, `--mount` (with `readonly`), `--network`, `--read-only-path` (experimental). A network can be created `--internal` (host-only). There is no per-host egress flag.
- The relay is private-CA TLS on `hiveyard-buzz` (host-only network), reachable on Caddy's inspected IP, port 8443. The certificate's hostname is whatever `HIVEYARD_RELAY_HOST` was at init, `localhost` by default. Published ports bind to host loopback only.
- OpenClaw's Buzz plugin needs: the relay `wss://` URL, a dedicated bot private key, the Bot role in each configured room, and possibly an operator `authTag` on closed relays. It supports group rooms only.
- Subscription login: OpenClaw's ChatGPT/Codex login uses a one-time device code and works headless. The Claude route reuses a Claude Code login on the same host and OpenClaw recommends API keys there, so it is out of scope for stage 1.
- OpenClaw's read-only-root layout needs writable `/state` (credentials, databases, locks) and a writable workspace, plus a writable cache directory or tmpfs.
- Pin the image by digest, in `versions.lock`, like the other images.

## Approaches considered

For network control (the hardest part of containment):

1. **Allow-list gateway we write.** The agent sits on an internal network and talks only to a gateway that answers DNS for allowed names and passes TLS through by hostname. Strongest, works for every model-access mode (only the allow-list changes), but the most to build. Chosen as stage 2.
2. **Host firewall rules (pf).** Needs sudo; provider IPs change constantly; brittle. Rejected.
3. **Hardened container only.** Read-only root, no capabilities, own workspace, open egress. Simple and a proven first step, but a compromised agent can send workspace data anywhere. Chosen as stage 1, explicitly labelled as not network-contained.

The owner chose 3 first, then 1.

For how the container reaches the relay (my call, below): a loopback forwarder inside the container, versus re-initializing the relay with a different hostname. Re-initializing changes the certificate and disturbs Buzz desktop and the main agent's setup, so the forwarder is chosen.

## Design

### Components

```
host (Mac)
  ~/.hiveyard/agents/openclaw/            per-agent files, mode 0700
    agent.conf                            model-access mode, names, paths (no secrets)
    workspace/                            mounted rw at /workspace
    config/openclaw.json                  generated, mounted ro at /config
  ~/.local/state/hiveyard/relay/root.crt  relay CA, mounted ro (public)
  volume hiveyard-openclaw-state          mounted rw at /state
  owner key (relay state dir)             used on the host only, to admit the bot

container hiveyard-openclaw   (image ghcr.io/openclaw/openclaw@sha256:..., pinned)
  --read-only --cap-drop ALL --user node --memory --cpus --tmpfs /tmp
  network: hiveyard-buzz (to reach Caddy) and the default network (model access)
  entrypoint wrapper: loopback forwarder 127.0.0.1:8443 -> Caddy:8443, then the Gateway
  env: NODE_EXTRA_CA_CERTS=/ca/root.crt, bot key via SecretRef file in /state
```

### The relay hostname

The relay certificate names `localhost`. Inside the container `localhost` is the container itself, so the wrapper starts a small forwarder that listens on `127.0.0.1:8443` and relays to Caddy's address on `hiveyard-buzz`. The agent is configured with `wss://localhost:8443`, which matches the certificate, and trusts the relay CA through `NODE_EXTRA_CA_CERTS`. Stage 1 supports only a relay initialized with the hostname `localhost` (this host's relay is). For any other hostname `agent add` refuses with an explanation, because a forwarder cannot make a different name resolve inside a read-only, non-root container. The forwarder is our own code (a few lines of Node, which the image already contains), not an added package.

### Setup abstraction

`./hiveyard agent add openclaw [--auth subscription|apikey|local]` writes `agent.conf` and generates the configuration. The mode selects a small module with three functions, so adding a mode adds one module and no branching elsewhere:

- `prepare`: what files or secrets the container needs.
- `login`: how the owner completes sign-in (subscription: runs the OpenClaw device-code login in the container and tells the owner the URL and code).
- `egress_hosts`: the hostnames the mode needs. Unused in stage 1 and consumed by the stage 2 gateway.

`apikey` and `local` exist as modules that print "not implemented in stage 1" and exit non-zero.

### Admission

Admission uses the official Buzz CLI that ships inside the staged desktop app, `.local/Buzz.app/Contents/Resources/bin/buzz`, which is pinned together with the app by `versions.lock`. It is non-interactive: `BUZZ_PRIVATE_KEY` and `BUZZ_RELAY_URL` come from the environment. The setup runs two commands on the host:

```
buzz channels create --name containment-lab --type stream --visibility private
buzz channels add-member --channel <uuid> --pubkey <bot public key> --role bot
```

The room is dedicated (`containment-lab`, never `project-smoke`). The bot key is generated inside the container's state volume by OpenClaw's own setup; only its public key leaves the container. Whether this relay also requires an `authTag` is unknown and is the first thing the build verifies (see "To verify").

The commands are signed with the owner's key.

### Owner key handling (decided by the owner)

The setup does the admission itself, automatically, reading `owner-key.txt` from the relay state directory. The owner decided it must narrate this first (see "Transparent setup"). The key is passed only in the environment of the single `buzz` process that needs it. It is never written into the container, its configuration, its environment file or a log, and the narration prints the key's file path and what it is used for, never its value.

`owner-key.txt` exists on the host only when the relay was initialized with `init-new`. This host's relay was. For a relay initialized from an existing owner's public key, no private key is present on the host. In that case `agent add` does not ask for the key: it prints the two commands above, with every value filled in except the key, for the owner to run themselves, then waits for the owner to confirm.

### Transparent setup (decided by the owner)

The setup runs on its own but keeps the owner in the loop. Before each action it prints a numbered line saying what it is about to do, why, and which secret or privilege is involved, then runs it, then prints the result. Nothing that creates, grants or signs happens silently. This applies to every consequential step, including:

1. Which model-access mode was chosen (`subscription`, `apikey` or `local`), whether it came from a flag or a default, and what it implies (for example "subscription: you will sign in once with a device code; tokens stay inside the container's state volume").
2. Creating the agent: its name, container name, image digest, mounts and limits, and what each mount gives it access to.
3. Using the owner key: the file path, the one `buzz` command it signs, and that it is not copied anywhere.
4. Creating the room and adding the bot: room name, the bot's public key and role.
5. Starting the container and running the login.

The narration is the same text in the setup transcript and in a log the owner can read afterwards (secrets excluded). A `--quiet` flag shortens it but never removes the lines naming a secret or a grant.

### Login

`./hiveyard agent login openclaw` runs OpenClaw's login inside the running container. For subscription mode it prints the device URL and code. The owner approves it in a browser on the Mac. The tokens are stored in the state volume. That volume is a file on the host (under `~/Library/Application Support/com.apple.container/volumes/`), readable by any process of the owner's macOS user, including the native agents, and included in Time Machine unless excluded. The narration says so, and recommends a dedicated ChatGPT account for this agent until stage 2.

### Lifecycle

The agent container is managed by `./hiveyard agent add | login | check | start | stop | status | remove`, implemented in the `hiveyard` front door and a new `agents/` directory. Existing scripts (`start.command`, `stop.command`, `checks/status.sh`, `relay.sh`) are not edited. Through the front door only:

- `./hiveyard down` also stops any agent containers, after the existing shutdown.
- `./hiveyard status` appends an agents section.
- `./hiveyard up` restarts agents that were running.
- `agent start` always recreates the container, because Caddy's address on `hiveyard-buzz` is re-read on every relay start and the forwarder's target is fixed when the container starts. State lives in the volume, so recreation is cheap. A relay restart done outside the front door needs `agent start` to be rerun, and `agent status` reports a stale target.

### Containment check

`./hiveyard agent check openclaw` runs inside the container and reports one line per claim in the project's `pass` / `fail` / `gap` format:

| Claim | Stage 1 expectation |
| --- | --- |
| Root filesystem is read-only | pass |
| Runs as a non-root user, no capabilities | pass |
| Only the declared mounts exist; host home and the owner key are not visible | pass |
| No container-control socket or binary is reachable | pass |
| Cannot write outside `/workspace`, `/state`, `/tmp` | pass |
| Cannot read another agent's GBrain token | pass (none exists) |
| Egress to arbitrary hosts is blocked | gap (stage 2) |
| Relay-stack internals (Postgres, Redis, Silo) are unreachable | gap (stage 2), because the agent shares `hiveyard-buzz` with them; they require passwords the agent does not have |
| GBrain's port is unreachable | gap (stage 2), because the default network the agent uses for model access also carries GBrain. Calls need a token the agent does not have. |
| The Mac host and local network are unreachable | gap (stage 2), through the default network's gateway |

A `gap` is reported honestly and does not fail the command. A `fail` does.

### Known gaps in stage 1

1. Open internet egress.
2. Network reachability of the relay stack's internal services, GBrain, and the Mac host and local network (not their credentials).
3. The model credential and the bot key are usable by the agent by definition; containment limits where it can send them only from stage 2.

## Decisions I made (the owner can overturn any)

1. OpenClaw before Pi, because its whole route is official.
2. A loopback forwarder inside the container, to avoid re-initializing the relay.
3. A separate test room, to avoid touching `project-smoke` and the main agent's evidence.
4. The per-agent configuration file and the three-function auth module, to keep model access abstract.
5. The bot key is generated inside the container and never written to the host.
6. `apikey` and `local` are interface only in stage 1.
7. Place new code under `agents/` (new directory) and add one `./hiveyard agent` command, leaving existing scripts alone.
8. Admission uses the Buzz CLI bundled in the staged app, not a signing tool of our own.
9. Stage 1 supports only a `localhost` relay and refuses other hostnames.
10. The containment check reports the GBrain and host-network reachability gaps too, so it never claims more than is enforced.
11. Lifecycle and recreation behaviour as described under "Lifecycle".
12. A `gap` status is added to the shared output helper and does not fail a command.
13. The narration format: numbered lines, "what, why, privilege involved", then the result, mirrored to a readable log with secrets excluded.

## To verify first in the build (risks)

1. Whether our relay admits an external bot identity with the Bot role, and whether it needs an `authTag`. If the relay refuses, stage 1 stops here and the design is revisited.
2. Whether `container run` accepts more than one `--network` and whether the second network gives the container working DNS and a default route.
3. Whether bind mounts from the host preserve usable ownership for a non-root user, and what the state volume needs for ownership.
4. Whether OpenClaw starts with a read-only root using only `/state`, `/workspace` and a tmpfs.
5. Whether the device-code login works when run as an exec into the container.
6. Whether the Node forwarder is allowed to bind `127.0.0.1:8443` as a non-root user with no capabilities (it is above 1024, so it should).

## Left to the builder

File layout under `agents/`, the exact configuration keys, the wrapper's implementation and where it lives given the four-mount limit, resource limits, how the containment check execs into the container, the image digest to pin, and the tests.


## Changes from the Fable reviews (2026-11-26)

Two reviews (feasibility and an adversarial containment review) changed the design as follows. Where this section and the text above differ, this section wins.

1. **Configuration is read-only for real.** The Gateway is started with `OPENCLAW_CONFIG_PATH=/config/openclaw.json` and `OPENCLAW_CONFIG_READONLY=1`. There is no copy into `/state` and no "seed if absent", so the agent cannot rewrite its own policy and a recreate always applies the current config.
2. **Gateway control port.** In a container OpenClaw binds its Gateway to all interfaces by default. We set `gateway.bind: loopback` with token auth, and the containment check verifies that only loopback listens.
3. **Bot key.** OpenClaw offers no non-interactive way to generate a Buzz identity and print only the public key. We generate it with a few lines of our own Node (secp256k1, private key written once to `/state/secrets/buzz.key` mode 0600, only the x-only public key printed), in a one-shot hardened container. The config references it through a file SecretRef, never as plaintext.
4. **Admission on a closed relay has three narrated privileged steps**: (a) relay membership for the bot's public key with the official `buzz-admin add-member` shipped in the relay image, run with `container exec` (this is relay-level authority, narrated as a `grant:`); (b) room creation with the owner key; (c) the Bot role in that room. No `authTag` is issued in stage 1, so the bot is not a same-owner sibling of the native Claude and Codex agents.
5. **CA mount.** `root.crt` is copied to `agents/NAME/ca/` and that directory is mounted read-only. The relay state directory (which holds the owner key and relay secrets) is never mounted.
6. **Strict configuration.** The workspace must be exactly `agents/NAME/workspace`, validated at every start. `agent.conf` is parsed, never sourced. The image comes only from `versions.lock`. `config/` and `ca/` are separate directories the container cannot write and are not inside the workspace.
7. **Check rows that tested the wrong thing are replaced.** Capabilities are checked with `CapBnd` and `NoNewPrivs` from `/proc/1/status`, not `CapEff`. Read-only and mount claims come from `/proc/self/mountinfo` and from a host-side `container inspect` compared with the run specification (read-only flag, dropped capabilities, mounts, published ports and sockets, user, networks), which is the authoritative check because an in-container probe can be misled by a compromised agent. "Host home not visible" is dropped as vacuous in a Linux guest and replaced by the mount list. "Cannot read another agent's GBrain token" is dropped.
8. **More honest known gaps.** In addition to open egress: the relay stack (including the relay's plain-HTTP port) and the default network's other occupants (GBrain, BuildKit, a Postgres container, the Mac host and local network, IPv6) are reachable; the bot's relay identity is not limited to one room, so it can message other members, including the native agents that run unrestricted; the ChatGPT token and bot key can be sent anywhere; `/state` persists across recreate, so only `remove --purge` cleans a compromised agent; the workspace is untrusted input to the host; containment is one-directional because native agents and other same-user processes can read the volume and `container exec` into the agent.
9. **Entrypoint.** `--init --entrypoint node /config/supervisor.mjs`: no shell. It validates `CADDY_IP` with `net.isIPv4`, runs the loopback forwarder in-process (staying up and dropping the client if Caddy blips), and spawns the Gateway through the image's own `docker-entrypoint.mjs`, forwarding signals and exiting with its code.
10. **Validation of container output.** The bot public key read from the container must be 64 hex characters and is shown before signing. The device-login URL host is allow-listed. Control characters are stripped from container output before display.
11. **Idempotency.** The room's UUID is stored in `agent.conf` and its creator verified. Name lookups use `--exact --include-archived`.
12. **Plugin.** Whether the image bundles `@openclaw/buzz` is checked in Task 0. If not, setup installs a version-pinned copy into the state volume, narrated, using the egress stage 1 has.

## As built (deviations from this design)

Where the code differs from the text above, the code (and this section) is what holds.

1. **Auth interface.** A mode module defines four functions, not three: `auth_prepare`, `auth_login`, `auth_egress_hosts` and `auth_login_hosts`. The last is the only host list a web address in the login output may be on; for `subscription` it is `auth.openai.com` alone (the sign-in host seen live). `auth_egress_hosts` stays a separate, unused list for stage 2.
2. **Manual admission.** "Prints the two commands and waits for the owner to confirm" was not built. When the owner key file is missing or unusable, setup stops: it says why and how to fix it and prints the commands it would have run (every value but the key; with the `buzz-admin add-member` command too when no tool was run). Running them by hand does not finish the setup, because every run checks the room and the bot's role with the owner key file on this Mac; once the file is there (mode 0600) a rerun resumes and finishes the work. A relay initialised from an existing owner's public key therefore needs the key restored on this Mac, or a relay initialised with `init-new`.
3. **Plugin.** The image does not bundle `@openclaw/buzz`, and setup does not install a pinned copy: OpenClaw downloads it from `registry.npmjs.org` into the state volume at the agent's first start, unpinned. Step 13 narrates this, and step 3 says that `versions.lock` pins only the image.
4. **Agent directory.** `agent_dir` validates its base (`HIVEYARD_PRIVATE_DIR`, default `~/.hiveyard`): absolute, no `.` or `..` part, no `,`, `=` or control character, and neither inside the checkout nor containing it, judged by file identity so that symlinks, a leading `//` and letter case cannot get round it. Every command refuses before it creates or deletes anything otherwise.
5. **Egress.** The `egress` row is always a `gap` in stage 1. A `pass` for a connection the probe reports as blocked was dropped, because nothing in stage 1 enforces egress; a connection that fails at check time while this Mac can reach the same host is reported as a `warn`.
6. **Stale probe.** The check runs the in-container probe only when the agent's installed `config/probe.mjs` has the same SHA-256 as this checkout's `agents/openclaw/probe.mjs`; otherwise the `probe` row fails and the in-container rows are not trusted. A differing `supervisor.mjs` is a `warn`.
7. **Login.** `agent login` runs OpenClaw's device-code login with `container exec` and no terminal (no `-i` or `-t`). The sign-in belongs to the agent's Gateway; while one is pending, a second login is refused and reported with exit status 4.
8. **Live results, 2026-11-26** (Apple Silicon Mac, Apple Container 1.3.1): the 13-step setup completed with exit 0 and its rerun was idempotent; the live check reported 9 pass, 0 fail, 9 gap (and 3 warn); the device-code sign-in completed with the read-only configuration; after it, the agent answered the owner in `containment-lab` with model output.
