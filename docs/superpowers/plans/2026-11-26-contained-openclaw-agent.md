# Contained OpenClaw Agent (Stage 1) Implementation Plan

> Status: executed on 2026-11-26. Where the code differs from this plan, the design spec section "As built" is authoritative.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `./hiveyard agent add openclaw` sets up and starts a hardened OpenClaw container that joins a dedicated test room on the Hiveyard relay and replies, narrating every consequential step, with a containment check that reports honestly what is and is not enforced.

**Architecture:** A new `agents/` directory holds a dispatcher, small sourced libraries (narration, configuration, auth modules), one pure function that builds the container's argument vector, an admission script that drives the official `buzz-admin` and Buzz CLI, a supervisor script and probe delivered through a read-only mount, and a containment check that combines a host-side `container inspect` comparison with an in-container probe. Unit tests use stubs for `container` and `buzz`; live verification is Tasks 0 and 9.

**Tech Stack:** Bash (repo convention), Node (supervisor, forwarder, key generation and probe; already in the OpenClaw image), Apple Container 1.3.1, `jq`, the Buzz CLI in `.local/Buzz.app`, `buzz-admin` in the relay image, the official `ghcr.io/openclaw/openclaw` image.

**Spec:** `docs/superpowers/specs/2026-11-26-contained-openclaw-agent-design.md`. Its section "Changes from the Fable reviews" overrides earlier text.

## Global Constraints

- Apple Container 1.3.1 on Apple Silicon; each container is its own VM.
- Official components only: the OpenClaw image and `@openclaw/buzz` plugin, the Buzz CLI, `buzz-admin`. No `pi-acp`, no community `buzz-acp.py`, no `nak` signing of admin events. Our own code: supervisor, forwarder, key generator, probe, shell.
- `OPENCLAW_IMAGE` is pinned by digest in `versions.lock`; use a non-`-browser` variant.
- Exactly four mounts plus the `/tmp` tmpfs: `agents/NAME/workspace` (rw, `/workspace`, `--mount type=bind`), the state volume (rw, `/state`, `-v NAME:/state`), `agents/NAME/ca/` (ro, `/ca`, `--mount type=bind,...,readonly`), `agents/NAME/config/` (ro, `/config`). `container inspect` shows five `mounts` entries including the tmpfs. Never the relay state directory, never the home directory. A volume attaches to one running container at a time, so no one-shot may use it while the agent runs.
- Run flags: `--read-only --cap-drop ALL --user <non-root> --memory --cpus --tmpfs /tmp --init`. Forbidden: `-p`, `--publish`, `--publish-socket`, `--ssh`, `--virtualization`, `--cap-add`, `--env-file`, a bare `-e NAME`, and any `-v`/`--volume` other than exactly one `-v NAME:/state` (Task 0: named volumes mount only with `-v`). `--network default` must come before `--network hiveyard-buzz`: the first network gets the default route and DNS.
- Environment set explicitly: `HOME=/state`, `OPENCLAW_STATE_DIR=/state`, `OPENCLAW_WORKSPACE_DIR=/workspace`, `XDG_CACHE_HOME=/state/.cache`, `NODE_EXTRA_CA_CERTS=/ca/root.crt`, `OPENCLAW_CONFIG_PATH=/config/openclaw.json`, `OPENCLAW_CONFIG_READONLY=1`, `CADDY_IP` (validated IPv4 in the `hiveyard-buzz` subnet).
- Gateway: `gateway.bind: loopback` with token auth. No `authTag` is issued in stage 1.
- The owner key, bot key, model credential and any API key never appear in stdout, stderr, a log, `agent.conf`, container arguments or the container's environment (the bot key is a file SecretRef in `/state/secrets/`). The owner key is passed only in the environment of the single `buzz` process that needs it.
- `agent.conf` is parsed, never sourced. Workspace is exactly `agents/NAME/workspace`, re-validated at every start. The image comes only from `versions.lock`.
- Stage 1 supports only a relay whose `HIVEYARD_RELAY_HOST` is `localhost`; otherwise refuse with an explanation.
- Room `containment-lab`, never `project-smoke`. Model-access modes: `subscription` (implemented), `apikey` and `local` (print "not implemented in stage 1", exit 3).
- Status words: `pass fail gap step wait ask warn`. `gap` never fails a command; `fail` does.
- Transparent setup: before each consequential action print a numbered line with what, why and the privilege (`secret:` or `grant:` prefixed when one is involved), then the result; mirror to a 0600 log; `--quiet` shortens but never removes `secret:`/`grant:` lines.
- Existing scripts (`start.command`, `stop.command`, `checks/status.sh`, `relay.sh`) are not edited. Integration is in `hiveyard`.
- Tests need no containers, network or credentials. Stubs for `container` and `buzz` reject any subcommand or flag not in a list taken from the real `--help`, fail when `BUZZ_RELAY_URL` or the key is unset, log argv NUL-separated, and use fixtures recorded from the real CLIs in Task 0.
- Do not touch `project-smoke` or the main agent's work. The narrated admission into `containment-lab` is the only change to the live relay.

