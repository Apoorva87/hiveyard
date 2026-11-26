#!/bin/bash
set -euo pipefail
umask 077

here=$(cd "$(dirname "$0")" && pwd)
. "$here/images.lock"
state=${HIVEYARD_RELAY_STATE:-${XDG_STATE_HOME:-"$HOME/.local/state"}/hiveyard/relay}
net=hiveyard-buzz
label=org.hiveyard.service
services=(pg redis silo relay tls)

die() { echo "$*" >&2; exit 1; }
usage() { die "Usage: $0 {init-new|init OWNER_HEX_PUBLIC_KEY|up|down|check|status|logs {pg|redis|silo|relay|tls}}"; }
name() { echo "hiveyard-buzz-$1"; }

prepare_init() {
    mkdir -p "$state"
    local root physical_state
    root=$(cd "$here/../../.." && pwd -P)
    physical_state=$(cd "$state" && pwd -P)
    case "$physical_state/" in "$root/"*) die "Choose private relay storage outside the checkout." ;; esac
    [[ ! -e "$state/relay.env" ]] || die "Existing relay.env retained."
}

init() (
    [[ $1 =~ ^[0-9a-f]{64}$ && ! $1 =~ ^0+$ ]] || die "Supply the Buzz owner's lowercase hex public key."
    local host=${HIVEYARD_RELAY_HOST:-localhost}
    [[ $host =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] || die "Use a lowercase DNS hostname."
    prepare_init
    # The subshell owns this variable through EXIT, including an explicit die.
    draft=$(mktemp "$state/.relay.env.XXXXXX")
    trap 'rm -f -- "$draft"' EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    {
        echo "HIVEYARD_RELAY_HOST=$host"
        echo "RELAY_OWNER_PUBKEY=$1"
        for key in BUZZ_RELAY_PRIVATE_KEY BUZZ_GIT_HOOK_HMAC_SECRET POSTGRES_PASSWORD REDIS_PASSWORD BUZZ_S3_ACCESS_KEY BUZZ_S3_SECRET_KEY; do
            value=$(openssl rand -hex 32) || return 1
            echo "$key=$value"
        done
    } > "$draft"
    ln "$draft" "$state/relay.env" || die "Could not install relay.env. Existing credentials were retained."
    echo "Saved private operator configuration in $state/relay.env"
)

init_new() (
    prepare_init
    local key="$state/owner-key.txt" nak digest owner
    scratch=$(mktemp -d "$state/.owner.XXXXXX")
    trap 'rm -rf "$scratch"' EXIT
    if [[ -n ${HIVEYARD_NAK:-} ]]; then
        nak=$HIVEYARD_NAK
    else
        nak=$scratch/nak
        curl -fsS --retry 2 --proto '=https' --proto-redir '=https' -L \
            "https://github.com/fiatjaf/nak/releases/download/$NAK_VERSION/nak-nodb-$NAK_VERSION-darwin-arm64" -o "$nak"
    fi
    digest=$(shasum -a 256 "$nak")
    [[ ${digest%% *} == "$NAK_SHA256" ]] || die "Owner key utility checksum mismatch."
    if [[ $nak == "$scratch/nak" ]]; then chmod 700 "$nak"; fi
    if [[ ! -e $key ]]; then
        { "$nak" key generate | "$nak" encode nsec > "$scratch/owner-key.txt"; } 2>/dev/null ||
            die "Could not generate the owner key."
        ln "$scratch/owner-key.txt" "$key" || die "Owner key already exists. Retry to use it."
    fi
    [[ -f $key && ! -L $key && -O $key && $(stat -f '%Lp' "$key") == 600 ]] ||
        die "Expected a private owner-key.txt file owned by this user (mode 0600)."
    # An interrupted run reuses the existing import file. Keep keys off argv and terminal output.
    owner=$("$nak" key public < "$key" 2>/dev/null) || die "Could not derive the owner public key."
    init "$owner"
    echo "After starting and trusting the relay, use Buzz's file picker to import $key"
)

load_config() {
    [[ -r "$state/relay.env" ]] || die "Run init with the owner's Buzz public key first."
    . "$state/relay.env"
    export HIVEYARD_RELAY_HOST RELAY_OWNER_PUBKEY BUZZ_RELAY_PRIVATE_KEY BUZZ_GIT_HOOK_HMAC_SECRET
    export POSTGRES_PASSWORD REDIS_PASSWORD BUZZ_S3_ACCESS_KEY BUZZ_S3_SECRET_KEY
}

ip() { container inspect "$(name "$1")" | jq -er '.[0].status.networks[0].ipv4Address | split("/")[0]'; }

# Refuse an existing same-name container that another deployment owns.
owned_state() {
    local id
    id=$(name "$1")
    container list --all --format json | jq -er --arg id "$id" --arg label "$label" --arg service "$1" '
        map(select(.configuration.id == $id)) | if length == 0 then "absent"
        elif .[0].configuration.labels[$label] == $service then .[0].status.state
        else error("foreign container uses " + $id) end'
}

launch() {
    local service=$1 expected=$2 id status
    shift 2
    id=$(name "$service")
    status=$(owned_state "$service")
    case "$status" in
        running)
            container inspect "$id" | jq -e --arg expected "$expected" '.[0].configuration.labels["org.hiveyard.upstream"] == $expected' >/dev/null ||
                die "$id has different upstream addresses. Run down, then up."
            return ;;
        stopped) container delete "$id" ;;
        absent) ;;
        *) die "$id is $status. Inspect it before retrying." ;;
    esac
    container run --detach --name "$id" --label "$label=$service" --label "org.hiveyard.upstream=$expected" --network "$net" --platform linux/arm64 "$@"
}

