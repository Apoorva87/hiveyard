# Hiveyard
Mac workspace on Apple Container 1.3.1 (every container is its own Linux VM): a Claude coordinator and a Codex builder
in a private Buzz room (self-hosted closed relay), scoped memory (GBrain), tracing (Jaeger), and a contained OpenClaw agent.
Repo is PUBLIC. Technical docs: docs/internals/index.html (live at /internals/ on the Pages site). Roadmap: docs/internals/remaining.html.

## Repository skills

Use [hiveyard-operations](.agents/skills/hiveyard-operations/SKILL.md) to diagnose the running stack and [hiveyard-development](.agents/skills/hiveyard-development/SKILL.md) to change its implementation. Both are available to Codex and Claude from this checkout.

## Layout
- `hiveyard` front door (doctor, up, status, down, agent, demo); `start.command`/`stop.command`; `versions.lock` pins every image/commit by digest
- `infra/apple-container/**` relay stack, GBrain; `observability/**` Jaeger; `config/{buzz,gbrain}/**`; `checks/**`; `examples/{handoff,memory}`
- `agents/agent` dispatcher (add login start stop status remove check shell logs view desktop siblings dm); `agents/openclaw/**` run spec, config generator, supervisor, viewer.py, desktop/Dockerfile; `agents/check.sh` containment check
- `site/` public Pages site (hand-built HTML, generator NOT in repo); `docs/internals/` technical docs, staged into the site at deploy by `.github/workflows/pages.yml`

## Status (verified)
- Works: relay stack; Claude+Codex answer the owner via Buzz; OpenClaw runs hardened (stage 1: NOT network-contained, open egress), signs in with ChatGPT device code, answers in room `containment-lab`; `agent view/shell/logs`; optional full desktop layer.
- Jaeger is deployed. Synthetic OTLP/HTTP ingest and lookup by trace ID passed on 2026-11-28. The earlier throwaway spike captured Claude and Codex traces with token counts.
- GBrain is deployed. Native Claude and Codex workspace skills and the contained OpenClaw skill retrieved private notes. Live private grants, curator promotion and cross-source denials passed. See docs/memory.md.
- Never run: agent-to-agent mention/handoff on the relay, `demo handoff`, clean-Mac setup.
- Missing: per-project config (rooms/roles are constants), OpenClaw in a shared room, stage 2 allow-list, verified ongoing Buzz runtime trace export. Do not claim more than has been run.

## Commands
- Tests (no containers; stubs in agents/test/stubs): `for t in agents/test/test_*.sh checks/test_output.sh; do bash "$t"; done`. Syntax: `bash -n` on `hiveyard agents/agent agents/*.sh agents/lib/*.sh agents/auth/*.sh agents/openclaw/*.sh`.
- `agents/test/test_privacy.sh` FAILS on home paths, user names, Mac IPv6 ULA prefixes, hashed paths: use `/Users/example`, `fdXX:XXXX:XXXX:XXXX::/64`. Run before every commit.
- Needs `/opt/homebrew/bin` on PATH (container, gh). Run scripts from the repo root. `git rev-parse --short` takes one ref.

## Rules
- Never read or print secrets: `owner-key.txt`, `*.token`, `relay.env`, the gateway token in `~/.hiveyard/agents/*/config/openclaw.json`, `/state/secrets`. Describe location/mode only. If a read is denied, don't work around it.
- Official routes only (e.g. OpenClaw's own Buzz plugin); anything unofficial we implement ourselves.
- Setup/commands narrate each consequential step (what, why, secret or grant used) while still acting on their own.
- Shared checkout: another agent works in the main checkout. Change code in a git worktree + branch, fast-forward merge, never commit its untracked files (`INSTRUCT_CODEX.md`, `docs/getting-started.html`).

## Gotchas
- Apple Container: first `--network` gets the default route (put `default` before `hiveyard-buzz`); a volume attaches to ONE running container; `container cp` only reaches the root fs (not /workspace, /state); `exec -it` needs a real TTY; relay-stack ports are open on the internal network.
- OpenClaw: `agent add` is idempotent and refreshes config; `start` recreates the container; desktop layer tag = hash(Dockerfile+base); never run `git` in the agent's workspace (agent-written hooks); a second agent via `--name` stops at step 10 (room is fixed).
- Jaeger v2: list/search is `/api/v3/...`, old `/api/services` 404s; Mac loopback ports are 14317 (OTLP/gRPC), 14318 (OTLP/HTTP) and 16686 (UI).
- Bash tool is zsh: a loop variable named `path` clobbers PATH; `/dev/tcp` is bash-only; Playwright blocks `file:` (serve with `python3 -m http.server --bind 127.0.0.1`) and drops `.playwright-mcp/` into cwd (delete it).
- Site/docs HTML: no backslashes in Python 3.9 f-string expressions when generating pages; docs snippets quote source verbatim with line refs that drift as code changes.