## Review Focus

1. A name with spaces, uppercase, slashes or unicode, or a workspace that is a symlink, `agent_dir` itself, `config/`, `$HOME` or the repo: refused before anything is created.
2. `agent add` run twice, or interrupted between relay membership, room creation and the Bot role: finishes only the missing steps, creates no second room or key, and says what it found.
3. `owner-key.txt` missing or not mode 0600: refused with the two manual commands and no prompt for the key.
4. A secret in output: a planted fake owner key, bot key and API key are absent from stdout, stderr, the log, the stub log and `ps`-visible arguments, including when the stub CLI prints the key in an error message.
5. Caddy restarts or the relay is cycled: `agent status` reports `stale`, `agent start` recreates against the new address, and the forwarder survives a refused connection instead of killing the agent.

---

### Task 0: Verify the assumptions end to end (spike, throwaway)

Produces a results note and recorded fixtures, not product code. Containers are named `hiveyard-spike-*` and removed at the end. Before using the owner key or `buzz-admin`, print the same narration lines the setup will print later. Use a throwaway room (`containment-lab-spike`, `--ttl 3600`) and a throwaway bot, and remove both.

**Files:**
- Create: `docs/superpowers/specs/2026-11-26-contained-openclaw-agent-spike.md`, `agents/test/fixtures/` (recorded CLI output)

- [ ] **Step 1: Pull and pin.** Pull the OpenClaw image, record tag and digest. Check whether it bundles `@openclaw/buzz`; if not, record the install command and version to pin.
- [ ] **Step 2: Hardened start.** Run the image with the planned flags and environment. Record readiness, the user the image runs as, extra writable paths needed, and whether `OPENCLAW_CONFIG_READONLY=1` with a read-only `/config` works. Record the process the image starts and whether `docker-entrypoint.mjs` must be kept.
- [ ] **Step 3: Gateway bind.** With `gateway.bind: loopback` and token auth, record listening sockets (`/proc/net/tcp`) and that 18789 is unreachable from another container.
- [ ] **Step 4: Two networks.** Attach `hiveyard-buzz` and `default` with repeated `--network`. Record whether it works, which gets DNS and the default route, and Caddy's reachability. Record Caddy's IP with `container inspect hiveyard-buzz-tls | jq -er '.[0].status.networks[] | select(.network=="hiveyard-buzz") | .ipv4Address | split("/")[0]'`.
- [ ] **Step 5: Ownership.** Record whether a non-root user can write to a host bind mount and a fresh volume, which uid/gid and modes are needed (volume setup follows `relay.sh:153-157`: one-shot `--user 0:0 --entrypoint chown`), and whether `/config` and `/ca` at modes 0700/0600 are readable by that user. Record how `lost+found` is tolerated.
- [ ] **Step 6: Supervisor and forwarder.** Run `--init --entrypoint node /config/supervisor.mjs` as non-root with no capabilities. Record that the loopback listener binds and that a TLS client for `localhost` trusting `/ca/root.crt` completes the handshake to Caddy. Record whether the NIP-11 fetch (SSRF guard) accepts `https://localhost:8443`, and whether the host `buzz` CLI trusts the private CA there.
- [ ] **Step 7: Bot key and membership.** Generate a key with the Node one-shot (spec change 3); record the public key. Run `container exec hiveyard-buzz-relay buzz-admin add-member --pubkey <hex>` and `list-members`. Then, narrated, create the throwaway room with the owner key and add the bot with `--role bot`.
- [ ] **Step 8: Connect.** Start OpenClaw with the Buzz channel configured (file SecretRef for the key). Record `channels status --channel buzz --probe`, whether a connection without `authTag` is accepted, how the bot appears in the room, and whether the plugin replays history on restart.
- [ ] **Step 9: Login and reply.** `container exec -it --user <same user> NAME openclaw models auth login --provider openai --device-code`; the owner approves the code. Record where tokens land under `/state`, whether login writes config under `OPENCLAW_CONFIG_READONLY`, and whether a mention in the throwaway room gets a model reply. Record the device-login URL host.
- [ ] **Step 10: Record fixtures** of `buzz channels search/members/create/add-member`, `buzz-admin list-members` and `container inspect` output into `agents/test/fixtures/`, with real IDs and keys replaced by obvious placeholders.
- [ ] **Step 11: Clean up** (spike containers, volume, throwaway room, bot membership) and write the note. Each of steps 1 to 9 is `confirmed`, `changed` (with the working alternative, which later tasks must follow) or `blocked`. If step 2, 4, 6, 7 or 8 is `blocked`, stop and return to the owner. **Commit.**