ready() {
    local service=$1 count
    shift
    for ((count=0; count<90; count++)); do
        if container exec "$(name "$service")" "$@" >/dev/null 2>&1; then return; fi
        sleep 2
    done
    die "$service did not become ready. Use '$0 logs $service'."
}

up() {
    load_config
    container list >/dev/null
    container network inspect "$net" >/dev/null 2>&1 || container network create --internal "$net"
    container network inspect "$net" | jq -e '.[0].configuration.mode == "hostOnly"' >/dev/null ||
        die "Expected a host-only network named $net."
    for suffix in pg redis silo git tls-data tls-config; do
        volume=$(name "$suffix")
        container volume inspect "$volume" >/dev/null 2>&1 || container volume create "$volume"
    done
    launch pg local -e POSTGRES_USER=buzz -e POSTGRES_DB=buzz -e POSTGRES_PASSWORD \
        -e PGDATA=/var/lib/postgresql/data/pgdata -v "$(name pg):/var/lib/postgresql/data" "$BUZZ_POSTGRES_IMAGE"
    launch redis local -e REDIS_PASSWORD -v "$(name redis):/data" --entrypoint /bin/sh "$BUZZ_REDIS_IMAGE" \
        -ec 'exec /usr/local/bin/docker-entrypoint.sh redis-server --appendonly yes --requirepass "$REDIS_PASSWORD"'
    export MINIO_ROOT_USER=$BUZZ_S3_ACCESS_KEY MINIO_ROOT_PASSWORD=$BUZZ_S3_SECRET_KEY
    launch silo local -e MINIO_ROOT_USER -e MINIO_ROOT_PASSWORD -v "$(name silo):/data" "$BUZZ_SILO_IMAGE" \
        server /data --console-address :9001

    ready pg pg_isready -U buzz -d buzz
    ready redis sh -ec 'test "$(REDISCLI_AUTH=$REDIS_PASSWORD redis-cli ping)" = PONG'
    ready silo curl -fsS --max-time 3 http://127.0.0.1:9000/minio/health/live

    local pg_ip redis_ip silo_ip
    pg_ip=$(ip pg); redis_ip=$(ip redis); silo_ip=$(ip silo)
    export BUZZ_S3_ENDPOINT="http://$silo_ip:9000"
    container run --rm --network "$net" --platform linux/arm64 -e BUZZ_S3_ENDPOINT -e BUZZ_S3_ACCESS_KEY \
        -e BUZZ_S3_SECRET_KEY --entrypoint /bin/sh "$BUZZ_MC_IMAGE" -euc '
            mc alias set local "$BUZZ_S3_ENDPOINT" "$BUZZ_S3_ACCESS_KEY" "$BUZZ_S3_SECRET_KEY"
            mc mb --ignore-existing local/buzz-media
            mc anonymous set none local/buzz-media'

    # A fresh Apple ext4 volume can be root-owned. Prepare only its mount point.
    if [[ $(owned_state relay) != running ]]; then
        container run --rm --platform linux/arm64 --network "$net" --user 0:0 -v "$(name git):/data/git" \
            --entrypoint chown "$BUZZ_RELAY_IMAGE" 1000:1000 /data/git
    fi
    export DATABASE_URL="postgres://buzz:$POSTGRES_PASSWORD@$pg_ip:5432/buzz"
    export REDIS_URL="redis://:$REDIS_PASSWORD@$redis_ip:6379"
    local origin="https://$HIVEYARD_RELAY_HOST:8443"
    launch relay "$pg_ip,$redis_ip,$silo_ip" -v "$(name git):/data/git" -e BUZZ_BIND_ADDR=0.0.0.0:3000 -e BUZZ_HEALTH_PORT=8080 \
        -e DATABASE_URL -e REDIS_URL -e BUZZ_S3_ENDPOINT -e BUZZ_S3_ADDRESSING_STYLE=path \
        -e BUZZ_S3_BUCKET=buzz-media -e BUZZ_S3_ACCESS_KEY -e BUZZ_S3_SECRET_KEY \
        -e BUZZ_GIT_REPO_PATH=/data/git -e BUZZ_GIT_CONFORMANCE_PROBE=true -e BUZZ_AUTO_MIGRATE=true \
        -e RELAY_OWNER_PUBKEY -e BUZZ_RELAY_PRIVATE_KEY -e BUZZ_GIT_HOOK_HMAC_SECRET \
        -e BUZZ_MULTI_COMMUNITY_RELAY=false -e BUZZ_REQUIRE_AUTH_TOKEN=true -e BUZZ_REQUIRE_RELAY_MEMBERSHIP=true \
        -e BUZZ_ALLOW_NIP_OA_AUTH=true -e BUZZ_PUSH_ENABLED=false -e "RELAY_URL=wss://$HIVEYARD_RELAY_HOST:8443" \
        -e "BUZZ_MEDIA_BASE_URL=$origin/media" -e "BUZZ_MEDIA_SERVER_DOMAIN=$HIVEYARD_RELAY_HOST" \
        -e "BUZZ_CORS_ORIGINS=$origin" "$BUZZ_RELAY_IMAGE"
    ready relay curl -fsS --max-time 3 http://127.0.0.1:8080/_readiness
    local BUZZ_UPSTREAM
    BUZZ_UPSTREAM=$(ip relay)
    export BUZZ_UPSTREAM
    launch tls "$BUZZ_UPSTREAM" -e HIVEYARD_RELAY_HOST -e BUZZ_UPSTREAM -p 127.0.0.1:8443:8443 \
        -v "$here/Caddyfile:/etc/caddy/Caddyfile:ro" -v "$(name tls-data):/data" \
        -v "$(name tls-config):/config" "$BUZZ_CADDY_IMAGE"
    ready tls test -s /data/caddy/pki/authorities/local/root.crt
    local cert
    cert=$(mktemp "$state/.root.crt.XXXXXX")
    container exec "$(name tls)" cat /data/caddy/pki/authorities/local/root.crt > "$cert"
    # Linux's unprivileged smoke client only mounts this public certificate.
    chmod 644 "$cert"
    mv "$cert" "$state/root.crt"
    check
}

