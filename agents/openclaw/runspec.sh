#!/bin/bash
# The container run specification for a contained OpenClaw agent. Pure: it reads
# agent.conf and versions.lock and prints; it runs no container command and
# writes nothing.
#
#   openclaw_run_args NAME CADDY_IP   print the `container run` argument vector, one
#                                     argument per line (no --detach: the caller adds it)
#
# Values follow the Task 0 spike (docs/superpowers/specs/2026-11-26-contained-openclaw-agent-spike.md):
# the first --network gets the default route and DNS, so `default` comes first.
# Exit 2 for a bad NAME or CADDY_IP; status 1 for a missing or malformed configuration.
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/agents/lib/conf.sh"

RUNSPEC_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
RUNSPEC_LOCK=$RUNSPEC_ROOT/versions.lock
# One source of truth for the container user: --user here, and `container exec --user`
# in the dispatcher (AGENT_RUN_USER for agents/auth/subscription.sh).
OPENCLAW_RUN_USER=1000:1000
OPENCLAW_SUPERVISOR=/config/supervisor.mjs
# The Gateway listens here, on the container's own loopback only (agents/agent view reaches it
# through `container exec`; nothing is published).
OPENCLAW_GATEWAY_PORT=18789
RUNSPEC_SUBNET_PREFIX=192.168.128
RUNSPEC_CONTAINER_PATTERN='^[a-z0-9][a-z0-9_.-]{0,62}$'
RUNSPEC_IMAGE_PATTERN='^[a-z0-9][a-z0-9./_-]*@sha256:[0-9a-f]{64}$'

