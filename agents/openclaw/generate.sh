#!/bin/bash
# Generate the read-only inputs of a contained OpenClaw agent.
#
#   generate.sh NAME ROOM_UUID
#
# Writes, under the agent directory (see agents/lib/conf.sh):
#   config/openclaw.json   rendered from openclaw.seed.json with jq
#   config/supervisor.mjs  copy of the container entrypoint
#   config/probe.mjs       copy of the containment check's probe (agents/check.sh)
#   ca/root.crt            copy of the PUBLIC relay CA
#   config/buzz-auth-tag.json  only with siblings=yes in agent.conf: a checked copy of the
#                          owner's proof, <agent dir>/owner-proof.json (see "Same-owner sibling")
# and creates workspace/ (0700) if absent; an existing workspace is not touched.
# config/ and ca/ are 0700 and their files 0600 (the container user sees the
# virtiofs bind mounts as its own). Rerunning rewrites the same files and keeps
# the gateway token.
#
# relay.env also holds relay secrets: it is never sourced, and only the two keys
# HIVEYARD_RELAY_HOST and RELAY_OWNER_PUBKEY are read, by a fixed-key line parser.
# No private key or other secret is written to a generated file. The gateway token
# is a local gateway auth token, not a model or owner credential.
# Exit 2 for bad arguments; 1 for a refusal or an environment problem.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$here/../lib/conf.sh"

ROOM_PATTERN='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
OWNER_PATTERN='^[0-9a-f]{64}$'
TOKEN_PATTERN='^[0-9a-f]{48}$'
SEED=$here/openclaw.seed.json