check() {
    load_config
    local url="https://$HIVEYARD_RELAY_HOST:8443/_readiness" tls_ip
    tls_ip=$(ip tls)
    local code
    code=$(curl --noproxy '*' -fsS --max-time 8 --retry 4 --retry-connrefused --cacert "$state/root.crt" \
        --resolve "$HIVEYARD_RELAY_HOST:8443:127.0.0.1" -o /dev/null -w '%{http_code}' "$url")
    [[ $code == 200 ]] || die "Mac readiness returned HTTP $code."
    code=$(container run --rm --platform linux/arm64 --network "$net" --entrypoint curl \
        -v "$state/root.crt:/tmp/hiveyard-root.crt:ro" "$BUZZ_RELAY_IMAGE" --noproxy '*' -fsS --max-time 8 \
        --cacert /tmp/hiveyard-root.crt --resolve "$HIVEYARD_RELAY_HOST:8443:$tls_ip" \
        -o /dev/null -w '%{http_code}' "$url")
    [[ $code == 200 ]] || die "Linux client readiness returned HTTP $code."
    echo "TLS readiness passed from the Mac and a Linux client on $net. Buzz origin: https://$HIVEYARD_RELAY_HOST:8443"
}

case ${1:-} in
    init-new) [[ $# == 1 ]] || usage; init_new ;;
    init) [[ $# == 2 ]] || usage; init "$2" ;;
    up) up ;;
    check) check ;;
    down)
        for s in tls relay silo redis pg; do
            current=$(owned_state "$s")
            if [[ $current == running ]]; then container stop --time 60 "$(name "$s")"; fi
        done ;;
    status)
        for s in "${services[@]}"; do
            current=$(owned_state "$s")
            printf '%-20s %s\n' "$(name "$s")" "$current"
        done ;;
    logs)
        case ${2:-} in pg|redis|silo|relay|tls) owned_state "$2" >/dev/null; container logs "$(name "$2")" ;; *) usage ;; esac ;;
    *) usage ;;
esac