# The base image is read from versions.lock by parsing, never by sourcing, and never from agent.conf.
runspec_base_image() {
    local line image=""
    if [[ ! -f $RUNSPEC_LOCK ]]; then
        report fail runspec "versions.lock not found at $RUNSPEC_LOCK" >&2
        return 1
    fi
    while IFS= read -r line || [[ -n $line ]]; do
        if [[ $line == OPENCLAW_IMAGE=* ]]; then image=${line#OPENCLAW_IMAGE=}; fi
    done < "$RUNSPEC_LOCK"
    if [[ -z $image ]]; then
        report fail runspec "OPENCLAW_IMAGE is not set in versions.lock" >&2
        return 1
    fi
    if ! (LC_ALL=C; [[ $image =~ $RUNSPEC_IMAGE_PATTERN ]]); then
        report fail runspec "OPENCLAW_IMAGE in versions.lock is not pinned by a sha256 digest" >&2
        return 1
    fi
    printf '%s\n' "$image"
}

# The optional desktop layer (agents/openclaw/desktop/Dockerfile) is built locally on the base
# image. Its tag names its inputs: the first 12 hex digits of the SHA-256 of the Dockerfile and the
# base image reference, so a changed Dockerfile or base builds (and runs) a different layer.
RUNSPEC_DESKTOP_DOCKERFILE=$RUNSPEC_ROOT/agents/openclaw/desktop/Dockerfile
runspec_desktop_ref() {
    local base hash
    base=$(runspec_base_image) || return 1
    if [[ ! -f $RUNSPEC_DESKTOP_DOCKERFILE ]]; then
        report fail runspec "the desktop Dockerfile $RUNSPEC_DESKTOP_DOCKERFILE is missing" >&2
        return 1
    fi
    hash=$({ cat "$RUNSPEC_DESKTOP_DOCKERFILE"; printf '%s\n' "$base"; } | shasum -a 256 | cut -c 1-12)
    printf 'hiveyard-openclaw-desktop:%s\n' "$hash"
}

# runspec_image [NAME]: the image the agent runs: the pinned base, or its desktop layer when
# agent.conf records desktop=yes.
runspec_image() {
    local name=${1-} want=""
    if [[ -n $name ]]; then want=$(conf_read "$name" desktop 2>/dev/null) || want=""; fi
    if [[ $want == yes ]]; then runspec_desktop_ref; else runspec_base_image; fi
}

# CADDY_IP must be a dotted IPv4 inside the hiveyard-buzz subnet, 192.168.128.0/24:
# four plain decimal octets (no leading zeros), host part 1 to 254.
runspec_validate_ip() {
    local value=${1-} a b c d rest octet
    local LC_ALL=C
    # Whole-string shape first: `read` would drop a trailing empty field ("1.2.3.4.").
    if ! [[ $value =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        report fail runspec "CADDY_IP must be an IPv4 address in $RUNSPEC_SUBNET_PREFIX.0/24 (the hiveyard-buzz subnet)" >&2
        exit 2
    fi
    IFS=. read -r a b c d rest <<< "$value"
    if [[ -n $rest || -z $d ]]; then
        report fail runspec "CADDY_IP must be an IPv4 address in $RUNSPEC_SUBNET_PREFIX.0/24 (the hiveyard-buzz subnet)" >&2
        exit 2
    fi
    for octet in "$a" "$b" "$c" "$d"; do
        if ! [[ $octet =~ ^(0|[1-9][0-9]{0,2})$ ]] || (( octet > 255 )); then
            report fail runspec "CADDY_IP must be an IPv4 address in $RUNSPEC_SUBNET_PREFIX.0/24 (the hiveyard-buzz subnet)" >&2
            exit 2
        fi
    done
    if [[ $a.$b.$c != "$RUNSPEC_SUBNET_PREFIX" ]] || (( d < 1 || d > 254 )); then
        report fail runspec "CADDY_IP is outside $RUNSPEC_SUBNET_PREFIX.0/24 (the hiveyard-buzz subnet)" >&2
        exit 2
    fi
}

openclaw_run_args() {
    local name=${1-} ip=${2-} dir container image
    validate_name "$name" || exit $?
    runspec_validate_ip "$ip"
    dir=$(agent_dir "$name") || exit $?
    # Mount sources are interpolated into a comma-separated --mount value.
    if [[ $dir != /* || $dir == *[,=[:cntrl:]]* ]]; then
        report fail runspec "agent directory '$(narrate_clean "$dir")' must be an absolute path without commas, '=' or control characters" >&2
        return 1
    fi
    container=$(conf_read "$name" container) || container=""
    if [[ -z $container ]]; then
        report fail runspec "agent.conf has no container name for '$name'; refusing to run" >&2
        return 1
    fi
    if ! (LC_ALL=C; [[ $container =~ $RUNSPEC_CONTAINER_PATTERN ]]); then
        report fail runspec "container name '$(narrate_clean "$container")' must match $RUNSPEC_CONTAINER_PATTERN" >&2
        return 1
    fi
    image=$(runspec_image "$name") || return 1

    printf '%s\n' \
        run \
        --name "$container" \
        --label "org.hiveyard.upstream=$ip" \
        --label "org.hiveyard.service=$container" \
        --platform linux/arm64 \
        --read-only \
        --cap-drop ALL \
        --user "$OPENCLAW_RUN_USER" \
        --memory 4g \
        --cpus 2 \
        --tmpfs /tmp \
        --init \
        --network default \
        --network hiveyard-buzz \
        -v "hiveyard-$name-state:/state" \
        --mount "type=bind,source=$dir/workspace,target=/workspace" \
        --mount "type=bind,source=$dir/config,target=/config,readonly" \
        --mount "type=bind,source=$dir/ca,target=/ca,readonly" \
        -e HOME=/state \
        -e OPENCLAW_STATE_DIR=/state \
        -e OPENCLAW_WORKSPACE_DIR=/workspace \
        -e XDG_CACHE_HOME=/state/.cache \
        -e NODE_EXTRA_CA_CERTS=/ca/root.crt \
        -e OPENCLAW_CONFIG_PATH=/config/openclaw.json \
        -e OPENCLAW_CONFIG_READONLY=1 \
        -e "CADDY_IP=$ip" \
        --entrypoint node \
        "$image" \
        "$OPENCLAW_SUPERVISOR"
}
