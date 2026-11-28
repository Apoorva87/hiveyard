#!/bin/sh
# Offline administration of one stopped team database. Run only on its private volume.
set -eu
umask 077
: "${GBRAIN_HOME:?set to the team volume root}"
secrets=${1:?private credential output directory}
mkdir -p "$secrets" "$GBRAIN_HOME/.hiveyard-setup"
marks="$GBRAIN_HOME/.hiveyard-setup"

gb() {
    if [ -n "${GBRAIN_BIN:-}" ]; then "$GBRAIN_BIN" "$@"
    else bun run /app/src/cli.ts "$@"; fi
}

if [ ! -f "$GBRAIN_HOME/.gbrain/config.json" ]; then
    gb init --pglite --no-embedding
fi
gb config set search.mcp_keyword_only true

# The CLI rejects duplicate source/member names. Fail on ambiguous partial setup.
for source in shared-core project-smoke agent-coordinator agent-builder agent-openclaw; do
    if [ ! -f "$marks/source-$source" ]; then
        gb sources add "$source" --no-federated
        touch "$marks/source-$source"
    fi
done
for member in coordinator builder openclaw; do
    if [ ! -f "$marks/member-$member" ]; then
        gb access member add "$member"
        touch "$marks/member-$member"
    fi
done

for role in coordinator builder shared-curator project-curator openclaw; do
    case $role in
        coordinator|builder) member=$role; sources="agent-$role,shared-core,project-smoke" ;;
        openclaw) member=openclaw; sources=agent-openclaw,shared-core ;;
        shared-curator) member=coordinator; sources=shared-core ;;
        project-curator) member=coordinator; sources=project-smoke ;;
    esac
    tokenfile="$secrets/$role.token"
    if [ ! -f "$marks/grant-$role" ]; then
        if [ -e "$tokenfile" ]; then
            echo "A $role credential already exists. Check that this credential directory belongs to this volume." >&2
            exit 1
        fi
        pending="$secrets/.$role.pending"
        if [ ! -s "$pending" ]; then
            report=$(mktemp "$secrets/.$role.mint.XXXXXX")
            # Keep interrupted mint output private so the owner can recover the token.
            gb auth create "hiveyard-$role" --member "$member" --sources "$sources" --scopes read,write > "$report"
            awk 'NF == 1 && $1 ~ /^gbrain_[[:alnum:]_-]+$/ {print $1; n++} END {exit n != 1}' "$report" > "$pending"
            rm "$report"
        fi
        gb auth rescope --token "hiveyard-$role" --operations get_page,put_page,search,get_write_request,whoami
        mv "$pending" "$tokenfile"
        touch "$marks/grant-$role"
    fi
    test -s "$tokenfile" || { echo "Missing private credential for $role. Use GBrain owner recovery." >&2; exit 1; }
done
touch "$marks/ready"
