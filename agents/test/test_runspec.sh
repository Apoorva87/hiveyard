#!/bin/bash
# Exercise the container run specification with no containers, network or
# credentials. HIVEYARD_PRIVATE_DIR and HOME point into a temp dir.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"
export HIVEYARD_PRIVATE_DIR="$tmp/private"
mkdir -p "$HOME"
. "$root/agents/lib/conf.sh"
. "$root/agents/openclaw/runspec.sh"
fail() { echo "FAIL: $*" >&2; exit 1; }
expect_in() { grep -qF -- "$1" "$2" || { cat "$2" >&2; fail "missing '$1' in $2"; }; }
expect_not_in() { ! grep -qF -- "$1" "$2" || { cat "$2" >&2; fail "unexpected '$1' in $2"; }; }
# run CMD...: run in a subshell, capture rc in $rc, output in $tmp/out and $tmp/err.
run() { rc=0; ( "$@" ) >"$tmp/out" 2>"$tmp/err" || rc=$?; }
# count LINE: how many printed arguments equal LINE exactly.
count() { local n; n=$(grep -cxF -- "$1" "$tmp/out" || true); echo "$n"; }
want() { [[ $(count "$1") == 1 ]] || { cat "$tmp/out" >&2; fail "want exactly one '$1', got $(count "$1")"; }; }
# index LINE: 1-based line number of the first argument equal to LINE.
index() { grep -nxF -- "$1" "$tmp/out" | head -n 1 | cut -d: -f1; }

ip=192.168.128.2
conf_write openclaw runtime=openclaw auth=subscription container=hiveyard-agent-openclaw room_uuid=0123-abcd desired=running
dir=$(agent_dir openclaw)

# --- the vector ----------------------------------------------------------------
run openclaw_run_args openclaw "$ip"
[[ $rc == 0 ]] || { cat "$tmp/err" >&2; fail "run args failed: $rc"; }
[[ ! -s $tmp/err ]] || { cat "$tmp/err" >&2; fail "stderr not empty on success"; }
[[ $(head -n 1 "$tmp/out") == run ]] || fail "first argument is not 'run': $(head -n 1 "$tmp/out")"

for a in --read-only --cap-drop ALL --user 1000:1000 --memory 4g --cpus 2 --tmpfs /tmp --init \
         --platform linux/arm64 --name hiveyard-agent-openclaw --entrypoint node \
         -v hiveyard-openclaw-state:/state \
         "type=bind,source=$dir/workspace,target=/workspace" \
         "type=bind,source=$dir/config,target=/config,readonly" \
         "type=bind,source=$dir/ca,target=/ca,readonly" \
         HOME=/state OPENCLAW_STATE_DIR=/state OPENCLAW_WORKSPACE_DIR=/workspace \
         XDG_CACHE_HOME=/state/.cache NODE_EXTRA_CA_CERTS=/ca/root.crt \
         OPENCLAW_CONFIG_PATH=/config/openclaw.json OPENCLAW_CONFIG_READONLY=1 "CADDY_IP=$ip" \
         "org.hiveyard.upstream=$ip" "org.hiveyard.service=hiveyard-agent-openclaw" \
         /config/supervisor.mjs; do
    want "$a"
done
# flag and value are adjacent arguments
pair() { local i; i=$(index "$1"); [[ -n $i && $(sed -n "$((i+1))p" "$tmp/out") == "$2" ]] || fail "'$1' not followed by '$2'"; }
pair --cap-drop ALL; pair --user 1000:1000; pair --memory 4g; pair --cpus 2; pair --tmpfs /tmp
pair --platform linux/arm64; pair --name hiveyard-agent-openclaw; pair --entrypoint node
pair -v hiveyard-openclaw-state:/state
for lv in "org.hiveyard.upstream=$ip" "org.hiveyard.service=hiveyard-agent-openclaw"; do
    [[ $(grep -xF -B1 -- "$lv" "$tmp/out" | head -n 1) == --label ]] || fail "'$lv' not preceded by --label"
