# Team memory

Hiveyard uses GBrain's Bun image recipe from the commit in `versions.lock`. Apple Container 1.3.1 omitted `src/cli.ts` from the upstream bulk copy on the setup Mac. The build passes a Git archive of that commit as an explicit input for the source layer. It retains the upstream dependency installation and CLI smoke check. The server owns the `hiveyard-gbrain` volume. Agents reach it over authenticated HTTP at `http://127.0.0.1:3131/mcp` on the Mac or port 3131 of its inspected guest IP. `GET /health?deep=1` reports the engine and software version. [Pinned image recipe](https://github.com/garrytan/gbrain/blob/d12c584e087952cf48a170ce36011e0370ab9e27/tests/docker/Dockerfile)

On startup, Hiveyard also compares the installed image descriptor and launch command with the existing GBrain container. A pin change or rebuild replaces that container and keeps the named volume. A current running instance stays up. Provisioning and backup stop if Apple Container cannot confirm exclusive access to the volume.

## First run

The build command records the resulting Linux/arm64 manifest digest at `${HIVEYARD_PRIVATE_DIR:-$HOME/.hiveyard}/gbrain-COMMIT.arm64.digest`. Provisioning, startup, backup and restoration check the local image against that record before they use the database. Keep it with the run record. Rebuilding a source pin can change the manifest when the upstream recipe installs OS packages.

Start Apple Container, then run from the repository root in an owner's terminal.

Apple Container 1.3.1 enables Rosetta by default for its BuildKit VM. If the VM reports “Rosetta is not installed,” the build offers to create a per-user configuration with `[build]` and `rosetta = false`. It preserves existing files, runs `container system start` to refresh the configuration, and checks the effective value before retrying the same ARM64 build once. For an existing configuration, set that key in its build section if required. The relay and its volumes stay in place. [Apple builder settings](https://github.com/apple/container/blob/1.3.1/docs/container-system-config.md#build) · [Pinned configuration load](https://github.com/apple/container/blob/1.3.1/Sources/ContainerCommands/System/SystemStart.swift)

```sh
infra/apple-container/memory/service build
infra/apple-container/memory/service provision
infra/apple-container/memory/service start
curl -fsS 'http://127.0.0.1:3131/health?deep=1'
checks/memory.py
```

Provisioning initializes a fresh PGLite with embeddings disabled. Team sources are database-only and unfederated. Provisioning sets `search.mcp_keyword_only=true`. The server uses its native keyword search and explicit page writes. Initial provisioning runs while the service is stopped. For later changes, stop it for native CLI administration or use its authenticated owner dashboard. [PGLite administration](https://github.com/garrytan/gbrain/blob/d12c584e087952cf48a170ce36011e0370ab9e27/docs/guides/remote-mcp.md)

| Private credential | Reads | Writes |
|---|---|---|
| `coordinator.token` | `agent-coordinator`, `shared-core`, `project-smoke` | `agent-coordinator` |
| `builder.token` | `agent-builder`, `shared-core`, `project-smoke` | `agent-builder` |
| `openclaw.token` | `agent-openclaw`, `shared-core` | `agent-openclaw` |
| `shared-curator.token` | `shared-core` | `shared-core` |
| `project-curator.token` | `project-smoke` | `project-smoke` |

The owner keeps the five files under `${HIVEYARD_PRIVATE_DIR:-$HOME/.hiveyard}/gbrain`. Supply only the matching bearer to each runtime, and release a curator credential for an explicit assignment. Each grant permits `whoami`, `search`, `get_page`, `put_page` and `get_write_request`. Each worker has a member identity. Both curator grants use the coordinator's member identity with distinct source restrictions. The owner terminal and an unrestricted same-user process can access the files. Use a synthetic team account or OS-level isolation for hard boundaries. Keep sensitive personal memory on a separate brain. [GBrain grants](https://github.com/garrytan/gbrain/blob/d12c584e087952cf48a170ce36011e0370ab9e27/docs/guides/multi-source-brains.md)

An interruption during token creation may leave a private `.ROLE.mint.*` report or `.ROLE.pending` in the credential directory. Compare the grant using `gbrain access check --token hiveyard-ROLE --json` in stopped-service maintenance. Recover the original issued token from the report if necessary. The setup refuses an unexpected existing token file. Revoking a missing credential and minting a replacement is an explicit owner operation.

## Attach the agents

After provisioning GBrain and setting up the Buzz handoff workspaces, run the following from the checkout that owns those workspaces. OpenClaw must be running for its installation.

```sh
config/gbrain/attach-native
config/gbrain/attach-openclaw
./hiveyard demo memory --smoke
checks/openclaw-memory.py --agent --shared-run RUN_ID
```

Use the run ID printed by the smoke check. The last command verifies a private write, its receipt, cross-source denials and a curator's shared note. It also starts one isolated subscription-backed OpenClaw turn to recall a marker absent from its prompt. Omit `--agent` for the grant checks alone.

The native installer adds a `hiveyard-gbrain` skill to each role's workspace. The OpenClaw installer registers a managed skill in the state volume and supplies its helper and dedicated grant through the existing read-only config mount. No desktop or agent restart is required. The memory service refreshes the VM endpoint on start and removes it on stop. When upgrading an older installation without the OpenClaw grant, stop the memory service, rerun provision, then start it before installing the skill.

Agents invoke the skill for explicit writes or recall. The service stores pages and performs keyword search. Use the source and slug returned by GBrain to retrieve a page or its revision.

## Promotion and receipts

Propose a fact, its shareable evidence, and its audience in the Buzz thread. The assigned curator validates all three before issuing `put_page` with the appropriate curator credential and a fresh request UUID. For an edit, read `get_page` with `include_content: true` and send the complete edited content with its `expected_revision`. On an interrupted response, query `get_write_request` with the original UUID and principal. A committed receipt supplies the revision to record alongside the source, slug, and Buzz root event ID. [Write contract](https://github.com/garrytan/gbrain/blob/d12c584e087952cf48a170ce36011e0370ab9e27/docs/guides/concurrent-writes.md)

The smoke check creates synthetic pages in both private sources, reads each as its owner, requires an explicit denial for each peer, and checks a forbidden builder write to shared memory. It creates and revises a shared fixture through the curator and reads back the evidence with both agents. It prints request IDs and revisions. Keep its run ID for restart and restoration.

## Restart and restoration drill

```sh
infra/apple-container/memory/service stop
infra/apple-container/memory/service backup
infra/apple-container/memory/service start
checks/memory.py --verify RUN_ID
infra/apple-container/memory/service restore-check /absolute/path/to/ARCHIVE.gbrain-backup RUN_ID
```

Substitute the archive path printed by the backup and the 32-character run ID printed by the original smoke. Ordinary shutdown preserves the named volume. Backups go to the owner's private `backups/gbrain` directory. Each archive contains sensitive database state. `restore-check` uses a disposable container and a fresh destination, reads the shared and builder fixtures, and drops the restored copy on exit. It mounts only the selected archive. [Full database backup and isolated restore](https://github.com/garrytan/gbrain/blob/d12c584e087952cf48a170ce36011e0370ab9e27/docs/guides/in-agent-setup.md)

For recovery, restore with `gbrain backup restore ARCHIVE --into /absolute/new-root` in a separate persistent volume. The destination must be absent. Review its restore receipt, including purge replay and detached sources. Supply an up-to-date purge mirror if the original root is unavailable and content was purged since the backup. GBrain revokes archived credentials on restore. Issue fresh grants, repeat allow/deny checks, and choose one active database owner before switching the team over. For databases above the upstream 8 GiB archive limit, use its quiesced physical-copy procedure.