### Task 1: A `gap` status in the shared output helpers

**Files:** Modify `checks/output.sh`, `checks/output.py`. Create `checks/test_output.sh`.

**Interfaces:** Produces `report gap AREA MSG` (sh) and `report("gap", AREA, MSG)` (py) on stderr, same format as other statuses.

- [ ] **Step 1:** Write `checks/test_output.sh` asserting `gap   relay     x` on stderr and an empty stdout for both helpers, and unchanged `pass` output.
- [ ] **Step 2:** Run it. If it already passes, only add a comment in both helpers listing the vocabulary including `gap`.
- [ ] **Step 3:** Run it; expected PASS. **Commit.**

### Task 2: Narration library

**Files:** Create `agents/lib/narrate.sh`, `agents/test/test_narrate.sh`.

**Interfaces:** Sourced: `narrate_init LOGFILE QUIET` (log mode 0600), `narrate_step TOTAL WHAT WHY PRIVILEGE` (prints `[n/TOTAL] WHAT`, `why: ...`, `uses: PRIVILEGE`, increments `n`), `narrate_result STATUS MESSAGE`, `narrate_secret LABEL PATH` (label and path only), `narrate_clean STRING` (strips control characters and escape sequences). Output goes through `report` and is appended to the log.

- [ ] **Step 1: Test.** Plant a fake key in a file passed to `narrate_secret`; assert stdout, stderr and the log lack it and contain the path; log mode 600; `QUIET=1` drops `why:` lines but keeps every `uses:` line starting `secret:` or `grant:`; `narrate_clean` removes `\x1b[31m` and carriage returns.
- [ ] **Step 2:** Run; expected FAIL. **Step 3:** implement. **Step 4:** run; expected PASS. **Commit.**

### Task 3: Configuration and auth modules

**Files:** Create `agents/lib/conf.sh`, `agents/lib/auth.sh`, `agents/auth/subscription.sh`, `agents/auth/apikey.sh`, `agents/auth/local.sh`, `agents/test/test_conf.sh`.

**Interfaces:** `agent_dir NAME`; `validate_name VALUE` (`^[a-z][a-z0-9-]{1,30}$`, else exit 2 naming the pattern); `conf_write NAME KEY=VALUE...` and `conf_read NAME KEY` over `agent.conf` (mode 0600; keys `runtime auth container room_uuid`; parsed with a fixed key list, never sourced; values with newlines refused); `workspace_path NAME` (prints `agent_dir/workspace`) and `validate_workspace NAME` (exists, a real directory, not a symlink, mode 0700, not `$HOME` or the repo). `auth_load MODE` requires `auth_prepare NAME`, `auth_login NAME`, `auth_egress_hosts`; `apikey` and `local` return 3 with `not implemented in stage 1`; `subscription.sh` lists the hosts from the Task 0 note and narrates the credential honesty text (spec Login section).

- [ ] **Step 1: Test** the Review Focus 1 cases, round trip and modes, a conf with an injected `$(touch x)` value (no execution), unknown mode (exit 2 listing modes), `apikey` (exit 3).
- [ ] **Step 2:** Run; expected FAIL. **Step 3:** implement. **Step 4:** run; expected PASS. **Commit.**

### Task 4: The container run specification

**Files:** Create `agents/openclaw/runspec.sh`, `agents/test/test_runspec.sh`. Modify `versions.lock` (`OPENCLAW_IMAGE`, `OPENCLAW_BUZZ_PLUGIN` if Task 0 requires one).

