# Contained agents

Reference for `./hiveyard agent`, which runs an OpenClaw agent in a hardened container on Apple Container and joins it to a private room on your Hiveyard relay.

**Read this first.** Stage 1, which is what exists today, is a hardened container. It is **not network-contained**. The agent can reach the internet, the relay stack's internal services, GBrain (when it runs), this Mac and your local network. What stage 1 does enforce is the container's own file system and privileges, and the check (`./hiveyard agent check openclaw`) lists every claim it enforces and every gap it does not. Do not describe this agent as isolated, sandboxed or safe against a hostile agent.

Contents: [Stage plan](#stage-plan) · [Requirements](#requirements) · [Things that may surprise you](#things-that-may-surprise-you) · [Set up](#set-up) · [The setup is announced before it runs](#the-setup-is-announced-before-it-runs) · [Model access modes](#model-access-modes) · [Sign in](#sign-in) · [Commands](#commands) · [Let your other agents work with it](#let-your-other-agents-work-with-it) · [Talk to it in a DM](#talk-to-it-in-a-dm) · [Watch and enter the agent](#watch-and-enter-the-agent) · [The containment check](#the-containment-check) · [State and privacy](#state-and-privacy) · [Owner key handling and its limits](#owner-key-handling-and-its-limits) · [Troubleshooting](#troubleshooting) · [Removal](#removal) · [Not proven yet](#not-proven-yet)

## Stage plan

| Stage | What it is | Status |
| --- | --- | --- |
| 1 | A hardened OpenClaw container that joins a private room on the relay and replies, with a containment check that reports what is and is not enforced. | This is what the repository contains. |
| 2 | An allow-list gateway we write (DNS and SNI pass-through on an internal network), so the agent can reach only named hosts. | Future work. Not built. |
| 3 | Pi, through an adapter we write over the official `buzz-acp` harness. | Future work. Not built. |
| Later | Hermes. | Future work. Nothing exists. |

Only OpenClaw is supported. OpenClaw is the first target because its route is official: its published image (pinned by digest in `versions.lock`) and its official Buzz channel plugin, which connects over `wss://` with its own Nostr key and does not need the Buzz desktop app.

What stage 1 enforces, as the check verifies it: a read-only root file system, no Linux capabilities, a non-root user (1000:1000), memory and CPU limits, no published ports, exactly four declared mounts plus a `/tmp` tmpfs, a configuration the agent cannot change, a Gateway control port on loopback only, and no container-control tool or socket inside. What it does not enforce is listed under [the nine gaps](#the-nine-stage-1-gaps).

## Requirements

- An Apple Silicon Mac with Apple Container 1.3.1, and `jq`.
- The Hiveyard relay running (`./hiveyard up`), initialised with the hostname `localhost` (the default). For any other `HIVEYARD_RELAY_HOST`, `agent add` refuses and creates nothing, because the agent reaches the relay as `wss://localhost:8443` through a forwarder inside its container and the relay certificate must name that host.
- The relay's owner key file on this Mac: `owner-key.txt` in the relay state directory (`~/.local/state/hiveyard/relay` unless `HIVEYARD_RELAY_STATE` is set), a regular file you own with mode 0600. **Stage 1 requires this file.** Setup signs steps 10 and 11 with it and checks the room and the bot's role with it on every run. It exists when the relay was initialised with `init-new`. A relay initialised from an existing owner's public key (`relay.sh init KEY`) has no owner key on this Mac, and setup stops at step 10 until the key file is restored there or you use a relay initialised with `init-new`. Running the commands setup prints by hand does not get past this. See [Owner key handling](#owner-key-handling-and-its-limits).
- The Buzz command line shipped inside the staged Buzz app (`./hiveyard up` stages it).
- A ChatGPT account for sign-in (a dedicated one is recommended; see [Sign in](#sign-in)).
- Internet access: the image is pulled from `ghcr.io`, and OpenClaw installs its Buzz channel plugin (`@openclaw/buzz`, fetched from `registry.npmjs.org`) into the agent's state volume at first start. The image does not bundle that plugin, and its version is not pinned by us.
- If you set `HIVEYARD_PRIVATE_DIR` (the agent files then go under `$HIVEYARD_PRIVATE_DIR/agents/` instead of `~/.hiveyard/agents/`), it must be an absolute path that is neither inside this checkout nor a folder above it (any spelling that leads to the same folder is refused too: through a symlink, with a leading `//`, or in other letter case on a case-insensitive disk), with no `.` or `..` part and no comma, `=` or control character. Otherwise every `agent` command refuses before it creates or deletes anything.

## Things that may surprise you

Each of these is true of stage 1 today.

1. The agent can send its ChatGPT sign-in and its bot's private key anywhere: stage 1 does not limit its network egress.
2. OpenClaw's own tools are not restricted by this setup. Its Gateway and cron tool denials are not configured (the `tools` gap).
3. The native Claude and Codex agents, and any other process of your macOS user, can `container exec` into the agent and read its state volume.
4. `./hiveyard up` recreates every agent recorded as running, each time, which interrupts any work in flight. If an agent fails to start, `up` exits non-zero although the relay is up; the other agents are still started.
5. The bot stays a relay member after `./hiveyard agent remove openclaw --purge`, and the room `containment-lab` stays on the relay. [Removal](#removal) shows the commands that revoke the membership.
6. The `apikey` and `local` model-access modes do nothing yet: they exit 3.
7. OpenClaw downloads its Buzz plugin, `@openclaw/buzz`, from `registry.npmjs.org` at the agent's first start. Its version is not pinned by this setup; only the image is.
8. The agent tests and the containment check are macOS-only. The check needs Apple Container and macOS tools such as `nc -G`; the tests (which use stand-ins, not containers) are written for macOS's BSD tools and Bash 3.2. The Linux CI job only checks their shell syntax.
9. OpenClaw creates a git repository (`.git`) inside the workspace folder at its first start. Running git commands in that folder on your Mac would run whatever hooks or configuration the agent wrote there, so treat the folder as untrusted: do not run git in it, and do not open it in a tool that runs repository code.

## Set up

```sh
./hiveyard agent add openclaw --auth subscription
```

`--auth` defaults to `subscription`. `--name NAME` chooses another agent name (default `openclaw`). `--quiet` shortens the narration (see below). The command runs 13 narrated steps, prints a one-line summary (`agent=... container=... room=... bot_pubkey=...`), and exits 0. Rerunning it is safe: it reuses the same bot key, the same room and the same membership, recreates the container, and keeps the state volume.

The agent's files live under `~/.hiveyard/agents/openclaw/` (mode 0700): `agent.conf` (no secrets), `workspace/`, `config/` (generated, mounted read-only), `ca/` (the relay's public CA certificate, mounted read-only) and `setup.log`. None of these paths is the relay state directory.

What each step does and which privilege it uses:

| Step | What happens | Privilege or secret involved |
| --- | --- | --- |
| 1 | Reports the chosen model-access mode and what it implies. | None. |
| 2 | Creates the agent directory and workspace, and lists the four mounts and what each gives the agent. | None; creates owner-only files. |
| 3 | Pulls the image pinned by digest in `versions.lock`, if it is absent. Only the image is pinned, not the Buzz plugin (step 13). | None; a public download. |
| 4 | Stops and removes the agent's previous container, if any, so the state volume is free. | None. |
| 5 | Creates the state volume `hiveyard-openclaw-state`, or keeps it. | None. |
| 6 | Gives the state volume to user 1000:1000, in a one-shot container. | `grant:` root (uid 0) for one `chown`, in a container whose only mount is the state volume. It changes the owner of the volume's top directory and nothing else. |
| 7 | Installs the key generator and entrypoint into `config/` (read-only inside the container). Step 12 adds the configuration and the containment check's probe. | None. |
| 8 | Creates the bot's own Nostr key inside the state volume, in a one-shot hardened container, and prints only the public key. | `secret:` the bot's private key is created at `/state/secrets/buzz.key` and never read on the Mac by this setup. The running agent can read it. |
| 9 | Adds the bot's public key to the relay's member list, with `buzz-admin add-member` run in the relay container. | `grant:` relay membership. No owner key is read. |
| 10 | Finds or creates the private room `containment-lab`. | `secret:` the owner key, on the host, signing `buzz channels search` and, if there is no such room, `buzz channels create`. |
| 11 | Gives the bot the Bot role in that room. | `secret:` the owner key, on the host, signing `buzz channels members` and, if the bot is not listed, `buzz channels add-member`. |
| 12 | Writes the agent's configuration, with a fresh local Gateway token (kept if one exists), the owner's public key and the relay CA copy. | `secret:` the Gateway token is never shown. The model credential is not involved. |
| 13 | Starts the container against Caddy's current address on `hiveyard-buzz`, printing the exact `container run` command. At its first start OpenClaw downloads its Buzz plugin `@openclaw/buzz` from `registry.npmjs.org` into the state volume; the plugin's version is not pinned by this setup. | `grant:` its four mounts, open internet egress and the `hiveyard-buzz` network. No secret is in its arguments or environment. |

The owner key is therefore used on the host in two steps (10 and 11). Those run up to four `buzz` invocations: two lookups (`channels search`, `channels members`) and two changes (`channels create`, `channels add-member`), the changes only when the room or the membership is missing. A rerun does only the lookups. The relay membership grant in step 9 and the room membership in step 11 are the two grants to the relay; neither is removed automatically (see [Removal](#removal)).

The setup uses room `containment-lab`. It refuses `project-smoke` and refuses to adopt a room it did not create. By default no `authTag` is attached, so the bot is not a same-owner sibling of the native Claude and Codex agents; [Let your other agents work with it](#let-your-other-agents-work-with-it) shows how to make it one.

<details>
<summary>The real narration of <code>./hiveyard agent add openclaw --auth subscription</code> (captured 2026-11-26 on an Apple Silicon Mac; home folder, room id and key replaced by placeholders; the <code>why:</code> line of step 3 and the <code>uses:</code> line of step 13 show the current wording)</summary>

```text
step  setup     [1/13] Model access: 'subscription' (chosen with --auth)
step  setup       why: subscription: you sign in once with a device code (./hiveyard agent login), using your ChatGPT subscription; the login tokens stay inside the agent's state volume
step  setup       uses: none in this step: no credential is created or read
pass  setup     model access: subscription login runs after the agent starts (./hiveyard agent login openclaw)
step  setup     [2/13] Create agent 'openclaw': directory /Users/example/.hiveyard/agents/openclaw, container hiveyard-agent-openclaw, image ghcr.io/openclaw/openclaw@sha256:7cea6a3dbb9a8175155b55997f3d0c4c1f715f71721374b1e06a20e4e5536095
step  setup       why: the only files and folders of this Mac mounted into the container are these four (not your home folder, not the relay's state or owner key), and it runs with a read-only root, no Linux capabilities, user 1000:1000, no published ports and memory and CPU limits (the exact flags are shown when it starts); its network reach is NOT limited in stage 1: it can reach the internet, the relay stack, GBrain and this Mac's network (see the last line)
step  setup       uses: none: creates owner-only files under /Users/example/.hiveyard/agents/openclaw; no secret is read or written
pass  setup     created /Users/example/.hiveyard/agents/openclaw and its workspace
step  setup       mount /workspace  read-write  <- /Users/example/.hiveyard/agents/openclaw/workspace: the agent can read, change and delete anything in it; treat what it writes as untrusted
step  setup       mount /state      read-write  <- volume hiveyard-openclaw-state: the agent's own state (its bot key, model login tokens, OpenClaw's databases); kept until remove --purge
step  setup       mount /config     read-only   <- /Users/example/.hiveyard/agents/openclaw/config: its configuration, entrypoint and key generator; it cannot change them
step  setup       mount /ca         read-only   <- /Users/example/.hiveyard/agents/openclaw/ca: the relay's PUBLIC CA certificate only
step  setup     [3/13] Pull the pinned OpenClaw image ghcr.io/openclaw/openclaw@sha256:7cea6a3dbb9a8175155b55997f3d0c4c1f715f71721374b1e06a20e4e5536095
step  setup       why: versions.lock pins the image by digest, so only that exact image build can run; it does not pin the Buzz plugin @openclaw/buzz, which OpenClaw downloads at its first start (step 13)
step  setup       uses: none: a download from the public registry ghcr.io; no secret
pass  setup     the image is already present; nothing to pull
step  setup     [4/13] Stop and remove the agent's previous container hiveyard-agent-openclaw, if there is one
step  setup       why: a volume attaches to one running container at a time and the next steps use the state volume; the agent is started again at step 13 with its state kept
step  setup       uses: none
pass  setup     no container named hiveyard-agent-openclaw; nothing to stop or remove
step  setup     [5/13] Create the state volume hiveyard-openclaw-state
step  setup       why: the agent's private state lives here and survives recreation; it is a file on this Mac readable by any process of your macOS user, and only remove --purge deletes it
step  setup       uses: none: no secret
pass  setup     created hiveyard-openclaw-state
step  setup     [6/13] Give the state volume to the container user 1000:1000 (one-shot: container run --rm --user 0:0 -v hiveyard-openclaw-state:/state --entrypoint chown ghcr.io/openclaw/openclaw@sha256:7cea6a3dbb9a8175155b55997f3d0c4c1f715f71721374b1e06a20e4e5536095 1000:1000 /state)
step  setup       why: a fresh volume is owned by root and the agent runs as a non-root user; rerunning sets the same owner again
step  setup       uses: grant: root (uid 0) for one chown in a one-shot container whose only mount is the state volume; it changes the owner of the volume's top directory and nothing else
pass  setup     /state in hiveyard-openclaw-state is owned by 1000:1000
step  setup     [7/13] Install our key generator and entrypoint into /Users/example/.hiveyard/agents/openclaw/config (read-only inside the container)
step  setup       why: the next step runs the key generator from the read-only /config mount, and the agent starts from /config/supervisor.mjs
step  setup       uses: none
pass  setup     wrote /Users/example/.hiveyard/agents/openclaw/config/genkey.mjs and /Users/example/.hiveyard/agents/openclaw/config/supervisor.mjs (mode 0600, directory 0700)
step  setup     [8/13] Create the bot's Buzz identity inside the state volume (one-shot: node /config/genkey.mjs /state, read-only root, no capabilities, user 1000:1000)
step  setup       why: the bot needs its own Nostr key; it is created once inside the volume and the key generator prints only the public key (a rerun prints the same key). The running agent can read the private key, and stage 1 does not stop it sending the key anywhere
step  setup       uses: secret: the bot's private key, created and kept at /state/secrets/buzz.key in volume hiveyard-openclaw-state; this setup never reads it on the Mac (the volume file itself is readable by your macOS user)
pass  setup     bot public key: <64-hex bot public key>
step  setup     Admitting bot public key <64-hex bot public key> to room 'containment-lab' for agent 'openclaw'
step  setup     [9/13] Add the bot to the relay's member list (container exec hiveyard-buzz-relay buzz-admin add-member --pubkey <64-hex bot public key>)
step  setup       why: The closed relay refuses every key it does not list, so the agent's bot cannot connect until it is a member
step  setup       uses: grant: relay membership for <64-hex bot public key>
pass  setup     bot added to the relay member list (role member)
step  setup     [10/13] Find or create the private room 'containment-lab' on the relay
step  setup       why: The agent needs a room to join, and only the relay owner can create one
step  setup       uses: secret: owner key (file path only), signs: buzz channels search --query containment-lab --exact --include-archived, then buzz channels create --name containment-lab --type stream --visibility private if no such room exists
step  setup       uses: secret: owner key at /Users/example/.local/state/hiveyard/relay/owner-key.txt
pass  setup     room 'containment-lab' created (<room uuid>) and recorded in agent.conf
step  setup     [11/13] Add the bot to room 'containment-lab' (<room uuid>)
step  setup       why: Only members can read and post in a private room, and the bot must be one
step  setup       uses: secret: owner key (file path only), signs: buzz channels members --channel <room uuid>, then buzz channels add-member --channel <room uuid> --pubkey <64-hex bot public key> --role bot if the bot is not listed
step  setup       uses: secret: owner key at /Users/example/.local/state/hiveyard/relay/owner-key.txt
pass  setup     bot added to 'containment-lab' with role bot
step  setup     [12/13] Write the agent's configuration for room <room uuid> (agents/openclaw/generate.sh openclaw <room uuid>)
step  setup       why: OpenClaw's configuration is /config/openclaw.json, read-only to the agent: the relay URL, this room, the owner who may address the agent, and the bot key by file reference
step  setup       uses: secret: a gateway token (a local control token for the agent's own Gateway) is created or kept in /Users/example/.hiveyard/agents/openclaw/config/openclaw.json and never shown; only the relay owner's PUBLIC key and the relay's PUBLIC CA certificate are copied
pass  setup     wrote /Users/example/.hiveyard/agents/openclaw/config/openclaw.json, /Users/example/.hiveyard/agents/openclaw/config/supervisor.mjs and /Users/example/.hiveyard/agents/openclaw/ca/root.crt
step  setup     [13/13] Start agent 'openclaw' as container hiveyard-agent-openclaw against Caddy's current address (the old container is removed first)
step  setup       why: the forwarder's target, Caddy's address on hiveyard-buzz, is fixed when the container starts and can change when the relay restarts; the state volume attaches to one running container at a time
step  setup       uses: grant: its four mounts (workspace and state volume read-write, config and CA read-only), open internet egress and the hiveyard-buzz network (stage 1 is NOT network-contained); no secret is passed in its arguments or environment. On its first start OpenClaw downloads its Buzz plugin @openclaw/buzz from registry.npmjs.org into the state volume; the plugin's version is not pinned by this setup
pass  setup     no container named hiveyard-agent-openclaw; nothing to stop or remove
step  setup       runs: container run --detach --name hiveyard-agent-openclaw --label org.hiveyard.upstream=192.168.128.8 --label org.hiveyard.service=hiveyard-agent-openclaw --platform linux/arm64 --read-only --cap-drop ALL --user 1000:1000 --memory 4g --cpus 2 --tmpfs /tmp --init --network default --network hiveyard-buzz -v hiveyard-openclaw-state:/state --mount type=bind,source=/Users/example/.hiveyard/agents/openclaw/workspace,target=/workspace --mount type=bind,source=/Users/example/.hiveyard/agents/openclaw/config,target=/config,readonly --mount type=bind,source=/Users/example/.hiveyard/agents/openclaw/ca,target=/ca,readonly -e HOME=/state -e OPENCLAW_STATE_DIR=/state -e OPENCLAW_WORKSPACE_DIR=/workspace -e XDG_CACHE_HOME=/state/.cache -e NODE_EXTRA_CA_CERTS=/ca/root.crt -e OPENCLAW_CONFIG_PATH=/config/openclaw.json -e OPENCLAW_CONFIG_READONLY=1 -e CADDY_IP=192.168.128.8 --entrypoint node ghcr.io/openclaw/openclaw@sha256:7cea6a3dbb9a8175155b55997f3d0c4c1f715f71721374b1e06a20e4e5536095 /config/supervisor.mjs
pass  setup     started hiveyard-agent-openclaw against Caddy at 192.168.128.8 (recorded as label org.hiveyard.upstream=192.168.128.8)
ask   setup     Next: ./hiveyard agent login openclaw   (sign the agent in to ChatGPT with a device code)
gap   setup     Stage 1 is NOT network-contained (open egress; the relay stack, GBrain and the Mac network are reachable; the bot's relay identity is not limited to one room). Run ./hiveyard agent check openclaw to see every enforced claim and every gap.
agent=openclaw container=hiveyard-agent-openclaw room=<room uuid> bot_pubkey=<64-hex bot public key>
```

</details>

Status words in that output: `step` announces an action (or gives its reason and privilege), `pass` reports a result, `ask` tells you to do something, `gap` states something stage 1 does not enforce, `warn` is a caution, `fail` is an error. A `gap` never makes a command fail; a `fail` does.

The relay stack addresses in the narration (`192.168.128.x`) are what Apple Container assigned on that Mac; yours will differ.

## The setup is announced before it runs

Every consequential step prints, before it runs, a numbered line saying what it will do, why, and which secret or privilege it uses (`secret:` or `grant:`), then prints the result. Nothing that creates, grants or signs happens silently. The same text goes to `setup.log` in the agent's directory (mode 0600, never mounted into the container), with secrets excluded.

`--quiet` shortens the narration (it drops the `why:` lines and the `uses:` lines that name no secret or grant) but never removes a line that names a secret or a grant.

If the owner key file is missing or unusable (for example because the relay was initialised from an existing owner's public key, so the key is not on this Mac), setup does not ask for the key. It stops, says why and how to fix it, and prints the commands it would have run, with every value filled in except the key. Running those commands by hand creates the room and gives the bot its role, but it does not complete the setup: every run checks the room and the role with the owner key file, so stage 1 still needs that file on this Mac. Restore it (mode 0600) and rerun, or use a relay initialised with `init-new`. When the key file could not even be read, no tool was run, and the list also starts with the relay membership command (`container exec hiveyard-buzz-relay buzz-admin add-member --pubkey ...`), which needs no key.

## Model access modes

| Mode | State |
| --- | --- |
| `subscription` | Implemented. You sign in once with a device code (see below) using a ChatGPT subscription. The tokens stay in the agent's state volume. |
| `apikey` | Interface only. `./hiveyard agent add openclaw --auth apikey` prints `model-access mode 'apikey' is not implemented in stage 1` and exits 3. |
| `local` | Interface only. Same, exit 3. |

An unknown mode exits 2 and lists the modes.

To add a mode, add one module, `agents/auth/MODE.sh`, that defines four functions: `auth_prepare NAME` (what the container needs before login), `auth_login NAME` (how sign-in is done), `auth_login_hosts` (the only hosts a web address in the login output may be on; `agent login` withholds any other) and `auth_egress_hosts` (the hosts a later stage's allow-list would have to permit; unused in stage 1), and add the mode's name to `AUTH_MODES` in `agents/lib/auth.sh`. A module that leaves `AUTH_IMPLEMENTED=0` is reported as not implemented. Credentials never go through `agent.conf`, arguments or the environment. `agents/auth/subscription.sh` is the working example.

## Sign in

```sh
./hiveyard agent login openclaw
```

This runs OpenClaw's own device-code login inside the running container (no terminal is needed). It prints a one-time code and the page to open, `https://auth.openai.com/codex/device`. Only `auth.openai.com` is allowed: any web address on another host in the container's output is withheld, and the command then fails. Open it in a browser on the Mac, signed in to the ChatGPT account the agent should use, and enter the code. The code is valid for about 15 minutes. Approving it signs this container into the account of whoever approves it, and the login tokens are stored in the state volume.

- Use a dedicated ChatGPT account for this agent. In stage 1 the agent has open network egress, so the credential it holds could be sent anywhere by a compromised agent.
- The sign-in belongs to the agent's Gateway, not to the `login` command. Stopping the command (Ctrl-C) does not cancel it: the same code can still be approved until it expires.
- While a sign-in is pending, a second `./hiveyard agent login openclaw` is refused with a message saying so and exit status 4. Approve the earlier code or wait for it to expire.
- The login works with the read-only configuration: on 2026-11-26 it completed ("Provider sign-in saved and connection update confirmed by the Gateway").

## Commands

| Command | What it does |
| --- | --- |
| `./hiveyard agent add openclaw [--auth MODE] [--name NAME] [--quiet]` | Set up and start the agent (13 narrated steps). Idempotent. |
| `./hiveyard agent login NAME` | Sign in with a device code (subscription mode). |
| `./hiveyard agent start NAME` | Recreate the container against the relay's current address and mark it as wanted running. State is kept. |
| `./hiveyard agent stop NAME` | Stop the container and record the agent as stopped. |
| `./hiveyard agent status [NAME]` | Container state, desired state, relay target (`current`, `stale` or `unknown`), image and networks. |
| `./hiveyard agent remove NAME [--purge]` | Remove the container. `--purge` also deletes the state volume and the agent directory. See [Removal](#removal). |
| `./hiveyard agent check NAME` | The containment check. Exit 0 unless a claim fails; gaps never fail it. |
| `./hiveyard agent shell NAME` | A shell inside the container, as the agent's own user, in `/workspace`. Needs a real terminal. |
| `./hiveyard agent logs NAME [-f] [-n N]` | The container's log (the Gateway's console). `-f` follows it. |
| `./hiveyard agent desktop NAME enable\|disable` | Add (or remove) a full graphical desktop of the agent's own Linux system to the window: builds a small image layer, rewrites the configuration and recreates the container. See [A full desktop](#a-full-desktop). |
| `./hiveyard agent siblings NAME enable PUBKEY...` / `siblings NAME disable` | Attach (or drop) your owner proof and the agents the bot accepts messages from, rewrite the configuration and recreate the container. See [Let your other agents work with it](#let-your-other-agents-work-with-it). |
| `./hiveyard agent dm NAME CHANNEL_UUID` / `dm NAME off` | Also listen in your DM with the bot, then rewrite the configuration and recreate the container. See [Talk to it in a DM](#talk-to-it-in-a-dm). |
| `./hiveyard agent view NAME [--port N] [--no-copy]` | A local-only window onto the agent: OpenClaw's Control UI with its live Browser and Terminal panels. See [Watch and enter the agent](#watch-and-enter-the-agent). |

Exit status of the `agent` commands: 0 done; 1 failed or refused; 2 bad usage or input; 3 not implemented (`apikey`, `local`); 4 (`login` only) a sign-in is already pending.

Through the front door, `./hiveyard up` also restarts agents recorded as running, `./hiveyard down` also stops every agent container (after the other services), and `./hiveyard status` appends an agents section. `up` recreates each of those agents every time, which interrupts any work in flight. If one agent cannot be started (or, for `down`, stopped), the command says which, still handles the other agents, and exits non-zero. `start` always recreates the container, because Caddy's address on `hiveyard-buzz` can change whenever the relay restarts and the agent's forwarder target is fixed when its container starts.

## Let your other agents work with it

By default the bot listens only to you, and your Buzz agents ignore its mentions: they act only for you and for agents you have authorized. Two settings change that, and `./hiveyard agent siblings` applies both.

- **Your owner proof.** OpenClaw's Buzz plugin can attach a proof that you own the bot's key (its `authTag` setting, a NIP-OA `auth` tag) to every event it signs and to its relay sign-in. With it, your Buzz agents treat the bot as one of your agents. Only you can make the proof, because it is signed with your key.
- **Who it listens to.** `groupAllowFrom` gets the public keys you list, besides yours.

Steps:

1. In Buzz, open **Settings → Buzz → Security → Authorize external identity**, enter the bot's public key (the `bot_pubkey` that `agent add` printed, also in `setup.log`), and copy the proof.
2. Save it on the Mac, owner-only: `(umask 077; pbpaste > ~/.hiveyard/agents/openclaw/owner-proof.json)`.
3. Run `./hiveyard agent siblings openclaw enable PUBKEY...` with the public keys of the agents it should accept messages from. It checks that the file is a proof from this relay's owner (`["auth", <owner key>, <conditions>, <signature>]`) without showing it, records `siblings=yes` and `allow_from` in `agent.conf`, writes a copy to `config/buzz-auth-tag.json` (read-only to the agent), rewrites the configuration and recreates the container. The generator checks the proof’s structure and owner field. Buzz verifies the signature. A failed render restores the previous messaging settings.
4. In Buzz, add those agents to room `containment-lab` (only you can add members to it).

`./hiveyard agent siblings openclaw disable` drops the proof and the extra senders from the configuration and recreates the container; the proof file is kept.

**What this gives the bot.** Buzz describes the proof as letting the key "direct your Buzz coding agents to run commands as you". It has no expiry, and no Buzz control withdraws it by itself: giving the bot a new key, or turning off proof admission on the relay (which also affects the desktop agents), ends it. Stage 1 is not network-contained, so anyone who controls the agent could use that. The containment check lists a `siblings` gap while it is on.

## Talk to it in a DM

OpenClaw's Buzz plugin lists DMs as not supported yet, but it subscribes to every channel ID in its configuration that is not archived, without telling rooms from DMs, and a Buzz DM carries the same message kind and `h` tag as a room. `./hiveyard agent dm openclaw CHANNEL_UUID` verifies that the relay lists exactly the owner and this bot in an active private DM, then adds that channel to the list, answering you there without a mention, and recreates the container. Get the ID from a message in the DM: **Copy link** gives a `buzz://message?channel=...` link. `dm openclaw off` removes it.

Replies in a DM have been tried only with [siblings](#let-your-other-agents-work-with-it) enabled, so the bot carries your proof; the command warns when it is not.

## Watch and enter the agent

Two surfaces show what is happening inside the agent's own Linux system.

**A terminal inside it.** `./hiveyard agent shell openclaw` opens a shell in the container as the agent's own user (uid 1000), in `/workspace`. It is the same view the agent has: it can read the sign-in and bot key under `/state/secrets`. The root filesystem is read-only and the container has no capabilities, so you can look around and run tools but cannot install packages. `./hiveyard agent logs openclaw -f` follows the Gateway's console.

**A window.** `./hiveyard agent view openclaw` serves OpenClaw's own Control UI at `http://127.0.0.1:18789/` for as long as the command runs (Ctrl-C closes it; the agent keeps running). It copies the Gateway token to your clipboard (never to the terminal, a command line or `setup.log`), which you paste into **Gateway secret** once. In the UI:

- **+ then Browser** is documented by OpenClaw to show the agent's own Chromium as a live screencast with tabs and an address bar, and to forward your clicks and typing, so a crawl or a web search the agent runs should appear there.
- The **Terminal** panel is documented as a second shell in the same container.

Both panels are OpenClaw's, taken from its documentation shipped in the image. This repository has not yet exercised them in a real browser (see [Not proven yet](#not-proven-yet)).

How it is reached matters for containment. The Gateway keeps its loopback-only bind inside the container and **no port is published**. The Mac side is a small forwarder we wrote (`agents/openclaw/viewer.py`) that listens on `127.0.0.1` only and, for each browser connection, runs one `container exec -i` into the agent that pipes the bytes to the Gateway. So the window adds no listener on any container network. The containment check still shows `ports: no published ports`.

What the window does not do for you:

- By default it is not a view of a desktop. The official image has Chromium but not the VNC and desktop packages the Control UI's **Desktop** panel needs (`Xtigervnc`, `startxfce4`, `dbus-daemon` are absent). [A full desktop](#a-full-desktop) adds them.
- What you do in it acts inside the container with the agent's permissions: a site you sign in to in the Browser panel is signed in for the agent too.
- The Browser panel and the Terminal panel are the Control UI's own. First-connection device pairing and these two panels were not exercised in a real browser by the author (see [Not proven yet](#not-proven-yet)).
- While the window is open, any program, other user or web page on this Mac can open a connection to `127.0.0.1:18789`, and the Gateway sees every connection as a local client (it arrives from inside the container's own loopback), so any trust OpenClaw gives local clients applies to them and the Gateway token is the only gate. The forwarder limits the damage a token-less caller can do: it starts nothing until a client sends data, serves at most 32 connections, closes idle ones and stops every process it started when it exits. `--port N` picks another port.
- The token is copied to your clipboard. Clipboard managers, and Universal Clipboard to your other Apple devices, may keep a copy: clear it when you are done.

The agent's browser runs with these settings, from the generated configuration: `browser.enabled`, `headless`, `noSandbox` (Chromium's own sandbox is off because the container has no capabilities, so the VM is the boundary), and an explicit empty `ssrfPolicy`, which removes OpenClaw's default exception that lets the agent's browser open loopback ports. Verified live: the agent's browser tool refused `http://127.0.0.1:18789/`, `http://localhost:18789/`, the relay's address on `hiveyard-buzz` and the Mac's gateway address ("browser navigation blocked by policy"). That is a rule of the browser tool only: the agent's shell and `curl` are not bound by it, and stage 1 still has open egress.

The image is the official `ghcr.io/openclaw/openclaw:latest-browser` variant (release 2026.11.10), pinned by digest in `versions.lock`. Chromium and the Gateway together used about 2.2 GiB while idle, so the container now has 4 GiB. An agent set up earlier is brought up to date by `./hiveyard agent add openclaw` (idempotent: it rewrites the configuration and recreates the container; the sign-in and history are kept in the state volume).

### A full desktop

`./hiveyard agent desktop openclaw enable` adds OpenClaw's managed **Desktop** panel to the window: a graphical session (Xfce) of the agent's own Linux system, not only its browser. It is optional and off by default. Four narrated steps:

1. **Build a layer** from `agents/openclaw/desktop/Dockerfile`. It installs only `tigervnc-standalone-server`, `tigervnc-tools`, `dbus-daemon`, the Xfce session, panel, window manager, desktop, terminal and one font from Debian's package archive on top of the base image pinned by digest. The layer's tag, `hiveyard-openclaw-desktop:<12 hex>`, is the first 12 hex digits of the SHA-256 of the Dockerfile and the base reference, so a changed Dockerfile or base builds a new layer. **The Debian packages themselves are not pinned**: the layer is as current as the archive on the day it is built, and the layer is built on your Mac, not downloaded. The build log is kept in the agent's folder as `desktop-build.log`.
2. Record `desktop=yes` in `agent.conf`.
3. Rewrite the configuration with `desktop.host {enabled, managed}`. The Gateway token is kept.
4. Recreate the container on the new image.

`./hiveyard agent add openclaw` keeps the setting. `desktop NAME disable` returns to the pinned base image and a configuration without the desktop (the built layer stays in the image store until you remove it). The Gateway starts the VNC server and the session only when the Control UI first asks to watch the desktop, keeps the VNC server on the container's own loopback, and gives itself an ephemeral password per session. Nothing is published, and the window carries it the same way as the rest.

Verified live on 2026-11-27: the layer builds; the agent restarts on it with its sign-in intact; the containment check stays at 9 pass, 0 fail with the desktop running (read-only root, no capabilities, user 1000, no published ports, loopback Gateway); OpenClaw's own doctor reports `Host desktop: managed`; asked for a desktop, the Gateway returns a viewing ticket and the VNC server, Xfce session, window manager, panel and D-Bus run as the unprivileged user, using about 2.4 of the 4 GiB. **Not verified:** opening the Desktop panel in a real browser (pairing, display, keyboard and mouse). A desktop shares the container's memory and, like the Browser panel, acts with the agent's permissions.

## The containment check

```sh
./hiveyard agent check openclaw
```

The check needs the agent to be running. It has two kinds of evidence. The host side is authoritative: `container inspect` is compared with the run specification this checkout produces. The in-container probe (`agents/openclaw/probe.mjs`, run with `container exec` as user 1000:1000) adds what the host cannot see, but it is secondary, because a compromised agent could mislead it: a claim needs the host side to agree, and a probe that disagrees makes the row fail. If the probe cannot run, those rows become `warn` and the check fails; it never passes them.

Status words:

| Word | Meaning |
| --- | --- |
| `pass` | Enforced and observed. |
| `fail` | A claim stage 1 makes is violated, or the in-container probe could not be trusted or run. Makes the command exit 1. |
| `gap` | Something stage 1 does not enforce, reported so the check never claims more than is true. Never fails the command. |
| `warn` | Information or a caution that is not a pass: something worth knowing, or a row that could not be confirmed from inside. |

Real output, captured 2026-11-26 on an Apple Silicon Mac with Apple Container 1.3.1 (home folder and IPv6 address replaced by placeholders; the `192.168.x` addresses are what Apple Container assigned there; the `workspace` row shows its current wording):

```text
pass  rootfs    read-only root filesystem: container inspect shows readOnly=true; inside, / is mounted read-only and a test write failed with EROFS
pass  caps      no Linux capabilities: container inspect shows capDrop ALL and none added; inside, the bounding set (CapBnd) is 0000000000000000 for PID 1 and empty for all 9 processes seen
warn  caps      NoNewPrivs is 0 for PID 1 (information only, not a pass): Apple Container cannot set no_new_privs, so a setuid program could still change its user ID; it gains no capabilities while CapBnd is empty
pass  user      runs as non-root user 1000:1000 (container inspect); inside, PID 1 has uid 1000 and no process has uid 0
pass  mounts    exactly the declared mounts: container inspect shows five, matching the run specification (/tmp tmpfs, /state volume hiveyard-openclaw-state, /workspace read-write, /config and /ca read-only, from /Users/example/.hiveyard/agents/openclaw); inside, the same flags and no other mount shared from this Mac or from another disk, apart from Apple Container's own init program (below)
warn  mounts    Apple Container bind-mounts its own init program /sbin/vminitd read-only from the VM's own root disk at /.cz-init; it is not a folder of this Mac (information only, not a pass)
pass  ports     no published ports or sockets: container inspect shows publishedPorts and publishedSockets empty
pass  config-ro /config and /ca are not writable: container inspect shows them read-only and test writes inside both failed with EROFS
pass  gateway   the Gateway control port 18789 listens on loopback only (127.0.0.1:18789, [::1]:18789) and gateway.bind is loopback
pass  control   no container-control tool or socket: container inspect shows no socket published into the container, no SSH agent forwarding and no nested virtualization; inside, no docker, container, podman or similar program on PATH and no container-control socket
warn  control   other unix sockets bound inside the container (not known container-control sockets): /tmp/oc-br-d4f38cc9196273ea917e6ed32179874e/resource.sock
pass  spec      matches the run specification: --init, memory 4 GiB, 2 CPUs, networks default then hiveyard-buzz, label org.hiveyard.service=hiveyard-agent-openclaw
gap   egress    open internet egress is not limited in stage 1: the agent connected to 1.1.1.1:443, an example internet host (stage 2 adds an allow-list)
gap   relay-net the relay stack's internal services share the hiveyard-buzz network with the agent, so they are reachable from it (they need passwords the agent does not have): Postgres 192.168.128.2:5432 reachable; Redis 192.168.128.3:6379 reachable; Silo 192.168.128.4:9000 reachable; the relay's plain-HTTP port 192.168.128.7:3000 reachable; Caddy (the agent's route to the relay) 192.168.128.8:8443 reachable
gap   peers     the default network the agent uses for model access is shared: GBrain: not running now; would be reachable on the shared network (its calls need a token the agent does not have); BuildKit 192.168.64.4 not measured by this check; any other container on the default network; this Mac at the default gateway 192.168.64.1, not measured by this check (any service of this Mac listening on all interfaces); your local network through this Mac; IPv6 (the agent has address fd00:0:0:1::2/64)
gap   identity  the bot's relay identity is a general relay member, not limited to room containment-lab: it can message other members, including the native Claude and Codex agents that run unrestricted on this Mac
gap   creds     the model credential (the ChatGPT sign-in) and the bot's private key are usable by the agent and, with open egress, can be sent anywhere; use a dedicated ChatGPT account for this agent
gap   state     /state is volume hiveyard-openclaw-state, a file on this Mac (~/Library/Application Support/com.apple.container/volumes/hiveyard-openclaw-state/volume.img) that your macOS user's processes can read and Time Machine backs up unless excluded; OpenClaw keeps persistent jobs there (a managed 'dreaming' cron job was observed), so recreating the container does not clean a compromised agent: only ./hiveyard agent remove openclaw --purge does
gap   workspace the workspace /Users/example/.hiveyard/agents/openclaw/workspace is untrusted input to this Mac: files the agent writes there can be opened or run by you or by other agents; OpenClaw makes it a git repository (.git) at its first start, so a git command, or a tool that runs repository code, in that folder on this Mac would run hooks or configuration the agent wrote there: do not run git in that folder
gap   one-way   containment is one-directional: the native agents and any other process of your macOS user can read the state volume and container exec into the agent
gap   tools     OpenClaw's Gateway and cron tool denials are not configured (their configuration keys are unverified upstream), so this setup does not restrict the agent's own tools
gap   check     9 pass, 0 fail, 9 gap, 3 warn
agent=openclaw pass=9 fail=0 gap=9 warn=3
```

### What each row checks

| Row | What it checks | How |
| --- | --- | --- |
| `rootfs` | The root file system is read-only. | `container inspect` (`readOnly`), and inside, the mount flags and a test write that must fail with EROFS. |
| `caps` | No Linux capabilities. | `container inspect` (`capDrop ALL`, none added), and the bounding set (`CapBnd`) of every process read from `/proc`. The bounding set is what limits capabilities; `CapEff` is not used. |
| `caps` (`warn`) | `NoNewPrivs` is 0. | Reported as information. Apple Container cannot set `no_new_privs`, so a setuid program could change its user ID, but it gains no capabilities while the bounding set is empty. |
| `user` | A non-root user. | `container inspect` (1000:1000), and inside, PID 1 has that uid and no process has uid 0. |
| `mounts` | Exactly the declared mounts. | `container inspect` lists five (a `/tmp` tmpfs, the `/state` volume, `/workspace` read-write, `/config` and `/ca` read-only) and they match the run specification. Inside, `/proc/self/mountinfo` has the same flags and no other mount shared from this Mac or another disk. |
| `mounts` (`warn`) | Apple Container's init mount. | `/.cz-init` is Apple's own init program (`/sbin/vminitd`), bind-mounted read-only from the virtual machine's own root disk. It is not a Mac folder. It is recognised exactly and shown as information, not as a pass. |
| `ports` | No published ports or sockets. | `container inspect`. |
| `config-ro` | `/config` and `/ca` cannot be written. | `container inspect` shows them read-only, and test writes inside both fail with EROFS. This is what keeps the agent from rewriting its own configuration. |
| `gateway` | The Gateway control port (18789) listens on loopback only. | The listener list inside the container, and `gateway.bind` in the generated configuration. |
| `control` | No container-control tool or socket. | `container inspect` shows no published socket, SSH agent forwarding or nested virtualization; inside, no `docker`, `container`, `podman` or similar program and no control socket. |
| `control` (`warn`) | Other unix sockets inside the container. | Listed so you can see them. These belong to the agent's own processes. |
| `spec` | The container matches the run specification. | `container inspect` compared with `--init`, memory, CPUs, network order (`default` then `hiveyard-buzz`) and the service label. |

### The nine stage-1 gaps

Each is a `gap` row. In plain language:

1. `egress`: the agent can open connections to any internet host. Stage 2 is meant to change this.
2. `relay-net`: the relay's Postgres, Redis, Silo and plain-HTTP port share the `hiveyard-buzz` network with the agent and are reachable from it. They require passwords the agent does not have, but nothing blocks the connection.
3. `peers`: the default network the agent uses for model access is shared. GBrain (when running), BuildKit and any other container there, the Mac at its gateway address, your local network through the Mac, and IPv6 are reachable. The check says which of these it did not measure.
4. `identity`: the bot is a general relay member, not limited to one room. It can message other members, including the native Claude and Codex agents, which run unrestricted.
5. `creds`: the model credential and the bot's private key are usable by the agent, and with open egress it can send them anywhere.
6. `state`: `/state` is a file on your Mac that your macOS user's processes can read and Time Machine backs up unless excluded. OpenClaw keeps persistent jobs there, so recreating the container does not clean a compromised agent; only `remove --purge` does.
7. `workspace`: what the agent writes to its workspace is untrusted input to your Mac. You or another agent could open or run it. OpenClaw makes the workspace a git repository (`.git`) at its first start, so running `git` in that folder on your Mac, or opening it in a tool that runs repository code, would run hooks or configuration the agent wrote. Do not run git in that folder.
8. `one-way`: containment runs one way. The native agents and any other process of your macOS user can read the state volume and `container exec` into the agent.
9. `tools`: OpenClaw's Gateway and cron tool denials are not configured, because their configuration keys are unverified upstream. The setup does not restrict the agent's own tools.

### A stale probe makes the check refuse

The probe the container runs is the copy that `agent add` wrote to `~/.hiveyard/agents/openclaw/config/probe.mjs`. The check runs it only if that file is identical (by SHA-256) to this checkout's `agents/openclaw/probe.mjs`, because an older copy could mislead the check either way. If it differs (for example after you updated the checkout), the check prints a `fail` on the `probe` row naming the short hash of each, says "the in-container rows were NOT checked" and does not run the probe. The fix is to rerun:

```sh
./hiveyard agent add openclaw
```

That refreshes the agent's files and restarts the agent; its login, key and state are kept. A differing `supervisor.mjs` is reported as a `warn` (the running agent may be using an older one) with the same fix.

## State and privacy

- The state volume `hiveyard-openclaw-state` holds the bot's private key, the model login tokens and OpenClaw's own databases. It is a file on the Mac, `~/Library/Application Support/com.apple.container/volumes/hiveyard-openclaw-state/volume.img`, readable by any process of your macOS user (including the native agents) and included in Time Machine backups unless you exclude it.
- The agent's logs can contain your account identifier. Never paste raw agent logs into an issue or a chat. Cut or replace anything that identifies you first.
- The workspace is untrusted input. Treat what the agent writes there as you would a download from the internet. It is a git repository made by the agent (see [the `workspace` gap](#the-nine-stage-1-gaps)): do not run git in it.
- Verified live on 2026-11-26: at its first start OpenClaw initialised its working files (`AGENTS.md`, `BOOTSTRAP.md`, `IDENTITY.md`, `SOUL.md`, `USER.md`, a `.git` repository and a `.openclaw` folder) inside the mounted workspace folder, which on the Mac is the `workspace` folder of the agent directory (`~/.hiveyard/agents/openclaw/workspace`). The agent's other state lives in the separate state volume.
- Containment is one-directional: it limits what the agent can do to the Mac, not what other processes of your user can do to the agent.

## Owner key handling and its limits

The relay owner's private key is needed in two setup steps (10 and 11) to create the room and give the bot its role. It never enters the container. How it is handled:

- It is read only from `owner-key.txt` in the relay state directory, and only if that file is a regular file (not a symlink) owned by you at mode 0600. Otherwise setup refuses, says why, and prints the commands it would have run; running them by hand does not complete the setup, because every run checks the room and the role with this file. It is never prompted for. Stage 1 cannot set up an agent without this file on this Mac.
- It is passed only in the environment of the one `buzz` process that needs it, never on a command line, never exported, never written to a file or to the log. The relay URL is fixed in the code (`https://localhost:8443`), so the key can only be sent to the local relay.
- Output of the tools (`buzz`, `buzz-admin`, `container`) is checked before it is displayed. The key is replaced by `[redacted]`, and if any 24 consecutive characters of the key appear in any form (other case, split by spaces or control characters, with a character changed, as the hex of an nsec), the whole output is withheld. That also stops the run, so nothing else happens after a failed check; finished steps are kept and a rerun resumes.

Known limits, stated plainly:

- If the key is printed in two or more separate places so that no single place leaves a run of 24 consecutive key characters, the check does not catch it.
- A key file holding raw 64-hex characters has no nsec form computed for it. An nsec-shaped token printed whole is still redacted, but one printed in split-up pieces is not caught.
- The official `buzz` and `buzz-admin` commands do not print the key, so this check is defence in depth against a misbehaving or replaced tool, not something the normal flow relies on.

## Troubleshooting

| What you see | What it means and what to do |
| --- | --- |
| In the room, the agent replies `Couldn't sign in to the AI service`. | The agent is not signed in (or the sign-in expired). Run `./hiveyard agent login openclaw`. This is also what you get before the first login, and it shows the relay round trip works. |
| `./hiveyard agent login openclaw` says a sign-in is already in progress (exit 4). | An earlier code is still pending in the agent's Gateway. Approve the code you were shown (valid about 15 minutes) or wait for it to expire, then run the command again. Stopping `login` does not cancel a pending sign-in. |
| `check` prints `fail probe ... the in-container rows were NOT checked`. | The agent's installed `probe.mjs` differs from this checkout's. Run `./hiveyard agent add openclaw`. See above. |
| After the relay stack restarts, the agent does not answer; `./hiveyard agent status` shows `stale` for the agent. | The agent's recorded relay address (Caddy's address when it started) is out of date. Run `./hiveyard agent start openclaw`. `./hiveyard up` also recreates every agent recorded as running. |
| `agent add` stops: `stage 1 supports only a relay whose HIVEYARD_RELAY_HOST is 'localhost'`. | Your relay certificate names another host. Nothing was created. Stage 1 cannot support it. |
| `agent add` stops at step 10 or 11 about the owner key file. | The file is missing, a symlink, not yours, not mode 0600, empty, or does not hold the key alone on its first line. Fix it as the message says (for the mode: `chmod 600 FILE`) and rerun; setup resumes where it stopped. If the relay was initialised from an existing owner's public key, the key is not on this Mac: restore it there (mode 0600) or use a relay initialised with `init-new`. The message also prints the commands setup would have run; running them by hand does not complete the setup. |
| `agent directory '...' is inside this checkout` or `... contains this checkout` (or `is not an absolute path`, `contains a comma or an '='`) | `HIVEYARD_PRIVATE_DIR` points into this checkout, at a folder above it, or is not a usable path. Set it to an absolute folder that is neither in the checkout nor above it, or unset it to use `~/.hiveyard`. Nothing was created or deleted. |
| `./hiveyard up` exits non-zero with `agent 'NAME' was not started`. | That agent failed to start (the lines above say why); the relay and the other agents were started. Fix the cause and run `./hiveyard agent start NAME`. |
| `refusing to use room 'project-smoke'` | That room holds the main agents' evidence and is never used. The room name is fixed to `containment-lab`. |
| `room 'containment-lab' already exists ... but agent.conf does not record it` | Setup will not adopt a room it did not create. If you created it for this agent, set `room_uuid=THE-UUID` in the agent's `agent.conf` and rerun. |
| The room, or the recorded room, is archived; or more than one active room has the name. | Setup refuses to pick. Unarchive or delete the extra room with the owner's Buzz tools (then set `room_uuid` if you keep it), then rerun. |
| `the bot is already in 'containment-lab' with role ..., not bot` | Setup refuses to change an existing role. Fix the role with the owner's Buzz tools. |
| A `buzz` step reports its output was withheld because it could not be checked for the owner key. | The run stopped on purpose before doing anything else. See [Owner key handling](#owner-key-handling-and-its-limits). Fix the cause and rerun. |
| `agent add --auth apikey` (or `local`) exits 3. | Not implemented in stage 1. |

## Removal

```sh
./hiveyard agent remove openclaw            # stop and remove the container; keep everything else
./hiveyard agent remove openclaw --purge    # also delete the state volume and the agent directory
```

`remove` removes the container and records the agent as stopped. It keeps the state volume (key, login, OpenClaw's data) and the agent directory, so `agent add` or `agent start` brings the same agent back.

`remove --purge` deletes the state volume (the bot's private key and the model login tokens) and the agent directory, including `workspace/` and everything the agent wrote there, plus its `setup.log`. Use it to clean a possibly compromised agent; recreating the container does not.

Neither command removes the agent's relay membership or the room. The bot keeps its relay membership and its Bot role in `containment-lab`, and the room stays on the relay. To revoke the membership (the second command needs the bot's public key, which you can read from `list-members`):

```sh
container exec hiveyard-buzz-relay buzz-admin list-members
container exec hiveyard-buzz-relay buzz-admin remove-member --pubkey <64-hex bot public key>
```

After `--purge`, a later `agent add` under the same name will not adopt the old room: set `room_uuid=<room uuid>` in the new agent's `agent.conf` if you want to reuse it, or delete the room with the owner's Buzz tools.

## Not proven yet

Verified live on 2026-11-26 on an Apple Silicon Mac with Apple Container 1.3.1:

- The 13-step setup completes with exit 0, and rerunning it is idempotent (same bot key, same room, no duplicate membership; the container is recreated and state kept).
- The agent connects to the relay as a Bot member of the private room `containment-lab`, with no `authTag`.
- The containment check reports 9 pass, 0 fail, 9 gap, 3 warn.
- The device-code login completes with the read-only configuration ("Provider sign-in saved and connection update confirmed by the Gateway").
- The agent answered a message in the room with a sign-in warning before login, so the relay round trip works.
- After the ChatGPT sign-in, the owner messaged the agent in the `containment-lab` room and it answered with model output. The agent's turn logs also showed the model producing output, and one of the turns ran a tool inside the container.
- The stale-probe protection fires.
- At its first start OpenClaw initialised its working files (`AGENTS.md`, `BOOTSTRAP.md`, `IDENTITY.md`, `SOUL.md`, `USER.md`, a `.git` repository and a `.openclaw` folder) in the mounted workspace folder, `~/.hiveyard/agents/openclaw/workspace` on the Mac. Its other state is in the state volume.

Not verified yet:

- Recovery after the relay stack restarts: unit-tested only. It was not run live because it would interrupt the relay.
- A second login while one is pending (exit 4): unit-tested only.
- The Gateway and cron tool denials: their upstream configuration keys are unverified, so they are not configured (the `tools` gap).
- Stage 2 (an allow-list gateway) and stage 3 (Pi) do not exist. Hermes does not exist either. Nothing here says they work.
- The Control UI opened through `agent view`: the page and its WebSocket reach the Gateway and the sign-in screen appears (verified), but device pairing and the Browser and Terminal panels have not been exercised in a real browser by the author.
- The Desktop panel in a real browser: the Gateway hands out a viewing ticket and the Xfce session runs (verified), but the panel itself was not opened by the author.
- The desktop layer's Debian packages are not pinned (see [A full desktop](#a-full-desktop)).
- The `@openclaw/buzz` plugin version is installed by OpenClaw at startup and is not pinned by this repository.

The design and the first-day findings are in [the design](superpowers/specs/2026-11-26-contained-openclaw-agent-design.md) and [the spike results](superpowers/specs/2026-11-26-contained-openclaw-agent-spike.md).