name=${1-}
room=${2-}
if [[ $# -ne 2 ]]; then
    report fail generate "usage: generate.sh NAME ROOM_UUID" >&2
    exit 2
fi
validate_name "$name"
if ! (LC_ALL=C; [[ $room =~ $ROOM_PATTERN ]]); then
    report fail generate "ROOM_UUID must be a lowercase UUID (8-4-4-4-12 hex)" >&2
    exit 2
fi

for tool in jq openssl; do
    command -v "$tool" >/dev/null 2>&1 || { report fail generate "$tool is required but not installed" >&2; exit 1; }
done

# --- the relay's public facts ---------------------------------------------------
relay_state=${HIVEYARD_RELAY_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/hiveyard/relay}
relay_env=$relay_state/relay.env
if [[ ! -f $relay_env ]]; then
    report fail generate "no relay configuration at $relay_env; initialise the relay first" >&2
    exit 1
fi
relay_host=""
owner=""
while IFS= read -r line || [[ -n $line ]]; do
    case $line in
        HIVEYARD_RELAY_HOST=*) relay_host=${line#HIVEYARD_RELAY_HOST=} ;;
        RELAY_OWNER_PUBKEY=*) owner=${line#RELAY_OWNER_PUBKEY=} ;;
    esac
done < "$relay_env"
unset line

if [[ $relay_host != localhost ]]; then
    report fail generate "stage 1 supports only a relay whose HIVEYARD_RELAY_HOST is 'localhost' (found '$(narrate_clean "$relay_host")'): the agent reaches the relay as wss://localhost:8443 through a forwarder, and the relay certificate must match that name" >&2
    exit 1
fi
if ! (LC_ALL=C; [[ $owner =~ $OWNER_PATTERN ]]); then
    report fail generate "RELAY_OWNER_PUBKEY in relay.env is missing or is not 64 lowercase hex characters" >&2
    exit 1
fi
if [[ ! -f $relay_state/root.crt || -L $relay_state/root.crt ]]; then
    report fail generate "the relay CA $relay_state/root.crt is missing or is not a regular file" >&2
    exit 1
fi

# --- directories ----------------------------------------------------------------
dir=$(agent_dir "$name")
config=$dir/config
ca=$dir/ca
for d in "$dir" "$config" "$ca"; do
    if [[ -L $d || ( -e $d && ! -d $d ) ]]; then
        report fail generate "$d is a symlink or not a directory; refused" >&2
        exit 1
    fi
done
(umask 077; mkdir -p "$config" "$ca")
chmod 700 "$dir" "$config" "$ca"
ensure_workspace "$name" >/dev/null

# put DEST: write stdin to DEST atomically, mode 0600, no temporary file left behind.
put() {
    local dest=$1 tmp
    tmp=$(umask 077; mktemp "$(dirname "$dest")/.$(basename "$dest").XXXXXX")
    if cat > "$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$dest"; then return 0; fi
    rm -f "$tmp"
    return 1
}

# --- the gateway token: keep a valid existing one ---------------------------------
token=""
if [[ -f $config/openclaw.json && ! -L $config/openclaw.json ]]; then
    token=$(jq -r '.gateway.auth.token // empty | select(type == "string")' "$config/openclaw.json" 2>/dev/null || true)
fi
if ! (LC_ALL=C; [[ $token =~ $TOKEN_PATTERN ]]); then
    token=$(openssl rand -hex 24)
fi

# --- render and install ---------------------------------------------------------
# The token goes in through the environment, not jq's argument list.
rendered=$(GATEWAY_TOKEN=$token jq --arg owner "$owner" --arg room "$room" '
    .gateway.auth.token = $ENV.GATEWAY_TOKEN
    | .channels.buzz.groupAllowFrom = [$owner]
    | .channels.buzz.groups = {($room): {requireMention: false}}
    | .channels.buzz.defaultTo = $room' "$SEED")
# Both the gateway and the Mac viewer attach to one authenticated TigerVNC session.
if [[ $(conf_read "$name" desktop 2>/dev/null || true) == yes ]]; then
    password=$config/desktop-password
    [[ ! -L $password ]] || { report fail generate "refusing a symlink for the desktop password" >&2; exit 1; }
    if [[ ! -e $password ]]; then
        openssl rand -base64 6 | tr -d '\n' | put "$password"
    fi
    [[ -f $password && $(wc -c < "$password") -eq 8 ]] || { report fail generate "invalid desktop password file" >&2; exit 1; }
    chmod 600 "$password"
    put "$config/start-desktop.sh" < "$here/desktop/start.sh"
    rendered=$(jq '.desktop = {host: {enabled: true, managed: false, port: 5900, passwordFile: "/config/desktop-password"}}' <<< "$rendered")
else
    rm -f "$config/start-desktop.sh" "$config/desktop-password"
fi
# --- same-owner sibling: the owner's proof and the agents it may hear -------------------
# With siblings=yes the bot attaches the owner's proof (a NIP-OA auth tag the owner made in
# Buzz for the bot's public key) to every event it signs, so the owner's Buzz agents treat it
# as one of the owner's agents, and it admits messages from the allow_from keys as well as
# from the owner. The proof is checked (shape and owner) and copied, never shown.
proof_src=$dir/owner-proof.json
proof=$config/buzz-auth-tag.json
siblings_note="no owner proof"
if [[ $(conf_read "$name" siblings 2>/dev/null || true) == yes ]]; then
    allow=$(conf_read "$name" allow_from 2>/dev/null || true)
    if [[ -z $allow ]]; then
        report fail generate "siblings=yes needs allow_from (the agents' public keys) in agent.conf" >&2
        exit 1
    fi
    if [[ -L $proof_src || ! -f $proof_src ]]; then
        report fail generate "siblings=yes needs the owner's proof as a regular file at $proof_src (made in Buzz: Settings > Buzz > Security > Authorize external identity, for the bot's public key)" >&2
        exit 1
    fi
    if ! jq -e --arg owner "$owner" 'type == "array" and length == 4 and all(.[]; type == "string")
            and .[0] == "auth" and .[1] == $owner and (.[3] | test("^[0-9a-f]{128}$"))' "$proof_src" >/dev/null 2>&1; then
        report fail generate "$proof_src is not an owner proof from this relay's owner: expected [\"auth\", <owner public key>, <conditions>, <128-hex signature>] (its content is not shown)" >&2
        exit 1
    fi
    jq -c . "$proof_src" | put "$proof"
    rendered=$(jq --arg allow "$allow" '
        .secrets.providers.buzzauth = {source: "file", path: "/config/buzz-auth-tag.json", mode: "singleValue"}
        | .channels.buzz.authTag = {source: "file", provider: "buzzauth", id: "value"}
        | .channels.buzz.groupAllowFrom = ([.channels.buzz.groupAllowFrom[], ($allow | split(",")[])]
            | reduce .[] as $k ([]; if index([$k]) then . else . + [$k] end))' <<< "$rendered")
    siblings_note="owner proof attached; also admits $(tr -cd , <<< "$allow" | wc -c | awk '{print $1 + 1}') agent key(s)"
else
    rm -f "$proof"
fi
# --- the owner's DM with the bot: listened to like the room --------------------------------
# OpenClaw's Buzz plugin subscribes to every configured channel ID that is not archived, and
# does not tell rooms from DMs, so the DM is one more entry in groups.
dm=$(conf_read "$name" dm_channel 2>/dev/null || true)
if [[ -n $dm && $dm != none ]]; then
    if [[ $dm == "$room" ]]; then
        report fail generate "dm_channel is the agent's room $room; it must be the owner's DM with the bot" >&2
        exit 1
    fi
    rendered=$(jq --arg dm "$dm" '.channels.buzz.groups[$dm] = {requireMention: false}' <<< "$rendered")
fi
printf '%s\n' "$rendered" | put "$config/openclaw.json"
put "$config/supervisor.mjs" < "$here/supervisor.mjs"
put "$config/probe.mjs" < "$here/probe.mjs"
put "$ca/root.crt" < "$relay_state/root.crt"

report pass generate "wrote config/ and ca/ for '$name' (room $room, owner key from relay.env, no secrets copied; $siblings_note)"
