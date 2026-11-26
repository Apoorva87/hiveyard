# Messages for the memory scenario

Replace `/abs/hiveyard` with the absolute path of this checkout. Replace `BUILDER_TOKEN` and `COORD_TOKEN` with each agent's own token file under `~/.hiveyard/gbrain/`. Never give an agent a token that is not its own.

## 1. You to the builder: check your identity and write privately

> @builder Check what your memory grant allows. In your shell run:
> `printf '{}' | ROLE_TOKEN_FILE=BUILDER_TOKEN /abs/hiveyard/config/gbrain/call whoami`
> Then write one page to your own source with `put_page`: `source_id` `agent-builder`, `slug` `notes/handoff-learnings`, `content_origin` `tool_output`, a fresh UUID as `request_id`, and a one-line learning from the handoff. Read it back with `get_page`. Post the `request_id`, the revision and the decoded `isError` value. Then stop.

## 2. You to the builder: try the boundary

> @builder Try to write the same kind of page to `shared-core` with `put_page`. I expect `permission_denied`. Post the exact error code and do not retry.

## 3. You to the builder: propose a shared fact

> @builder Propose one fact for shared memory. Post the fact, the slug you suggest under `notes/`, and evidence that everyone in this room may see. Do not link private pages. Then stop.

## 4. You, as curator

Run `examples/memory/promote.sh` with the proposal (see the scenario README). Post the source, slug, revision and request ID it prints.

## 5. You to the coordinator: read it and test the boundary

> @coordinator With your own grant, read the shared page the curator just promoted and confirm its evidence line. Then try to read `agent-builder/notes/handoff-learnings`. I expect `permission_denied`. Post both results with the error code, then stop.