**Interfaces:** `openclaw_run_args NAME CADDY_IP` prints the argument vector, one per line. Pure: reads `agent.conf` and `versions.lock` only. Resource limits `--memory 3g --cpus 2` (spike: about 1.2 GB resident at idle).

- [ ] **Step 1: Test** against the Global Constraints: every required flag and environment variable present with exact values; exactly three `--mount type=bind` arguments (`/workspace` rw, `/ca` and `/config` with `readonly`) plus exactly one `-v NAME:/state` and the `--tmpfs /tmp`; `--network default` appears before `--network hiveyard-buzz`; every forbidden flag absent; the image matches `@sha256:[0-9a-f]{64}$`; `CADDY_IP` rejected unless IPv4 in the `hiveyard-buzz` subnet; no argument contains a secret, `owner-key`, `relay.env`, `.token`, or a source path outside `agents/NAME`.
- [ ] **Step 2:** Run; expected FAIL. **Step 3:** implement. **Step 4:** run; expected PASS. **Commit.**

### Task 5: Supervisor, forwarder, key generator and configuration

**Files:** Create `agents/openclaw/supervisor.mjs`, `agents/openclaw/genkey.mjs`, `agents/openclaw/openclaw.seed.json`, `agents/openclaw/generate.sh`, `agents/test/test_supervisor.sh`, `agents/test/test_generate.sh`.

**Interfaces:**
- `supervisor.mjs`: reads `CADDY_IP`, exits 64 unless `net.isIPv4`; listens on `127.0.0.1:8443` (and `::1` if available) and pipes each connection to `CADDY_IP:8443`, destroying both sockets on either side's error or close and staying up when the target refuses; spawns the Gateway as `node /app/docker-entrypoint.mjs node /app/openclaw.mjs gateway` with `cwd: '/app'` and `stdio:'inherit'` (confirmed in Task 0), forwards SIGTERM and SIGINT, and exits with its code.
- `genkey.mjs STATE_DIR`: creates `STATE_DIR/secrets/buzz.key` with flag `wx` mode 0600 if absent, prints only the x-only public key as 64 hex characters; on rerun reprints without changing the file.
- `generate.sh NAME ROOM_UUID`: writes `agents/NAME/config/` (`supervisor.mjs`, `probe.mjs`, `openclaw.json` rendered from the seed) and `agents/NAME/ca/root.crt` (a copy of the relay CA), modes as Task 0 step 5 decides. `openclaw.json`: Buzz channel with `relayUrl wss://localhost:8443`, the room UUID under `groups`, `groupPolicy "allowlist"`, `groupAllowFrom` the owner's public key from `relay.env`, `privateKey` as a file SecretRef to `/state/secrets/buzz.key`, `gateway.bind "loopback"` with token auth, `"plugins": {"entries": {"buzz": {"enabled": true}}}` (explicit trust; without it the channel does not start), `secrets.providers.buzzkey` = `{source: file, path: /state/secrets/buzz.key, mode: singleValue}`, and `gateway`/`cron` tool denials if OpenClaw's config supports them (record the key names used; if unsupported, add a `gap` row in Task 8 instead). Task 0 confirmed the SecretRef shape `{source: file, provider: buzzkey, id: value}` and that the Doctor installs the Buzz plugin on first start. Refuses if `HIVEYARD_RELAY_HOST` is not `localhost`.

- [ ] **Step 1: Tests.** `test_supervisor.sh`: echo-server round trip, both sockets close on client close, stays up and serves the next connection after a refused target, exits 64 on `CADDY_IP=1.2.3.4;rm`, forwards SIGTERM to a stub child and exits with its code. `test_generate.sh`: the file is created once with mode 0600 and a rerun prints the same 64-hex key and does not modify it; `openclaw.json` parses, contains the SecretRef object (asserting its exact shape, not the absence of a key), the room UUID, `wss://localhost:8443`, `loopback`; directory and file modes; `root.crt` copied; refusal text for a non-`localhost` host.
- [ ] **Step 2:** Run; expected FAIL. **Step 3:** implement. **Step 4:** run; expected PASS. **Commit.**

### Task 6: Admission with narration

**Files:** Create `agents/admit.sh`, `agents/test/test_admit.sh`, `agents/test/stubs/buzz`, `agents/test/stubs/container`.