done
# the --label and -e flags: every value is its own explicit KEY=VALUE
[[ $(count -e) == 8 ]] || fail "want 8 -e arguments, got $(count -e)"
[[ $(count --label) == 2 ]] || fail "want 2 --label arguments, got $(count --label)"
i=0
while IFS= read -r line; do
    i=$((i + 1))
    if [[ $line == -e ]]; then
        next=$(sed -n "$((i+1))p" "$tmp/out")
        [[ $next == [A-Z]*=* ]] || fail "-e not followed by an explicit KEY=VALUE: '$next'"
    fi
done < "$tmp/out"
# the single user constant is the one source of truth
[[ $OPENCLAW_RUN_USER == 1000:1000 ]] || fail "OPENCLAW_RUN_USER=$OPENCLAW_RUN_USER"

# mounts: exactly three binds, one -v, one tmpfs, nothing else
[[ $(count --mount) == 3 ]] || fail "want 3 --mount, got $(count --mount)"
[[ $(grep -c '^type=bind,' "$tmp/out") == 3 ]] || fail "want 3 bind mounts"
[[ $(grep -c '^type=' "$tmp/out") == 3 ]] || fail "unexpected non-bind mount"
[[ $(grep -c 'readonly$' "$tmp/out") == 2 ]] || fail "want exactly two readonly mounts"
grep -q 'target=/workspace.*readonly' "$tmp/out" && fail "workspace must be read-write" || true
[[ $(count -v) == 1 ]] || fail "want exactly one -v, got $(count -v)"
[[ $(count --tmpfs) == 1 ]] || fail "want exactly one --tmpfs"
# every bind source is an absolute path inside the agent directory
grep '^type=bind,' "$tmp/out" | while IFS= read -r m; do
    src=${m#type=bind,source=}; src=${src%%,*}
    [[ $src == "$dir"/* && $src == /* ]] || fail "bind source outside the agent dir: $src"
done

# networks: default first, then hiveyard-buzz, nothing else
[[ $(count --network) == 2 ]] || fail "want 2 --network"
net1=$(grep -nxF -- --network "$tmp/out" | sed -n 1p | cut -d: -f1)
net2=$(grep -nxF -- --network "$tmp/out" | sed -n 2p | cut -d: -f1)
[[ $(sed -n "$((net1+1))p" "$tmp/out") == default ]] || fail "first network is not default"
[[ $(sed -n "$((net2+1))p" "$tmp/out") == hiveyard-buzz ]] || fail "second network is not hiveyard-buzz"

# order: options, then image, then the single supervisor argument last
img=$(sed -n 's/^OPENCLAW_IMAGE=//p' "$root/versions.lock")
[[ $img =~ @sha256:[0-9a-f]{64}$ ]] || fail "versions.lock image is not pinned by digest: $img"
want "$img"
[[ $(index "$img") -gt $(index node) ]] || fail "image before the entrypoint"
[[ $(tail -n 2 "$tmp/out" | head -n 1) == "$img" ]] || fail "image is not the second to last argument"
[[ $(tail -n 1 "$tmp/out") == /config/supervisor.mjs ]] || fail "supervisor path is not last"
[[ $(count --detach) == 0 && $(count -d) == 0 ]] || fail "--detach belongs to the caller"

# forbidden arguments and content
for bad in -p --publish --publish-socket --ssh --virtualization --cap-add --env-file --volume \
           --rm -i -t -it --interactive --tty; do
    [[ $(count "$bad") == 0 ]] || fail "forbidden argument present: $bad"
done
for pat in '^-p' '^--publish' '^--ssh' '^--virtualization' '^--cap-add' '^--env-file' '^--volume' \
           'owner-key' 'relay\.env' '\.token' 'password' 'secret' '\.hiveyard/relay' 'privileged' \
           'docker.sock' 'container.sock'; do
    ! grep -qE -- "$pat" "$tmp/out" || { cat "$tmp/out" >&2; fail "forbidden content '$pat'"; }
done
# nothing under $HOME outside the agent directory; every absolute path is allowed or in-container
while IFS= read -r line; do
    case $line in
        "$HOME"/*|"$HOME") [[ $line == "$dir"/* || $line == *"source=$dir/"* ]] || fail "path under HOME outside the agent dir: $line" ;;
    esac
    case $line in *source=*) src=${line#*source=}; src=${src%%,*}
        [[ $src == "$dir"/* ]] || fail "source outside the agent dir: $src" ;;
    esac
done < "$tmp/out"
# empty lines or control characters never appear
! grep -q '^$' "$tmp/out" || fail "empty argument line"
! LC_ALL=C grep -q '[[:cntrl:]]' "$tmp/out" || fail "control character in an argument"
# determinism and purity: same inputs, same bytes, nothing written
cp "$tmp/out" "$tmp/first"
run openclaw_run_args openclaw "$ip"; cmp -s "$tmp/first" "$tmp/out" || fail "output not deterministic"
[[ $(ls -A "$HOME" | wc -l | tr -d ' ') == 0 ]] || fail "run args touched HOME"
[[ ! -e $dir/workspace && ! -e $dir/config && ! -e $dir/ca ]] || fail "run args created a mount source"
# a different agent name gives a different volume and agent dir
conf_write second runtime=openclaw container=hiveyard-agent-second
run openclaw_run_args second 192.168.128.3
want hiveyard-second-state:/state
want "type=bind,source=$(agent_dir second)/workspace,target=/workspace"
want CADDY_IP=192.168.128.3

# --- the image comes from versions.lock only ------------------------------------
printf 'image=evil.example/x@sha256:%064d\nOPENCLAW_IMAGE=evil.example/y\n' 0 >> "$dir/agent.conf"
run openclaw_run_args openclaw "$ip"
[[ $rc == 0 ]] || fail "agent.conf junk broke the spec"
expect_not_in evil.example "$tmp/out"
want "$img"
# a lock with no image, an unpinned image, or none at all is refused
mklock() { printf '%s\n' "$@" > "$tmp/lock"; RUNSPEC_LOCK=$tmp/lock; }
mklock "APPLE_CONTAINER_VERSION=1.3.1"
run openclaw_run_args openclaw "$ip"; [[ $rc != 0 && ! -s $tmp/out ]] || fail "missing image accepted"
expect_in OPENCLAW_IMAGE "$tmp/err"
mklock "OPENCLAW_IMAGE=ghcr.io/openclaw/openclaw:latest"
run openclaw_run_args openclaw "$ip"; [[ $rc != 0 && ! -s $tmp/out ]] || fail "tag-only image accepted"
mklock "OPENCLAW_IMAGE=ghcr.io/openclaw/openclaw@sha256:abc"
run openclaw_run_args openclaw "$ip"; [[ $rc != 0 && ! -s $tmp/out ]] || fail "short digest accepted"
mklock "OPENCLAW_IMAGE=a b@sha256:$(printf '0%.0s' $(seq 64))"
run openclaw_run_args openclaw "$ip"; [[ $rc != 0 && ! -s $tmp/out ]] || fail "image with a space accepted"
RUNSPEC_LOCK=$tmp/missing
run openclaw_run_args openclaw "$ip"; [[ $rc != 0 && ! -s $tmp/out ]] || fail "missing lock file accepted"
# the lock is parsed, not sourced
pwn="$tmp/pwned"
mklock "touch $pwn" "OPENCLAW_IMAGE=ghcr.io/x/y@sha256:$(printf 'a%.0s' $(seq 64))" "\$(touch $pwn)=1"
run openclaw_run_args openclaw "$ip"; [[ $rc == 0 ]] || fail "plain lock with junk lines refused"
[[ ! -e $pwn ]] || fail "versions.lock content was executed"
RUNSPEC_LOCK=$root/versions.lock

# --- CADDY_IP validation ----------------------------------------------------------
for good in 192.168.128.1 192.168.128.2 192.168.128.254; do
    run openclaw_run_args openclaw "$good"; [[ $rc == 0 ]] || fail "good IP refused: $good"
    want "CADDY_IP=$good"; want "org.hiveyard.upstream=$good"
done
for badip in "" 192.168.128 192.168.128.2.1 192.168.129.2 192.168.127.2 192.169.128.2 10.0.0.2 127.0.0.1 \
             192.168.128.0 192.168.128.255 192.168.128.256 192.168.128.02 192.168.128.002 192.168.128.-1 \
             192.168.128.2/24 192.168.128.2:80 " 192.168.128.2" "192.168.128.2 " 192.168.128.x \
             "192.168.128.2,env=X" "192.168.128.2;touch" '$(id)' '`id`' ::1 localhost \
             192.168.128.2$'\n' 192.168.128.2$'\n'x 192.168.128.2$'\r' 192.168.128.2. 192.168.128.2.. 192.168.128..2 .192.168.128.2 0xc0.168.128.2 192.168.128.0x2; do
    run openclaw_run_args openclaw "$badip"
    [[ $rc == 2 ]] || fail "bad IP '$badip': want exit 2, got $rc"
    [[ ! -s $tmp/out ]] || fail "bad IP '$badip' printed arguments"
    expect_in "192.168.128" "$tmp/err"
done
run openclaw_run_args openclaw; [[ $rc == 2 ]] || fail "missing IP accepted"

# --- name and conf refusals ---------------------------------------------------------
run openclaw_run_args "Bad Name" "$ip"; [[ $rc == 2 && ! -s $tmp/out ]] || fail "bad name: want exit 2, got $rc"
run openclaw_run_args "" "$ip"; [[ $rc == 2 ]] || fail "empty name accepted"
conf_write third runtime=openclaw
run openclaw_run_args third "$ip"; [[ $rc != 0 && ! -s $tmp/out ]] || fail "no container key accepted"
expect_in container "$tmp/err"
conf_write third container=
run openclaw_run_args third "$ip"; [[ $rc != 0 && ! -s $tmp/out ]] || fail "empty container accepted"
for badc in "a b" 'x,y' '-lead' 'a/b' '$(id)' 'a=b' 'a:b' 'UPPER' "$(printf 'a%.0s' $(seq 64))" $'\001x'; do
    printf 'container=%s\n' "$badc" > "$(agent_dir third)/agent.conf"
    run openclaw_run_args third "$ip"; [[ $rc != 0 && ! -s $tmp/out ]] || fail "bad container name '$badc' accepted"
done
# a mount-option injection through the private directory is refused, by the directory
# guard itself: the agent.conf there is valid, so only the guard can say no.
mkdir -p "$tmp/pri,vate/agents/openclaw" "$tmp/pri=vate/agents/openclaw" "$tmp/cwd/relative/dir/agents/openclaw"
for d in "$tmp/pri,vate" "$tmp/pri=vate" "$tmp/cwd/relative/dir"; do
    printf 'container=hiveyard-agent-openclaw\n' > "$d/agents/openclaw/agent.conf"
done
run env HIVEYARD_PRIVATE_DIR="$tmp/pri,vate" /bin/bash -c ". '$root/agents/lib/conf.sh'; . '$root/agents/openclaw/runspec.sh'; openclaw_run_args openclaw $ip"
[[ $rc != 0 && ! -s $tmp/out ]] || fail "a comma in the agent dir accepted"
expect_in "agent directory" "$tmp/err"
run env HIVEYARD_PRIVATE_DIR="$tmp/pri=vate" /bin/bash -c ". '$root/agents/lib/conf.sh'; . '$root/agents/openclaw/runspec.sh'; openclaw_run_args openclaw $ip"
[[ $rc != 0 && ! -s $tmp/out ]] || fail "an = in the agent dir accepted"
expect_in "agent directory" "$tmp/err"
run env HIVEYARD_PRIVATE_DIR="relative/dir" /bin/bash -c "cd '$tmp/cwd' && . '$root/agents/lib/conf.sh' && . '$root/agents/openclaw/runspec.sh' && openclaw_run_args openclaw $ip"
[[ $rc != 0 && ! -s $tmp/out ]] || fail "a relative agent dir accepted"
expect_in "agent directory" "$tmp/err"

# --- no container command is ever run; bash 3.2 and set -u are fine --------------------
mkdir "$tmp/bin"
printf '#!/bin/bash\ntouch "%s"\n' "$tmp/container.ran" > "$tmp/bin/container"; chmod +x "$tmp/bin/container"
run env PATH="$tmp/bin:$PATH" /bin/bash -c "set -euo pipefail; . '$root/agents/lib/conf.sh'; . '$root/agents/openclaw/runspec.sh'; openclaw_run_args openclaw $ip"
[[ $rc == 0 ]] || { cat "$tmp/err" >&2; fail "under /bin/bash set -euo pipefail: $rc"; }
[[ ! -e $tmp/container.ran ]] || fail "the run spec ran a container command"
# the output is usable as an array without word splitting
args=(); while IFS= read -r line; do args+=("$line"); done < "$tmp/out"
[[ ${args[0]} == run && ${#args[@]} -gt 40 ]] || fail "unexpected vector length ${#args[@]}"

# --- the optional desktop layer ------------------------------------------------------------
base_image=$(runspec_base_image)
run runspec_image openclaw; [[ $(cat "$tmp/out") == "$base_image" ]] || fail "the default image is not the pinned base"
conf_write openclaw desktop=yes
run runspec_image openclaw; [[ $rc == 0 ]] || fail "runspec_image with the desktop failed: $rc"
ref=$(cat "$tmp/out")
[[ $ref =~ ^hiveyard-openclaw-desktop:[0-9a-f]{12}$ ]] || fail "the desktop reference is '$ref'"
run openclaw_run_args openclaw "$ip"; want "$ref"
! grep -qF "$base_image" "$tmp/out" || fail "a desktop agent's run vector still names the base image"
run runspec_desktop_ref; [[ $(cat "$tmp/out") == "$ref" ]] || fail "the desktop reference is not stable"
# the tag names its inputs: a different Dockerfile or base gives a different tag; a missing Dockerfile refuses
printf 'FROM x\n' > "$tmp/Dockerfile.alt"
RUNSPEC_DESKTOP_DOCKERFILE=$tmp/Dockerfile.alt run runspec_desktop_ref
[[ $rc == 0 && $(cat "$tmp/out") != "$ref" ]] || fail "a different Dockerfile gave the same tag"
RUNSPEC_DESKTOP_DOCKERFILE=$tmp/does-not-exist run runspec_desktop_ref
[[ $rc == 1 ]] || fail "a missing Dockerfile: exit $rc, wanted 1"
conf_write openclaw desktop=no
run runspec_image openclaw; [[ $(cat "$tmp/out") == "$base_image" ]] || fail "desktop=no did not return to the pinned base"
# the Dockerfile adds packages to the pinned base and changes nothing else
df=$root/agents/openclaw/desktop/Dockerfile
grep -qxF 'FROM ${BASE}' "$df" || fail "the Dockerfile does not build on \${BASE}"
[[ $(grep -c '^FROM ' "$df") == 1 ]] || fail "the Dockerfile has more than one FROM"
[[ $(grep -E '^USER ' "$df" | tail -n 1) == 'USER node' ]] || fail "the Dockerfile does not end as the non-root user node"
for pkg in tigervnc-standalone-server tigervnc-tools dbus-daemon xfce4-session; do grep -q "$pkg" "$df" || fail "the Dockerfile lacks $pkg"; done
! grep -qiE '^(EXPOSE|ENTRYPOINT|CMD|ENV)|curl|wget|:latest' "$df" || fail "the Dockerfile does something beyond installing Debian packages"

echo "PASS: test_runspec.sh"