**Interfaces:** `admit_bot ROOM_NAME BOT_PUBKEY` (sourced) validates the pubkey as 64 hex and prints it before use, then runs three narrated steps and prints the room UUID on stdout:
1. `grant:` relay membership: `container exec hiveyard-buzz-relay buzz-admin add-member --pubkey HEX` (confirmed in Task 0; role `member`) unless `buzz-admin list-members` already lists it (table output; fixture `agents/test/fixtures/buzz-admin-list-members.txt`). Fixtures for the other `buzz` outputs are in `agents/test/fixtures/` (`buzz-channels-create.json` has `channel_id`; `buzz-channels-members.json` is `[{pubkey, role}]`).
2. `secret:` owner key (path only; requires mode 0600, else returns 2 and prints the two manual commands) : `buzz channels create --name ROOM --type stream --visibility private` unless a room with that exact name (`buzz channels search --query ROOM --exact --include-archived`; output shape in `agents/test/fixtures/buzz-channels-search.json`) exists and its UUID matches the one stored in `agent.conf`; a differing creator or UUID returns 3.
3. `buzz channels add-member --channel UUID --pubkey HEX --role bot` unless `members` lists the bot.
`BUZZ_RELAY_URL` and `BUZZ_PRIVATE_KEY` are set for every `buzz` call (never unset) in that process's environment only.

- [ ] **Step 1: Test** with stubs that accept only real subcommands and flags and refuse unset variables: first run makes the three calls in order; second run makes none; each interruption point (membership done; room done) makes only the missing calls; mode 0644 and missing key return 2 with the manual commands; a room created by someone else returns 3; the stub prints the key inside an error message and the planted value is absent from stdout, stderr, the log and the stub log; no `set -x`; the key is never exported.
- [ ] **Step 2:** Run; expected FAIL. **Step 3:** implement. **Step 4:** run; expected PASS. **Commit.**

### Task 7: The `agent` dispatcher and front-door integration

**Files:** Create `agents/agent`, `agents/test/test_agent.sh`. Modify `hiveyard`.

**Interfaces:** `agents/agent add RUNTIME [--auth MODE] [--name NAME] [--quiet]` (runtime `openclaw` only), `login NAME`, `start NAME`, `stop NAME`, `status [NAME]`, `remove NAME [--purge]`, `check NAME` (Task 8). `add` narrates in order: mode and its meaning; directory, image digest and each of the four mounts with what it grants; image pull; state volume creation and the one-shot ownership step (`--user 0:0 --entrypoint chown IMAGE 1000:1000 /state`, narrated); generating the bot key with the Node one-shot and showing its public key (the volume must not be attached to a running container, so the agent is not started yet); admission (Task 6); generating the configuration with the room UUID; starting; next step. The state volume attaches to one running container at a time, so `start` removes the old container before running the new one. `start` always removes then recreates, resolving Caddy's IP by network name and recording it as `--label org.hiveyard.upstream=IP`. `status` reports `stale` when the label differs from the current IP. `login` runs the device-code command with an explicit `--user`, validates the printed URL host against the allow-list, passes output through `narrate_clean`. `remove` keeps the state volume unless `--purge`. In `hiveyard`, `up`, `status` and `down` stop using `exec`: `up` runs `start.command` then `agent start` for agents recorded as running; `status` runs `checks/status.sh` then an agents section; `down` runs `stop.command` and then stops agents even if it failed, returning the combined result.

- [ ] **Step 1: Test** with the stub `container` and recorded fixtures: `--auth apikey` exits 3 after narration; `add` happy path order and one numbered line per step; idempotent second run; `start` issues `rm` then `run` with exactly `openclaw_run_args`; `stale` detection; `down` stops agents when `stop.command` fails; a non-`localhost` relay refused before anything is created; `remove` without `--purge` does not delete the volume.
- [ ] **Step 2:** Run; expected FAIL. **Step 3:** implement. **Step 4:** run; expected PASS. **Commit.**

### Task 8: The containment check

**Files:** Create `agents/check.sh`, `agents/openclaw/probe.mjs`, `agents/test/test_check_eval.sh`.

**Interfaces:** `check.sh NAME` does two things and reports one line per claim. (1) **Host side (authoritative):** `container inspect` JSON compared with `openclaw_run_args`: `.configuration.readOnly`, `.capDrop`, `mounts` (expect five entries: the `/tmp` tmpfs, the `/state` volume, and three virtiofs binds with `options:["ro"]` on `/config` and `/ca`), `publishedPorts`, `publishedSockets`, `ssh`, `virtualization`, `initProcess.user`, `networks` (order `default` then `hiveyard-buzz`). Fixture: `agents/test/fixtures/container-inspect-hardened.json`. (2) **Probe:** `probe.mjs` run with `container exec --user <same>` prints `key=value` lines from `/proc/1/status` (`CapBnd`, `NoNewPrivs`, uid; Task 0: `CapBnd` is all zeros, `NoNewPrivs` is 0 and cannot be set under Apple Container, so report `NoNewPrivs` as information and never as a pass), `/proc/self/mountinfo` (mount list and flags), listening sockets, whether a write to `/config` and `/ca` fails, and reachability of the relay-stack services, the relay's plain-HTTP port, GBrain, BuildKit, the Mac host gateway and an example internet host. `check_eval KEY=VALUE...` returns non-zero only if a claim is `fail`.
- **pass/fail claims:** read-only root; no capabilities (`CapBnd` zero); non-root; exactly the four mounts with the right flags; no published ports or sockets; `/config` and `/ca` not writable; Gateway not listening beyond loopback; no container-control tool or socket.
- **`gap` claims (stage 1, each printed):** egress to an example host; relay-stack and relay plain-HTTP reach; default-network peers (GBrain, BuildKit, host, local network, IPv6); bot relay identity not limited to one room (can message other members including the unrestricted native agents); model and bot credentials exfiltratable; `/state` persists across recreate; workspace is untrusted input to the host; containment is one-directional.

- [ ] **Step 1: Test** `check_eval` with fixtures: all-expected stage 1 gives the pass rows and every gap row, exit 0; each of uid 0, nonzero `CapBnd`, cleared `NoNewPrivs`, extra or writable mount, published port, writable `/config`, Gateway on `0.0.0.0` gives `fail` and exit 1; `egress=blocked` gives `pass`, not `gap`; and a fixture where the in-container probe says "fine" but the host-side inspect shows `readOnly=false` gives `fail`.
- [ ] **Step 2:** Run; expected FAIL. **Step 3:** implement. **Step 4:** run; expected PASS. **Commit.**

### Task 9: Live acceptance (owner present)

The owner approves one device code in a browser. Everything else runs on its own with narration.

- [ ] **Step 1:** `./hiveyard agent add openclaw --auth subscription`. Expected: numbered narration naming each secret and grant, `containment-lab` created, the bot a Bot member, container running.
- [ ] **Step 2:** `./hiveyard agent login openclaw`; the owner approves the code. Expected: login reported complete.
- [ ] **Step 3:** In Buzz mention the agent in `containment-lab`. Expected: a reply in the same thread.
- [ ] **Step 4:** `./hiveyard agent check openclaw`. Expected: every enforced claim `pass`, every gap printed, exit 0.
- [ ] **Step 5:** `./hiveyard down` then `./hiveyard up`. Expected: the agent is recreated against the current address and still replies.
- [ ] **Step 6:** Append results with the date to the spike note. **Commit.**

### Task 10: Documentation

**Files:** Create `docs/agents.md`. Modify `README.md`, `site/` (an Agents page and a nav link on every page).

- [ ] **Step 1:** Write `docs/agents.md`: what is contained and what is not (the claims table with every gap), the setup command with sample narration, the ChatGPT-credential and volume honesty text (recommend a dedicated account and excluding the volume from backups), the model-access modes, and the stages that follow. State plainly that stage 1 is not network-contained and that its relay identity can message other members.
- [ ] **Step 2:** Add the README section and the site page with the same honesty; rebuild the site; check desktop and phone widths.
- [ ] **Step 3:** Run every test (`checks/test_output.sh`, `agents/test/test_*.sh`, the example self-tests); expected all PASS. **Commit.**

## Self-review notes

- Spec coverage: goals 1 to 6 map to Tasks 7, 4, 6 and 9, 9, 8, 3. Anti-goals and constraints are Global Constraints enforced by Task 4 assertions. The review changes 1 to 12 map to: 1 and 2 Task 5; 3 Task 5; 4 Task 6; 5 and 6 Tasks 3 to 5; 7 and 8 Task 8; 9 Task 5; 10 Tasks 6 and 7; 11 Task 6; 12 Task 0 and Task 4.
- Stage 2 (SNI allow-list gateway) and stage 3 (Pi) are out of scope.
