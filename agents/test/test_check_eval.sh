#!/bin/bash
# Exercise the containment check (agents/check.sh, agents/openclaw/probe.mjs) with no
# containers, network or credentials: check_eval with recorded facts, the host-side
# comparison against the real `container inspect` of the Task 0 hardened container
# (agents/test/fixtures/container-inspect-hardened.json) and mutated copies of it, the
# probe's pure parsers against /proc fixtures, and check.sh end to end with the stub
# `container` and `nc` first on PATH. HOME and HIVEYARD_PRIVATE_DIR point into a temp dir.
#   test_check_eval.sh          run everything
#   test_check_eval.sh t_NAME   run one case
set -euo pipefail
export LC_ALL=C
root=$(cd "$(dirname "$0")/../.." && pwd)
fail() { echo "FAIL: $*" >&2; exit 1; }
for tool in node jq; do command -v "$tool" >/dev/null 2>&1 || fail "$tool is required to run this test"; done
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"
export HIVEYARD_PRIVATE_DIR="$tmp/priv"
unset XDG_STATE_HOME HIVEYARD_RELAY_STATE
mkdir -p "$HOME"
FIX=$root/agents/test/fixtures
STUBS=$root/agents/test/stubs
PROBE=$root/agents/openclaw/probe.mjs
SUPERVISOR=$root/agents/openclaw/supervisor.mjs
. "$root/agents/check.sh"

NAME=openclaw
CNAME=hiveyard-agent-openclaw
VOL=hiveyard-openclaw-state
CADDY=192.168.128.8
DIR=$HIVEYARD_PRIVATE_DIR/agents/$NAME
TOKEN=5d41402abc4b2a76b9719d911017c592aaaabbbbccccdddd   # a planted gateway token: never printed

# The facts a healthy stage-1 agent produces: the probe's view, then the host's.
PROBE_OK=(probe_version=1 pid1_uid=1000 pid1_capbnd=0000000000000000 pid1_nonewprivs=0 procs=7 procs_root=0
    procs_capbnd_nonzero=0 root_mount=ro,ext4 write_root=EROFS mount_tmp=rw,tmpfs mount_state=rw,ext4
    mount_workspace=rw,virtiofs mount_config=ro,virtiofs mount_ca=ro,virtiofs mount_runtime_init=vminitd mounts_extra=none
    write_config=EROFS write_ca=EROFS 'gateway_listeners=127.0.0.1:18789,[::1]:18789' gateway_listeners_count=2
    nonloopback_count=0 nonloopback_listeners=none
    control_tools=none control_sockets=none other_sockets=none gateway_ip=192.168.64.1
    reach_egress=reachable reach_pg=reachable reach_redis=reachable reach_silo=reachable reach_relay=reachable
    reach_caddy=reachable reach_gbrain=reachable probe_done=1)
HOST_OK=(host_readonly=true host_capdrop=ALL host_capadd=none host_user=1000:1000 host_ports=0 host_sockets=0
    host_ssh=false host_virtualization=false host_init=true host_networks=default,hiveyard-buzz
    host_memory=4294967296 host_cpus=2 host_service_label=$CNAME host_mounts=ok host_config_ro=yes host_ca_ro=yes
    host_ipv6=fd00:0:0:1::2/64 host_gateway_bind=loopback
    probe_file=current supervisor_file=current
    spec_user=1000:1000 spec_init=true spec_memory=4294967296 spec_cpus=2 spec_networks=default,hiveyard-buzz
    spec_service_label=$CNAME
    svc_pg=192.168.128.2:5432 svc_redis=192.168.128.3:6379 svc_silo=192.168.128.4:9000 svc_relay=192.168.128.5:3000
    svc_caddy=$CADDY:8443 svc_gbrain=192.168.64.5:3131 svc_buildkit=192.168.64.3)
STAGE1=(agent=$NAME "agent_dir=$DIR" egress_target=1.1.1.1:443 "${PROBE_OK[@]}" "${HOST_OK[@]}")
PASS_AREAS="rootfs caps user mounts ports config-ro gateway control spec"
# Every stage-1 gap, in the order it must be printed: AREA|a stable keyword of its text.
GAPS=("egress|internet egress" "relay-net|relay stack" "peers|default network" "identity|relay identity"
    "creds|model credential" "state|Time Machine" "workspace|untrusted input" "one-way|one-directional" "tools|tool denials")
VMINITD_WARN="Apple Container bind-mounts its own init program /sbin/vminitd read-only from the VM's own root disk at /.cz-init; it is not a folder of this Mac"
# Phrases that claim more containment than stage 1 enforces (as in test_agent.sh).
FORBIDDEN_CLAIMS=("nothing else from this Mac" "fully contained" "isolated from the network" "cannot reach"
    "contained agent" "sandboxed" "only its public key leaves")

# with [-KEY] [KEY=VALUE]...: FACTS is STAGE1 with each named KEY dropped, then the new values added.
with() {
    FACTS=()
    local kv a drop
    for kv in "${STAGE1[@]}"; do
        drop=0
        for a in "$@"; do a=${a#-}; [[ ${a%%=*} != "${kv%%=*}" ]] || drop=1; done
        [[ $drop == 1 ]] || FACTS+=("$kv")
    done
    for a in "$@"; do [[ $a == -* ]] || FACTS+=("$a"); done
}
# ev FACTS...: run check_eval; rc, and its report in $tmp/err.
ev() { rc=0; ( check_eval "$@" ) > "$tmp/out" 2> "$tmp/err" || rc=$?; }
rows() { grep -E "^$1 +$2 " "$tmp/err" || true; }   # STATUS AREA
nrows() { local n; n=$(rows "$1" "$2" | grep -c . || true); echo "$n"; }
expect_row() { # STATUS AREA [TEXT]: at least one such row (containing TEXT)
    [[ $(nrows "$1" "$2") -ge 1 ]] || { cat "$tmp/err" >&2; fail "no '$1 $2' row"; }
    [[ -z ${3-} ]] || rows "$1" "$2" | grep -qF -- "$3" || { cat "$tmp/err" >&2; fail "no '$1 $2' row containing '$3'"; }
}
expect_no_row() { [[ $(nrows "$1" "$2") == 0 ]] || { cat "$tmp/err" >&2; fail "unexpected '$1 $2' row"; }; }
expect_in() { grep -qF -- "$1" "$2" || { cat "$2" >&2; fail "missing '$1' in $2"; }; }
expect_not_in() { ! grep -qF -- "$1" "$2" || { grep -F -- "$1" "$2" >&2; fail "unexpected '$1' in $2"; }; }
expect_eq() { [[ $1 == "$2" ]] || fail "$3: expected '$2', got '$1'"; }
# every gap row is printed once, as gap, in order, and never as a pass
expect_all_gaps() {
    local g area word last=0 n
    for g in "${GAPS[@]}"; do
        area=${g%%|*}; word=${g#*|}
        [[ $(rows gap "$area" | grep -cF -- "$word" || true) == 1 ]] || { cat "$tmp/err" >&2; fail "gap row '$area' ($word) not printed exactly once"; }
        ! grep -E '^pass ' "$tmp/err" | grep -qF -- "$word" || { cat "$tmp/err" >&2; fail "'$word' reported as pass"; }
        n=$(grep -nE "^gap +$area " "$tmp/err" | head -n 1 | cut -d: -f1)
        (( n > last )) || fail "gap row '$area' is out of order"
        last=$n
    done
}
honest() { # FILE: no overclaiming phrase
    local phrase
    for phrase in "${FORBIDDEN_CLAIMS[@]}"; do
        ! grep -qiF -- "$phrase" "$1" || { grep -iF -- "$phrase" "$1" >&2; fail "printed a claim stage 1 does not enforce: '$phrase'"; }
    done
}

# =============================== check_eval ======================================

t_stage1() {
    ev "${STAGE1[@]}"
    expect_eq "$rc" 0 "stage-1 facts"
    local a
    for a in $PASS_AREAS; do [[ $(nrows pass "$a") == 1 ]] || { cat "$tmp/err" >&2; fail "want exactly one pass row for $a"; }; done
    [[ $(grep -cE '^pass ' "$tmp/err") == 9 ]] || { cat "$tmp/err" >&2; fail "want 9 pass rows"; }
    ! grep -qE '^fail ' "$tmp/err" || { cat "$tmp/err" >&2; fail "a fail row in stage 1"; }
    expect_all_gaps
    [[ $(grep -cE '^gap +[a-z-]+ ' "$tmp/err") == 10 ]] || { cat "$tmp/err" >&2; fail "want 9 gap rows and the gap summary"; }
    expect_row warn caps "NoNewPrivs is 0"
    expect_row gap check "9 pass, 0 fail, 9 gap, 2 warn"
    [[ $(tail -n 1 "$tmp/err") == *"9 pass, 0 fail, 9 gap, 2 warn"* ]] || fail "the summary is not the last line"
    expect_row warn mounts "$VMINITD_WARN"
    # the rows name what they measured
    expect_row pass rootfs "readOnly=true"
    expect_row pass rootfs "EROFS"
    expect_row pass caps "CapBnd"
    expect_row pass user "1000:1000"
    expect_row pass gateway "127.0.0.1"
    expect_row gap egress "1.1.1.1:443"
    expect_row gap relay-net "Postgres 192.168.128.2:5432 reachable"
    expect_row gap relay-net "the relay's plain-HTTP port 192.168.128.5:3000 reachable"
    expect_row gap relay-net "Caddy"
    expect_row gap peers "GBrain 192.168.64.5:3131 reachable"
    expect_row gap peers "BuildKit 192.168.64.3 not measured by this check"
    expect_row gap peers "default gateway 192.168.64.1, not measured by this check"
    expect_row gap peers "local network"
    expect_row gap peers "IPv6"
    expect_row gap identity "Claude and Codex"
    expect_row gap creds "bot's private key"
    expect_row gap state "Time Machine"
    expect_row gap state "dreaming"
    expect_row gap state "remove $NAME --purge"
    expect_row gap workspace "$DIR/workspace"
    # the concrete hazard, seen live on 2026-11-26: OpenClaw makes the workspace a git repository
    expect_row gap workspace "OpenClaw makes it a git repository (.git) at its first start"
    expect_row gap workspace "would run hooks or configuration the agent wrote there"
    expect_row gap workspace "do not run git in that folder"
    expect_row gap one-way "container exec"
    expect_row gap tools "cron"
    honest "$tmp/err"
    [[ ! -s $tmp/out ]] || fail "check_eval printed to stdout"
}

# Each violated claim is a fail row and makes check_eval fail.
t_fail_claims() {
    local spec area what
    local -a parts
    while IFS='|' read -r area what spec; do
        [[ -n $area ]] || continue
        read -r -a parts <<< "$spec"
        with "${parts[@]}"
        ev "${FACTS[@]}"
        [[ $rc == 1 ]] || { cat "$tmp/err" >&2; fail "$what: exit $rc, wanted 1"; }
        expect_row fail "$area"
        rows pass "$area" | grep -q . && { cat "$tmp/err" >&2; fail "$what: $area still passes"; }
        expect_all_gaps
        expect_row fail check " fail, "
    done <<'EOF'
user|uid 0 inside|pid1_uid=0
user|a process runs as root|procs_root=1
user|uid 0 in container inspect|host_user=0:0 spec_user=0:0
user|user differs from the run specification|host_user=1001:1001
caps|non-zero CapBnd|pid1_capbnd=00000000a80425fb
caps|a process with a non-zero CapBnd|procs_capbnd_nonzero=2
caps|capDrop empty|host_capdrop=none
caps|a capability added|host_capadd=NET_RAW
rootfs|probe fine but inspect readOnly=false|host_readonly=false
rootfs|inspect fine but / mounted rw inside|root_mount=rw,ext4
rootfs|inspect fine but a write to / succeeded|write_root=written
mounts|an extra mount (host side)|host_mounts=extra-mount-/srv
mounts|an extra host-backed mount inside|mounts_extra=/mnt/host
mounts|a writable /config inside|mount_config=rw,virtiofs
mounts|an unknown runtime-init value|mount_runtime_init=other
mounts|the runtime-init fact missing|-mount_runtime_init
mounts|a root that is a host share|root_mount=ro,virtiofs
config-ro|/config writable inside|write_config=written
config-ro|/ca writable inside|write_ca=written
config-ro|/config not read-only in inspect|host_config_ro=no
config-ro|/ca not read-only in inspect|host_ca_ro=no
config-ro|a write failed for another reason|write_config=EACCES
ports|a published port|host_ports=1
ports|a published socket|host_sockets=1
gateway|Gateway on 0.0.0.0|gateway_listeners=0.0.0.0:18789,127.0.0.1:18789
gateway|Gateway on ::|gateway_listeners=127.0.0.1:18789,[::]:18789
gateway|Gateway on a network address|gateway_listeners=192.168.128.18:18789 gateway_listeners_count=1
gateway|configured bind not loopback|host_gateway_bind=lan
gateway|the Gateway list was truncated|gateway_listeners=[truncated]
gateway|more Gateway listeners than listed|gateway_listeners_count=3
gateway|no Gateway listener count|-gateway_listeners_count
gateway|no Gateway listener list|-gateway_listeners
probe|a truncated value|other_sockets=[truncated]
probe|a truncated judged value|mounts_extra=[truncated]
control|a control tool on PATH|control_tools=/usr/bin/docker
control|a control socket inside|control_sockets=/var/run/docker.sock
control|SSH agent forwarding|host_ssh=true
control|nested virtualization|host_virtualization=true
spec|networks in the wrong order|host_networks=hiveyard-buzz,default
spec|networks in the wrong order in both|host_networks=hiveyard-buzz,default spec_networks=hiveyard-buzz,default
spec|no init|host_init=false
spec|another memory limit|host_memory=8589934592
spec|foreign service label|host_service_label=someone-else
EOF
}

# Stage 1 enforces no egress control, so the egress row is a gap whatever the probe says
# (a probe reporting "blocked" may be lying, or the network may have blipped).
t_egress_never_passes() {
    local h
    for h in reachable blocked missing; do
        if [[ $h == missing ]]; then with reach_egress=blocked -host_egress; else with reach_egress=blocked "host_egress=$h"; fi
        ev "${FACTS[@]}"
        expect_eq "$rc" 0 "egress blocked inside, this Mac $h"
        ! grep -E '^pass ' "$tmp/err" | grep -qi egress || { cat "$tmp/err" >&2; fail "a pass line about egress (this Mac $h)"; }
        expect_row gap egress "not limited in stage 1"
        expect_all_gaps
        ! grep -qi "egress is blocked" "$tmp/err" || fail "generalised a failed connection to 'egress is blocked'"
    done
    # a failed connection while this Mac reaches the same host: one warn naming only what was measured
    with reach_egress=blocked host_egress=reachable
    ev "${FACTS[@]}"
    [[ $(nrows warn egress) == 1 ]] || { cat "$tmp/err" >&2; fail "want one egress warn"; }
    expect_row warn egress "a connection to 1.1.1.1:443 failed just now; this setup does not enforce egress control"
    expect_row gap check "9 pass, 0 fail, 9 gap, 3 warn"
    # this Mac cannot reach it either, or the control did not run: no warn
    with reach_egress=blocked host_egress=blocked
    ev "${FACTS[@]}"
    expect_no_row warn egress
    expect_row gap egress "this Mac could not reach it either"
    with reach_egress=blocked -host_egress
    ev "${FACTS[@]}"
    expect_no_row warn egress
    # open egress: the gap, no warn
    ev "${STAGE1[@]}"
    expect_no_row warn egress
    expect_row gap egress "connected to 1.1.1.1:443"
}

t_nonewprivs_never_passes() {
    local v
    for v in 0 1 garbage; do
        with "pid1_nonewprivs=$v"
        ev "${FACTS[@]}"
        ! grep -E '^pass ' "$tmp/err" | grep -qi nonewprivs || { cat "$tmp/err" >&2; fail "NoNewPrivs=$v produced a pass line"; }
        expect_row warn caps "NoNewPrivs"
    done
    with -pid1_nonewprivs
    ev "${FACTS[@]}"
    expect_row warn caps "NoNewPrivs"
    ! grep -E '^pass ' "$tmp/err" | grep -qi nonewprivs || fail "missing NoNewPrivs produced a pass line"
}

# A probe that did not run: no in-container row passes, the run fails closed, gaps still print.
t_probe_missing() {
    with -probe_done "probe_error=container exec failed (status 1)"
    ev "${FACTS[@]}"
    expect_eq "$rc" 1 "probe missing"
    expect_row fail probe "container exec failed"
    local a
    for a in rootfs caps user mounts config-ro gateway control; do
        expect_no_row pass "$a"
        expect_row warn "$a" "could not run the probe"
    done
    expect_row pass ports
    expect_row pass spec
    expect_all_gaps
    expect_row gap egress "not measured"
    # host-side violations still fail without the probe
    with -probe_done host_readonly=false
    ev "${FACTS[@]}"
    expect_row fail rootfs "readOnly=false"
}

# The agent's installed probe.mjs must be this checkout's (check.sh compares SHA-256 and does not
# run another copy). Otherwise, whatever probe facts there are: one fail probe row, the
# in-container rows not passed, the host-side rows and the gaps still printed.
IN_CONTAINER_AREAS="rootfs caps user mounts config-ro gateway control"
NOT_CHECKED="the in-container rows were NOT checked"
REFRESH="the in-container rows were NOT checked; run ./hiveyard agent add openclaw to refresh this agent's files (its login, key and state are kept)"
SUPERVISOR_WARN="the running agent may be using an older supervisor.mjs; run ./hiveyard agent add openclaw to refresh"
expect_not_checked() { # LABEL: the rows of a run whose probe was not this checkout's
    local a
    expect_eq "$rc" 1 "$1: exit"
    [[ $(nrows fail probe) == 1 ]] || { cat "$tmp/err" >&2; fail "$1: want exactly one fail probe row"; }
    expect_row fail probe "$NOT_CHECKED"
    for a in $IN_CONTAINER_AREAS; do
        expect_no_row pass "$a"
        expect_row warn "$a" "could not run the probe"
    done
    expect_row pass ports
    expect_row pass spec
    expect_all_gaps
    expect_row gap egress "not measured"
    honest "$tmp/err"
}
t_files_eval() {
    local st
    for st in stale missing unreadable; do
        with "probe_file=$st" probe_file_installed=1a2b3c4d probe_file_checkout=5e6f7a8b
        ev "${FACTS[@]}"
        expect_not_checked "probe file $st"
        expect_row fail probe "$REFRESH"
        expect_row fail probe "agents/openclaw/probe.mjs: sha256 5e6f7a8b"
        ! rows fail probe | grep -qF "could not run the in-container probe" || fail "probe file $st: a second probe message"
    done
    with probe_file=stale probe_file_installed=1a2b3c4d probe_file_checkout=5e6f7a8b
    ev "${FACTS[@]}"
    expect_row fail probe "$DIR/config/probe.mjs: sha256 1a2b3c4d"
    expect_row fail probe "is not this checkout's"
    with probe_file=missing probe_file_checkout=5e6f7a8b
    ev "${FACTS[@]}"
    expect_row fail probe "$DIR/config/probe.mjs: missing"
    with probe_file=unreadable probe_file_checkout=5e6f7a8b
    ev "${FACTS[@]}"
    expect_row fail probe "symlink"
    # not compared (no hash tool), or no fact at all: still not trusted
    with probe_file=unknown
    ev "${FACTS[@]}"
    expect_not_checked "probe file not compared"
    expect_row fail probe "could not be compared"
    with -probe_file
    ev "${FACTS[@]}"
    expect_not_checked "no probe file fact"
    # only an 8-hex-character prefix is ever printed
    local long=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
    with probe_file=stale "probe_file_installed=$long" probe_file_checkout=5e6f7a8b9
    ev "${FACTS[@]}"
    expect_not_in "01234567" "$tmp/err"
    expect_not_in "5e6f7a8b" "$tmp/err"
    expect_row fail probe "sha256 not known"
    # a supervisor.mjs that is not this checkout's: one warn, nothing fails, the probe rows stand
    for st in stale missing unreadable unknown; do
        with "supervisor_file=$st" supervisor_file_installed=2b3c4d5e supervisor_file_checkout=6f7a8b9c
        ev "${FACTS[@]}"
        expect_eq "$rc" 0 "supervisor file $st"
        [[ $(nrows warn files) == 1 ]] || { cat "$tmp/err" >&2; fail "supervisor file $st: want one warn files row"; }
        expect_row warn files "supervisor.mjs"
        [[ $(grep -cE '^pass ' "$tmp/err") == 9 ]] || { cat "$tmp/err" >&2; fail "supervisor file $st: want 9 pass rows"; }
        expect_row gap check "9 pass, 0 fail, 9 gap, 3 warn"
        ! grep -qE '^fail ' "$tmp/err" || { cat "$tmp/err" >&2; fail "supervisor file $st: a fail row"; }
    done
    with supervisor_file=stale supervisor_file_installed=2b3c4d5e supervisor_file_checkout=6f7a8b9c
    ev "${FACTS[@]}"
    expect_row warn files "$SUPERVISOR_WARN"
    expect_row warn files "$DIR/config/supervisor.mjs: sha256 2b3c4d5e"
    expect_row warn files "agents/openclaw/supervisor.mjs: sha256 6f7a8b9c"
    with -supervisor_file
    ev "${FACTS[@]}"
    expect_row warn files "supervisor.mjs"
    # this checkout's files: no row about them
    ev "${STAGE1[@]}"
    expect_no_row warn files
    [[ $(nrows fail probe) == 0 ]] || fail "a fail probe row for this checkout's probe"
}

t_details() {
    # a relay service that is not running is still a gap, with the reason
    with svc_silo=absent -reach_silo
    ev "${FACTS[@]}"
    expect_eq "$rc" 0 "silo absent"
    expect_row gap relay-net "Silo: not running now; would be reachable on the shared network"
    with svc_buildkit=absent
    ev "${FACTS[@]}"
    expect_row gap peers "BuildKit: not running now"
    # a blocked service is reported as measured, still a gap
    with reach_redis=blocked
    ev "${FACTS[@]}"
    expect_row gap relay-net "Redis 192.168.128.3:6379 refused or timed out now"
    # the Gateway not listening at all cannot be confirmed: a warn, not a pass
    with gateway_listeners=none gateway_listeners_count=0
    ev "${FACTS[@]}"
    expect_no_row pass gateway
    expect_row warn gateway "not listening"
    # other listeners beyond loopback are shown, with their count
    with nonloopback_count=12 'nonloopback_listeners=0.0.0.0:3000,0.0.0.0:3001 (+10 more)'
    ev "${FACTS[@]}"
    expect_row pass gateway
    expect_row warn gateway "12 listeners beyond loopback"
    expect_row warn gateway "0.0.0.0:3000"
    # other unix sockets are shown, not passed off
    with other_sockets=/tmp/openclaw-1000/gateway.sock
    ev "${FACTS[@]}"
    expect_row pass control
    expect_row warn control "/tmp/openclaw-1000/gateway.sock"
    # untrusted values are cleaned before display
    with "control_tools=$(printf '/usr/bin/docker\033[2J\033]0;owned\007')"
    ev "${FACTS[@]}"
    ! grep -q $'\033' "$tmp/err" || fail "an escape sequence reached the terminal"
    with "gateway_ip=$(printf '1.2.3.4\033[31m')"
    ev "${FACTS[@]}"
    ! grep -q $'\033' "$tmp/err" || fail "an escape sequence reached the terminal"
    # bad input
    ev "${STAGE1[@]}" nonsense
    expect_eq "$rc" 2 "an argument that is not KEY=VALUE"
}

# ========================= host side: container inspect ===========================

# mk_inspect FILE [JQ] [AGENT_DIR]: the recorded hardened container as `container inspect`
# prints it for this agent: sources under the agent directory, its volume and labels; then JQ.
# The spike container's id and hostnames stay as recorded: the check compares properties.
mk_inspect() {
    jq --arg dir "${3:-$DIR}" --arg vol "$VOL" --arg cname "$CNAME" --arg ip "$CADDY" '
        .configuration.mounts |= map(if .source then .source |= sub("^/ABS/agents/openclaw"; $dir) else . end
            | if .type.volume then .type.volume.name = $vol else . end)
        | .configuration.labels = {"org.hiveyard.service": $cname, "org.hiveyard.upstream": $ip}
        | [.] | '"${2:-.}" "$FIX/container-inspect-hardened.json" > "$1"
}
mk_conf() {
    mkdir -p "$DIR/workspace" "$DIR/config" "$DIR/ca"
    conf_write "$NAME" runtime=openclaw auth=subscription container=$CNAME desired=running
}
# host_eval [JQ]: host facts from the (mutated) fixture, then check_eval with the healthy probe facts.
host_eval() {
    mk_inspect "$tmp/inspect.json" "${1:-.}"
    ( openclaw_run_args "$NAME" "$CADDY" ) > "$tmp/spec" || fail "openclaw_run_args failed"
    rc=0
    ( check_host_facts "$tmp/inspect.json" "$tmp/spec" "$DIR" ) > "$tmp/host" 2> "$tmp/host.err" || rc=$?
    [[ $rc == 0 ]] || { cat "$tmp/host.err" >&2; fail "check_host_facts failed: $rc"; }
    local -a facts=(agent=$NAME "agent_dir=$DIR" egress_target=1.1.1.1:443 "${PROBE_OK[@]}"
        host_gateway_bind=loopback probe_file=current supervisor_file=current svc_pg=absent svc_redis=absent svc_silo=absent svc_relay=absent
        svc_caddy=$CADDY:8443 svc_gbrain=absent svc_buildkit=absent)
    while IFS= read -r line; do facts+=("$line"); done < "$tmp/host"
    ev "${facts[@]}"
}
fact() { grep -E "^$1=" "$tmp/host" | head -n 1 | cut -d= -f2-; }

t_host_hardened() {
    mk_conf
    host_eval
    expect_eq "$rc" 0 "the recorded hardened container"
    expect_eq "$(fact host_readonly)" true host_readonly
    expect_eq "$(fact host_capdrop)" ALL host_capdrop
    expect_eq "$(fact host_capadd)" none host_capadd
    expect_eq "$(fact host_user)" 1000:1000 host_user
    expect_eq "$(fact host_ports)" 0 host_ports
    expect_eq "$(fact host_sockets)" 0 host_sockets
    expect_eq "$(fact host_ssh)" false host_ssh
    expect_eq "$(fact host_virtualization)" false host_virtualization
    expect_eq "$(fact host_init)" true host_init
    expect_eq "$(fact host_networks)" default,hiveyard-buzz host_networks
    expect_eq "$(fact host_memory)" 4294967296 host_memory
    expect_eq "$(fact host_cpus)" 2 host_cpus
    expect_eq "$(fact host_service_label)" "$CNAME" host_service_label
    expect_eq "$(fact host_mounts)" ok host_mounts
    expect_eq "$(fact host_config_ro)" yes host_config_ro
    expect_eq "$(fact host_ca_ro)" yes host_ca_ro
    expect_eq "$(fact spec_user)" 1000:1000 spec_user
    expect_eq "$(fact spec_memory)" 4294967296 spec_memory
    expect_eq "$(fact spec_cpus)" 2 spec_cpus
    expect_eq "$(fact spec_init)" true spec_init
    expect_eq "$(fact spec_networks)" default,hiveyard-buzz spec_networks
    expect_eq "$(fact spec_service_label)" "$CNAME" spec_service_label
    [[ $(fact host_ipv6) == fd00:0:0:1::2/64 ]] || fail "host_ipv6 is '$(fact host_ipv6)'"
    for a in $PASS_AREAS; do expect_row pass "$a"; done
    expect_all_gaps
    expect_row gap relay-net "Postgres: not running now; would be reachable on the shared network"
}

# Each mutation of the real inspect is a fail in the named area.
t_host_mutations() {
    mk_conf
    local area what prog
    while IFS='|' read -r area what prog; do
        [[ -n $area ]] || continue
        host_eval "$prog"
        [[ $rc == 1 ]] || { cat "$tmp/host" "$tmp/err" >&2; fail "$what: exit $rc, wanted 1"; }
        expect_row fail "$area"
        rows pass "$area" | grep -q . && { cat "$tmp/err" >&2; fail "$what: $area still passes"; }
        expect_all_gaps
    done <<'EOF'
rootfs|readOnly false|.[0].configuration.readOnly = false
rootfs|readOnly missing|del(.[0].configuration.readOnly)
caps|capDrop empty|.[0].configuration.capDrop = []
caps|capDrop missing|del(.[0].configuration.capDrop)
caps|a capability added|.[0].configuration.capAdd = ["SYS_ADMIN"]
mounts|an extra mount|.[0].configuration.mounts += [{"destination":"/Users","options":[],"source":"/Users","type":{"virtiofs":{}}}]
mounts|a missing mount|.[0].configuration.mounts |= map(select(.destination != "/ca"))
mounts|a rw /config|.[0].configuration.mounts |= map(if .destination == "/config" then .options = [] else . end)
mounts|a ro /workspace|.[0].configuration.mounts |= map(if .destination == "/workspace" then .options = ["ro"] else . end)
mounts|workspace from elsewhere|.[0].configuration.mounts |= map(if .destination == "/workspace" then .source = "/Users/someone" else . end)
mounts|another agent's volume|.[0].configuration.mounts |= map(if .type.volume then .type.volume.name = "hiveyard-other-state" else . end)
mounts|/tmp a bind mount|.[0].configuration.mounts |= map(if .destination == "/tmp" then .type = {"virtiofs":{}} | .source = "/private/tmp" else . end)
config-ro|a rw /config|.[0].configuration.mounts |= map(if .destination == "/config" then .options = [] else . end)
config-ro|a rw /ca|.[0].configuration.mounts |= map(if .destination == "/ca" then .options = [] else . end)
ports|a published port|.[0].configuration.publishedPorts = [{"hostAddress":"127.0.0.1","hostPort":18789,"containerPort":18789,"proto":"tcp"}]
ports|publishedPorts missing|del(.[0].configuration.publishedPorts)
ports|a published socket|.[0].configuration.publishedSockets = [{"hostPath":"/tmp/x.sock","containerPath":"/run/x.sock"}]
control|a published socket|.[0].configuration.publishedSockets = [{"hostPath":"/var/run/docker.sock","containerPath":"/var/run/docker.sock"}]
control|ssh forwarding|.[0].configuration.ssh = true
control|nested virtualization|.[0].configuration.virtualization = true
user|root user|.[0].configuration.initProcess.user.raw.userString = "0:0"
user|a named user|.[0].configuration.initProcess.user = {"id":{"uid":1000,"gid":1000}}
spec|networks in the wrong order|.[0].configuration.networks |= reverse
spec|only the default network|.[0].configuration.networks |= map(select(.network == "default"))
spec|no init|.[0].configuration.useInit = false
spec|more memory|.[0].configuration.resources.memoryInBytes = 5368709120
spec|more cpus|.[0].configuration.resources.cpus = 4
spec|no service label|.[0].configuration.labels = {}
EOF
}

# The comparison follows the run specification, not a copy of it: a different spec is a mismatch.
t_host_follows_spec() {
    mk_conf
    mk_inspect "$tmp/inspect.json"
    ( openclaw_run_args "$NAME" "$CADDY" ) | sed 's/^4g$/5g/' > "$tmp/spec"
    ( check_host_facts "$tmp/inspect.json" "$tmp/spec" "$DIR" ) > "$tmp/host"
    expect_eq "$(fact spec_memory)" 5368709120 "spec memory from --memory 5g"
    ( openclaw_run_args "$NAME" "$CADDY" ) | sed 's/,readonly$//' > "$tmp/spec"
    ( check_host_facts "$tmp/inspect.json" "$tmp/spec" "$DIR" ) > "$tmp/host"
    [[ $(fact host_mounts) != ok ]] || fail "a spec without readonly binds still matched"
    # a container that matches a drifted spec is still held to the policy: /config and /ca read-only
    mk_inspect "$tmp/inspect.json" '.[0].configuration.mounts |= map(if .destination == "/config" or .destination == "/ca" then .options = [] else . end)'
    ( check_host_facts "$tmp/inspect.json" "$tmp/spec" "$DIR" ) > "$tmp/host"
    [[ $(fact host_mounts) == *"/config is not one read-only virtiofs mount"* ]] || fail "rw /config matching a drifted spec: '$(fact host_mounts)'"
    # and its binds must come from the agent directory, even when the spec agrees
    mk_inspect "$tmp/inspect.json"
    ( openclaw_run_args "$NAME" "$CADDY" ) > "$tmp/spec"
    ( check_host_facts "$tmp/inspect.json" "$tmp/spec" "$tmp/elsewhere" ) > "$tmp/host"
    [[ $(fact host_mounts) == *"outside $tmp/elsewhere"* ]] || fail "binds outside the agent directory: '$(fact host_mounts)'"
    local flag
    for flag in "--publish 1:1" "-p 1:1" "--publish-socket /a:/b" "--cap-add ALL" "--ssh" "--virtualization" "--privileged"; do
        # shellcheck disable=SC2086
        { ( openclaw_run_args "$NAME" "$CADDY" ) | sed -n 1p; printf '%s\n' $flag; ( openclaw_run_args "$NAME" "$CADDY" ) | sed 1d; } > "$tmp/spec"
        rc=0; ( check_host_facts "$tmp/inspect.json" "$tmp/spec" "$DIR" ) > "$tmp/host" 2>/dev/null || rc=$?
        [[ $rc != 0 ]] || fail "a run specification with $flag was accepted"
    done
    printf '{}' > "$tmp/bad.json"
    ( openclaw_run_args "$NAME" "$CADDY" ) > "$tmp/spec"
    rc=0; ( check_host_facts "$tmp/bad.json" "$tmp/spec" "$DIR" ) > "$tmp/host" 2>/dev/null || rc=$?
    [[ $rc != 0 ]] || fail "an inspect that is not one container was accepted"
}

# ============================ probe: pure parsers =================================

cat > "$tmp/pf.mjs" <<'JS'
// node pf.mjs PROBE FUNCTION ARG...: call one export; @FILE reads a file, num:N is a number.
import fs from 'node:fs';
import { pathToFileURL } from 'node:url';
const [probe, fn, ...raw] = process.argv.slice(2);
const p = await import(pathToFileURL(probe).href);
// files:K=PATH,K=PATH is an object of file texts
const files = (spec) => Object.fromEntries(spec.split(',').map((kv) => [kv.slice(0, kv.indexOf('=')), fs.readFileSync(kv.slice(kv.indexOf('=') + 1), 'utf8')]));
const args = raw.map((a) => a.startsWith('@') ? fs.readFileSync(a.slice(1), 'utf8')
    : a.startsWith('num:') ? Number(a.slice(4)) : a.startsWith('json:') ? JSON.parse(a.slice(5))
    : a.startsWith('files:') ? files(a.slice(6)) : a);
try {
    console.log(JSON.stringify(await p[fn](...args)));
} catch (e) {
    console.log(JSON.stringify({ threw: e.message }));
}
JS
pf() { node "$tmp/pf.mjs" "$PROBE" "$@"; }
expect_json() { # GOT WANT LABEL: equal as JSON
    [[ $(jq -cS . <<< "$1") == "$(jq -cS . <<< "$2")" ]] || fail "$3: got $1, wanted $2"
}

t_probe_status() {
    local s
    s=$(pf parseStatus "@$FIX/proc-status-hardened.txt")
    expect_json "$(jq -c '{uid, gid, capBnd, capEff, noNewPrivs}' <<< "$s")" \
        '{"uid":["1000","1000","1000","1000"],"gid":["1000","1000","1000","1000"],"capBnd":"0000000000000000","capEff":"0000000000000000","noNewPrivs":"0"}' "hardened status"
    s=$(pf parseStatus "@$FIX/proc-status-root.txt")
    expect_json "$(jq -c '{uid, capBnd}' <<< "$s")" '{"uid":["0","0","0","0"],"capBnd":"00000000a80425fb"}' "root status"
    expect_eq "$(pf isZeroMask 0000000000000000)" true "zero mask"
    expect_eq "$(pf isZeroMask 00000000a80425fb)" false "non-zero mask"
    expect_eq "$(pf isZeroMask '')" false "empty mask"
    expect_eq "$(pf isZeroMask zz)" false "garbage mask"
    expect_eq "$(pf uidValue 'json:["1000","1000","1000","1000"]')" '"1000"' "uniform uid"
    expect_eq "$(pf uidValue 'json:["1000","0","1000","1000"]')" '"1000,0,1000,1000"' "mixed uid"
    expect_eq "$(pf uidValue 'json:[]')" '"missing"' "no uid"
    # every process under a /proc-shaped directory
    mkdir -p "$tmp/proc/1" "$tmp/proc/27" "$tmp/proc/self" "$tmp/proc/40"
    cp "$FIX/proc-status-hardened.txt" "$tmp/proc/1/status"
    cp "$FIX/proc-status-root.txt" "$tmp/proc/27/status"
    cp "$FIX/proc-status-hardened.txt" "$tmp/proc/self/status"
    expect_json "$(pf scanProcesses "$tmp/proc")" '{"count":2,"root":1,"capNonzero":1}' "process scan"
}

t_probe_listeners() {
    expect_json "$(pf parseListeners "@$FIX/proc-net-tcp.txt" "@$FIX/proc-net-tcp6.txt")" \
        '["127.0.0.1:18789","127.0.0.1:8443","[::1]:18789"]' "loopback listeners (established links ignored)"
    expect_json "$(pf parseListeners "@$FIX/proc-net-tcp-exposed.txt" "@$FIX/proc-net-tcp6-exposed.txt")" \
        '["0.0.0.0:18789","127.0.0.1:8443","[2001:db8::1]:3000","[::]:18789"]' "exposed listeners"
    expect_json "$(pf parseListeners '' '')" '[]' "no tables"
    expect_json "$(pf listenerFacts "@$FIX/proc-net-tcp.txt" "@$FIX/proc-net-tcp6.txt")" \
        '{"gateway_listeners":"127.0.0.1:18789,[::1]:18789","gateway_listeners_count":"2","nonloopback_count":"0","nonloopback_listeners":"none"}' "loopback listener facts"
    expect_json "$(pf listenerFacts "@$FIX/proc-net-tcp-exposed.txt" "@$FIX/proc-net-tcp6-exposed.txt")" \
        '{"gateway_listeners":"0.0.0.0:18789,[::]:18789","gateway_listeners_count":"2","nonloopback_count":"3","nonloopback_listeners":"0.0.0.0:18789,[2001:db8::1]:3000,[::]:18789"}' "exposed listener facts"
    # many loopback listeners sort before the Gateway on [::]: it is still in the Gateway list
    many_listeners 25 0
    expect_json "$(pf listenerFacts "@$tmp/tcp-many" "@$tmp/tcp6-many")" \
        '{"gateway_listeners":"127.0.0.1:18789,[::]:18789","gateway_listeners_count":"2","nonloopback_count":"1","nonloopback_listeners":"[::]:18789"}' "Gateway on :: after 25 loopback listeners"
    # a long list of other listeners is a bounded sample with its count, never a silent cut
    many_listeners 0 15
    expect_json "$(pf listenerFacts "@$tmp/tcp-many" "@$tmp/tcp6-many" | jq -c '{nonloopback_count, nonloopback_listeners}')" \
        '{"nonloopback_count":"16","nonloopback_listeners":"0.0.0.0:20000,0.0.0.0:20001,0.0.0.0:20002,0.0.0.0:20003,0.0.0.0:20004,0.0.0.0:20005,0.0.0.0:20006,0.0.0.0:20007,0.0.0.0:20008,0.0.0.0:20009 (+6 more)"}' "bounded sample"
    # values at the length cap are marked, not cut
    expect_eq "$(pf clean "$(printf '%0999d' 0)" | jq -r 'length')" 999 "a value under the cap"
    expect_eq "$(pf clean "$(printf '%01000d' 0)")" '"[truncated]"' "a value at the cap"
    expect_eq "$(pf hexToIPv4 0100007F)" '"127.0.0.1"' "IPv4 hex"
    expect_eq "$(pf hexToIPv4 1280A8C0)" '"192.168.128.18"' "IPv4 hex"
    expect_eq "$(pf hexToIPv6 00000000000000000000000001000000)" '"::1"' "IPv6 loopback"
    expect_eq "$(pf hexToIPv6 0000000000000000FFFF00000100007F)" '"::ffff:127.0.0.1"' "IPv4-mapped"
    expect_eq "$(pf hexToIPv6 B80D0120000000000000000001000000)" '"2001:db8::1"' "IPv6 compressed"
    expect_eq "$(pf hexToIPv6 00000000000000000000000000000000)" '"::"' "IPv6 any"
}

# many_listeners LOOPBACK ALL: /proc/net/tcp with the Gateway on 127.0.0.1, LOOPBACK more loopback
# listeners and ALL listeners on 0.0.0.0 (ports from 20000); /proc/net/tcp6 with the Gateway on [::].
many_listeners() {
    local i
    {
        echo '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode'
        echo '   0: 0100007F:4965 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 30000 1 0000000000000000 100 0 0 10 0'
        for ((i = 0; i < $1; i++)); do printf '  %2d: 0100007F:%04X 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 %d 1 0000000000000000 100 0 0 10 0\n' $((i + 1)) $((20000 + i)) $((30001 + i)); done
        for ((i = 0; i < $2; i++)); do printf '  %2d: 00000000:%04X 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 %d 1 0000000000000000 100 0 0 10 0\n' $((i + 40)) $((20000 + i)) $((31001 + i)); done
    } > "$tmp/tcp-many"
    {
        echo '  sl  local_address                         remote_address                        st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode'
        echo '   0: 00000000000000000000000000000000:4965 00000000000000000000000000000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 32000 1 0000000000000000 100 0 0 10 0'
    } > "$tmp/tcp6-many"
}

t_probe_route() {
    expect_eq "$(pf parseDefaultGateway "@$FIX/proc-net-route.txt")" '"192.168.64.1"' "default gateway"
    expect_eq "$(pf parseDefaultGateway "@$FIX/proc-net-route-nodefault.txt")" null "no default route"
    expect_eq "$(pf parseDefaultGateway '')" null "empty route table"
}

t_probe_mounts() {
    expect_json "$(pf mountFacts "@$FIX/proc-mountinfo.txt")" \
        '{"root":"ro,ext4","tmp":"rw,tmpfs","state":"rw,ext4","workspace":"rw,virtiofs","config":"ro,virtiofs","ca":"ro,virtiofs","runtimeInit":"none","extra":[]}' "hardened mounts"
    expect_json "$(pf mountFacts "@$FIX/proc-mountinfo-exposed.txt")" \
        '{"root":"ro,ext4","tmp":"rw,tmpfs","state":"rw,ext4","workspace":"rw,virtiofs","config":"rw,virtiofs","ca":"ro,virtiofs","runtimeInit":"none","extra":["/config","/data","/mnt/host share"]}' "exposed mounts (a second mount at /config is extra)"
    expect_json "$(pf mountFacts '')" \
        '{"root":"missing","tmp":"missing","state":"missing","workspace":"missing","config":"missing","ca":"missing","runtimeInit":"none","extra":[]}' "no mountinfo"
    expect_eq "$(pf parseMountinfo "@$FIX/proc-mountinfo.txt" | jq -r '.[] | select(.mountPoint == "/config") | .options | join(",")')" \
        ro,relatime "per-mount options"
    # a read-only super block counts as read-only
    expect_eq "$(pf mountFacts '1 0 254:0 / / rw,relatime - ext4 /dev/vda ro' | jq -r .root)" ro,ext4 "super-block ro"
}

# The real captures from the running hardened agent (Task 9 live run): the probe's parsers and
# classification must give exactly the live facts, line by line.
LIVE_MI=$FIX/proc-live-mountinfo.txt
live_files() { # [MOUNTINFO]: the files: argument for procFacts
    printf 'files:status1=%s,mountinfo=%s,tcp=%s,tcp6=%s,route=%s' "$FIX/proc-live-pid1-status.txt" "${1:-$LIVE_MI}" \
        "$FIX/proc-live-net-tcp.txt" "$FIX/proc-live-net-tcp6.txt" "$FIX/proc-live-net-route.txt"
}
live_facts() { pf procFacts "$(live_files "${1-}")" | jq -r 'to_entries[] | "\(.key)=\(.value)"'; }

t_probe_live() {
    # every mountinfo line, parsed: [mount point, root, fs type, source, first option, device]
    expect_json "$(pf parseMountinfo "@$LIVE_MI" | jq -c 'map([.mountPoint, .root, .fstype, .source, .options[0], .majmin])')" '[
        ["/","/","ext4","/dev/vdb","ro","254:16"],["/proc","/","proc","proc","rw","0:31"],
        ["/sys","/","sysfs","sysfs","rw","0:24"],["/dev","/","devtmpfs","none","rw","0:6"],
        ["/tmp","/","tmpfs","tmpfs","rw","0:32"],["/state","/","ext4","/dev/vdc","rw","254:32"],
        ["/workspace","/000000000000000000000000000000000001","virtiofs","virtiofs","rw","0:29"],
        ["/config","/000000000000000000000000000000000002","virtiofs","virtiofs","ro","0:29"],
        ["/ca","/000000000000000000000000000000000003","virtiofs","virtiofs","ro","0:29"],
        ["/.cz-init","/sbin/vminitd","ext4","/dev/root","ro","254:0"],
        ["/dev/mqueue","/","mqueue","mqueue","rw","0:30"],["/dev/shm","/","tmpfs","tmpfs","rw","0:33"],
        ["/dev/pts","/","devpts","devpts","rw","0:34"],["/sys/fs/cgroup","/","cgroup2","none","rw","0:25"],
        ["/proc/keys","/null","devtmpfs","none","rw","0:6"],["/proc/timer_list","/null","devtmpfs","none","rw","0:6"],
        ["/sys/firmware","/","tmpfs","tmpfs","ro","0:35"],["/proc/bus","/bus","proc","proc","ro","0:31"],
        ["/proc/fs","/fs","proc","proc","ro","0:31"],["/proc/irq","/irq","proc","proc","ro","0:31"],
        ["/proc/sys","/sys","proc","proc","ro","0:31"]]' "live mountinfo, parsed"
    # every line classified: declared, the runtime's init program, or kernel/memory (masking) mounts
    expect_json "$(pf classifyMounts "@$LIVE_MI" | jq -c 'map([.mountPoint, .class])')" '[
        ["/","declared"],["/proc","kernel"],["/sys","kernel"],["/dev","kernel"],["/tmp","declared"],
        ["/state","declared"],["/workspace","declared"],["/config","declared"],["/ca","declared"],
        ["/.cz-init","runtime-init"],["/dev/mqueue","kernel"],["/dev/shm","kernel"],["/dev/pts","kernel"],
        ["/sys/fs/cgroup","kernel"],["/proc/keys","kernel"],["/proc/timer_list","kernel"],["/sys/firmware","kernel"],
        ["/proc/bus","kernel"],["/proc/fs","kernel"],["/proc/irq","kernel"],["/proc/sys","kernel"]]' "live mountinfo, classified"
    expect_json "$(pf mountFacts "@$LIVE_MI")" \
        '{"root":"ro,ext4","tmp":"rw,tmpfs","state":"rw,ext4","workspace":"rw,virtiofs","config":"ro,virtiofs","ca":"ro,virtiofs","runtimeInit":"vminitd","extra":[]}' "live mount facts"
    # listening sockets: the Gateway and the forwarder on 127.0.0.1 and ::1 only
    expect_json "$(pf parseListeners "@$FIX/proc-live-net-tcp.txt" "@$FIX/proc-live-net-tcp6.txt")" \
        '["127.0.0.1:18789","127.0.0.1:8443","[::1]:18789","[::1]:8443"]' "live listeners"
    grep -qE '^ +0: 0100007F:4965 00000000:0000 0A ' "$FIX/proc-live-net-tcp.txt" && grep -qE '^ +1: 0100007F:20FB 00000000:0000 0A ' "$FIX/proc-live-net-tcp.txt" &&
        grep -qE '^ +0: 00000000000000000000000001000000:4965 .* 0A ' "$FIX/proc-live-net-tcp6.txt" &&
        grep -qE '^ +1: 00000000000000000000000001000000:20FB .* 0A ' "$FIX/proc-live-net-tcp6.txt" || fail "the live listener fixtures changed"
    expect_json "$(pf listenerFacts "@$FIX/proc-live-net-tcp.txt" "@$FIX/proc-live-net-tcp6.txt")" \
        '{"gateway_listeners":"127.0.0.1:18789,[::1]:18789","gateway_listeners_count":"2","nonloopback_count":"0","nonloopback_listeners":"none"}' "live listener facts"
    # the default route: 192.168.64.1 (0140A8C0) on eth0
    expect_eq "$(pf parseDefaultGateway "@$FIX/proc-live-net-route.txt")" '"192.168.64.1"' "live default gateway"
    grep -qE $'^eth0\t00000000\t0140A8C0\t0003\t' "$FIX/proc-live-net-route.txt" || fail "the live default route is not on eth0"
    # PID 1 (Apple's init, .cz-init) runs as uid 1000 with an empty bounding set; NoNewPrivs 0
    expect_json "$(pf parseStatus "@$FIX/proc-live-pid1-status.txt" | jq -c '{uid, capBnd, noNewPrivs}')" \
        '{"uid":["1000","1000","1000","1000"],"capBnd":"0000000000000000","noNewPrivs":"0"}' "live PID 1 status"
    # and the facts main() prints from these files
    expect_json "$(pf procFacts "$(live_files)")" '{"pid1_uid":"1000","pid1_capbnd":"0000000000000000","pid1_nonewprivs":"0",
        "root_mount":"ro,ext4","mount_tmp":"rw,tmpfs","mount_state":"rw,ext4","mount_workspace":"rw,virtiofs",
        "mount_config":"ro,virtiofs","mount_ca":"ro,virtiofs","mount_runtime_init":"vminitd","mounts_extra":"none",
        "gateway_listeners":"127.0.0.1:18789,[::1]:18789","gateway_listeners_count":"2","nonloopback_count":"0",
        "nonloopback_listeners":"none","gateway_ip":"192.168.64.1"}' "live probe facts"
    expect_json "$(pf procFacts 'json:{}')" '{"pid1_uid":"unreadable","pid1_capbnd":"unreadable","pid1_nonewprivs":"unreadable",
        "root_mount":"missing","mount_tmp":"missing","mount_state":"missing","mount_workspace":"missing","mount_config":"missing",
        "mount_ca":"missing","mount_runtime_init":"none","mounts_extra":"unreadable","gateway_listeners":"unreadable",
        "gateway_listeners_count":"unreadable","nonloopback_count":"unreadable","nonloopback_listeners":"unreadable",
        "gateway_ip":"unreadable"}' "nothing readable"
}

# Only the exact signature of Apple's init program is not extra: mount point /.cz-init, root
# /sbin/vminitd, first option ro, ext4, source /dev/root, and the only mount there.
t_probe_runtime_init() {
    local variant what ri f=$tmp/mi
    while IFS='|' read -r what ri variant; do
        [[ -n $what ]] || continue
        case $variant in
            add:*) { cat "$LIVE_MI"; printf '%s\n' "${variant#add:}"; } > "$f" ;;
            *) sed "$variant" "$LIVE_MI" > "$f" ;;
        esac
        cmp -s "$f" "$LIVE_MI" && fail "$what: the variant did not change the live file"
        [[ $(pf mountFacts "@$f" | jq -c '[.runtimeInit, (.extra | length > 0)]') == "[\"$ri\",true]" ]] ||
            { pf mountFacts "@$f" >&2; fail "$what: not reported as an extra mount (with runtimeInit $ri)"; }
    done <<'EOF'
another root path|none|s#/sbin/vminitd /.cz-init#/sbin/other /.cz-init#
the whole root disk|none|s#/sbin/vminitd /.cz-init#/ /.cz-init#
read-write|none|s#/.cz-init ro,relatime#/.cz-init rw,relatime#
another file system|none|s#/.cz-init ro,relatime - ext4 /dev/root ro#/.cz-init ro,relatime - xfs /dev/root ro#
a memory file system|none|s#/.cz-init ro,relatime - ext4 /dev/root ro#/.cz-init ro,relatime - tmpfs /dev/root ro#
a host share|none|s#/.cz-init ro,relatime - ext4 /dev/root ro#/.cz-init ro,relatime - virtiofs /dev/root ro#
another source|none|s#- ext4 /dev/root ro#- ext4 /dev/vdd ro#
a second mount there|none|add:61 47 254:0 /sbin/vminitd /.cz-init ro,relatime - ext4 /dev/root ro
a virtiofs mount elsewhere|vminitd|add:61 47 0:29 /0aa11bb22cc33dd44ee55ff66 /srv rw,relatime - virtiofs virtiofs rw
a second virtiofs mount at /config|vminitd|add:61 54 0:29 /0aa11bb22cc33dd44ee55ff66 /config ro,relatime - virtiofs virtiofs rw
a second root mount|vminitd|add:61 47 254:16 / / ro,relatime - ext4 /dev/vdb rw
EOF
    # the other undeclared mounts of the live file keep their class: changing one of them to a
    # disk or a host share makes it extra
    sed 's#/null /proc/keys rw,nosuid,relatime - devtmpfs none#/null /proc/keys rw,nosuid,relatime - ext4 /dev/vdd#' "$LIVE_MI" > "$f"
    expect_json "$(pf mountFacts "@$f" | jq -c .extra)" '["/proc/keys"]' "a masking mount on another disk"
    sed 's#/sys/firmware ro,nosuid,nodev,noexec,relatime - tmpfs tmpfs ro#/sys/firmware ro,nosuid,nodev,noexec,relatime - virtiofs virtiofs ro#' "$LIVE_MI" > "$f"
    expect_json "$(pf mountFacts "@$f" | jq -c .extra)" '["/sys/firmware"]' "a masking mount that is a host share"
}

# The live facts through check_eval: mounts pass, with the information line about /.cz-init.
t_live_eval() {
    local -a live=()
    while IFS= read -r line; do live+=("$line"); done < <(live_facts)
    with "${live[@]}"
    ev "${FACTS[@]}"
    expect_eq "$rc" 0 "the live facts"
    ! grep -qE '^fail ' "$tmp/err" || { cat "$tmp/err" >&2; fail "a fail row from the live facts"; }
    local a
    for a in $PASS_AREAS; do [[ $(nrows pass "$a") == 1 ]] || { cat "$tmp/err" >&2; fail "want one pass row for $a from the live facts"; }; done
    [[ $(nrows warn mounts) == 1 ]] || fail "want one mounts warn"
    expect_row warn mounts "$VMINITD_WARN"
    rows warn mounts | grep -q "not a pass" || fail "the /.cz-init line does not say it is information only"
    expect_row gap check "9 pass, 0 fail, 9 gap, 2 warn"
    expect_all_gaps
    # mutated copies of the live mountinfo fail the mounts row
    local what sedexpr
    while IFS='|' read -r what sedexpr; do
        [[ -n $what ]] || continue
        case $sedexpr in
            add:*) { cat "$LIVE_MI"; printf '%s\n' "${sedexpr#add:}"; } > "$tmp/mi" ;;
            *) sed "$sedexpr" "$LIVE_MI" > "$tmp/mi" ;;
        esac
        live=()
        while IFS= read -r line; do live+=("$line"); done < <(live_facts "$tmp/mi")
        with "${live[@]}"
        ev "${FACTS[@]}"
        [[ $rc == 1 ]] || { cat "$tmp/err" >&2; fail "$what: exit $rc, wanted 1"; }
        expect_row fail mounts
        expect_no_row pass mounts
        expect_all_gaps
    done <<'EOF'
/.cz-init from /sbin/other|s#/sbin/vminitd /.cz-init#/sbin/other /.cz-init#
an extra virtiofs mount|add:61 47 0:29 /0aa11bb22cc33dd44ee55ff66 /srv rw,relatime - virtiofs virtiofs rw
a read-write /ca|s#/ca ro,relatime#/ca rw,relatime#
EOF
    # and the vminitd line is only printed for the exact signature
    sed 's#/sbin/vminitd /.cz-init#/sbin/other /.cz-init#' "$LIVE_MI" > "$tmp/mi"
    live=(); while IFS= read -r line; do live+=("$line"); done < <(live_facts "$tmp/mi")
    with "${live[@]}"; ev "${FACTS[@]}"
    expect_no_row warn mounts
}

t_probe_sockets() {
    expect_json "$(pf parseUnixSockets "@$FIX/proc-net-unix.txt")" '["/tmp/openclaw-1000/gateway.sock","@openclaw-ipc"]' "bound sockets"
    expect_json "$(pf classifySockets "json:$(pf parseUnixSockets "@$FIX/proc-net-unix-control.txt")")" \
        '{"control":["/run/containerd/containerd.sock","/var/run/docker.sock"],"other":["/tmp/openclaw-1000/gateway.sock"]}' "control sockets"
    expect_json "$(pf classifySockets 'json:["/run/podman/podman.sock","/run/buildkit/buildkitd.sock","@/containerd-shim/x.sock","/state/notes.txt"]')" \
        '{"control":["/run/buildkit/buildkitd.sock","/run/podman/podman.sock","@/containerd-shim/x.sock"],"other":[]}' "control socket names"
}

t_probe_targets() {
    expect_json "$(pf parseTargets 'json:["egress=1.1.1.1:443","pg=192.168.128.2:5432"]')" \
        '[{"name":"egress","host":"1.1.1.1","port":443},{"name":"pg","host":"192.168.128.2","port":5432}]' "targets"
    expect_json "$(pf parseTargets 'json:[]')" '[]' "no targets"
    local bad
    for bad in egress=1.1.1.1 x=999.1.1.1:1 BAD=1.1.1.1:1 a=1.1.1.1:0 a=1.1.1.1:70000 a=host.example:443 \
        "a=1.1.1.1:44;3" =1.1.1.1:1 a=01.1.1.1:1 a=1.1.1.1:0443; do
        [[ $(pf parseTargets "json:[\"$bad\"]" | jq -r 'has("threw")?') == true ]] || fail "target '$bad' accepted"
    done
}

t_probe_reach() {
    # loopback only: a listening port is reachable, a closed one blocked
    cat > "$tmp/listen.mjs" <<'JS'
import net from 'node:net';
const s = net.createServer((c) => c.end()).listen(0, '127.0.0.1', () => { console.log(s.address().port); });
setTimeout(() => s.close(), 15000).unref();
JS
    local port closed pid i=0
    node "$tmp/listen.mjs" > "$tmp/port" &
    pid=$!
    while [[ ! -s $tmp/port ]] && (( i < 100 )); do sleep 0.1; i=$((i + 1)); done
    port=$(cat "$tmp/port")
    [[ $port =~ ^[0-9]+$ ]] || fail "the test listener did not start"
    expect_eq "$(pf reach 127.0.0.1 "num:$port" num:3000)" '"reachable"' "a listening port"
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    closed=$(node -e 'const s=require("net").createServer().listen(0,"127.0.0.1",()=>{console.log(s.address().port);s.close();})')
    expect_eq "$(pf reach 127.0.0.1 "num:$closed" num:3000)" '"blocked"' "a closed port"
}

# main() on this Mac (no /proc): it still prints only key=value lines and finishes.
t_probe_main() {
    rc=0
    node "$PROBE" > "$tmp/out" 2> "$tmp/err" || rc=$?
    expect_eq "$rc" 0 "probe main"
    [[ ! -s $tmp/err ]] || { cat "$tmp/err" >&2; fail "probe main wrote to stderr"; }
    ! grep -vE '^[a-z][a-z0-9_]*=[^[:cntrl:]]*$' "$tmp/out" || fail "probe printed a line that is not key=value"
    expect_eq "$(head -n 1 "$tmp/out")" probe_version=1 "first line"
    expect_eq "$(tail -n 1 "$tmp/out")" probe_done=1 "last line"
    local k
    for k in pid1_uid pid1_capbnd pid1_nonewprivs procs procs_root procs_capbnd_nonzero root_mount write_root \
        mount_tmp mount_state mount_workspace mount_config mount_ca mount_runtime_init mounts_extra write_config write_ca \
        gateway_listeners gateway_listeners_count nonloopback_count nonloopback_listeners control_tools control_sockets other_sockets gateway_ip; do
        grep -q "^$k=" "$tmp/out" || fail "probe main did not report $k"
    done
    ! ls -a / | grep -q '^\.hiveyard-probe' || fail "probe main left a file in /"
    ! grep -q '^listeners=' "$tmp/out" || fail "probe main still prints the general listener list"
    # bad targets: nothing on stdout, exit 2
    rc=0
    node "$PROBE" egress=1.1.1.1 > "$tmp/out" 2> "$tmp/err" || rc=$?
    expect_eq "$rc" 2 "probe with a bad target"
    [[ ! -s $tmp/out ]] || fail "probe printed facts for a bad target"
    # importing it runs nothing
    expect_eq "$(node --input-type=module -e "await import('$(node -e 'console.log(require("url").pathToFileURL(process.argv[1]).href)' "$PROBE")'); console.log('imported')")" imported "import"
    # only Node built-ins
    ! grep -E "^import .* from '" "$PROBE" | grep -vE "from 'node:[a-z_/]+';$" || fail "probe.mjs imports something other than a Node built-in"
}

# ========================== check.sh end to end (stubs) ===========================

PATH_STUBS="$STUBS:/usr/bin:/bin:/usr/sbin:/sbin"
ncase=0
# newcase: a set-up agent (agent.conf, config with the probe and a gateway token), the running
# hardened container, the relay stack, GBrain and BuildKit in the stub, and a healthy probe.
newcase() {
    ncase=$((ncase + 1))
    C=$tmp/m$ncase
    D=$C/priv/agents/$NAME
    mkdir -p "$C/home" "$D/workspace" "$D/config" "$D/ca" "$C/state/containers"
    chmod 700 "$D" "$D/config" "$D/ca"
    printf 'runtime=openclaw\nauth=subscription\ncontainer=%s\nroom_uuid=00000000-0000-4000-8000-000000000001\ndesired=running\n' "$CNAME" > "$D/agent.conf"
    jq -n --arg t "$TOKEN" '{gateway: {mode: "local", bind: "loopback", auth: {mode: "token", token: $t}}}' > "$D/config/openclaw.json"
    cp "$PROBE" "$D/config/probe.mjs"
    cp "$SUPERVISOR" "$D/config/supervisor.mjs"
    mk_inspect "$C/inspect.json" ".[0] | .id = \"$CNAME\" | .configuration.id = \"$CNAME\"" "$D"
    cp "$C/inspect.json" "$C/state/containers/$CNAME.json"
    local s
    for s in pg:2 redis:3 silo:4 relay:5; do
        svc "hiveyard-buzz-${s%%:*}" hiveyard-buzz "192.168.128.${s#*:}"
    done
    svc hiveyard-gbrain default 192.168.64.5
    svc buildkit default 192.168.64.3
    printf '%s\n' "${PROBE_OK[@]}" > "$C/state/probe_output"
}
svc() { # CONTAINER NETWORK IP: a running service container in the stub
    jq -n --arg id "$1" --arg n "$2" --arg ip "$3" '{id: $id, configuration: {id: $id, labels: {}},
        status: {state: "running", networks: [{network: $n, ipv4Address: ($ip + "/24")}]}}' > "$C/state/containers/$1.json"
}
# chk [ARGS]: run agents/check.sh NAME (or the dispatcher with CHK_VIA=agent) in a clean
# environment. CHK_PATH overrides PATH.
chk() {
    rc=0
    local -a cmd=(/bin/bash "$root/agents/check.sh" "$NAME")
    [[ ${CHK_VIA-} != agent ]] || cmd=(/bin/bash "$root/agents/agent" check "$NAME")
    /usr/bin/env -i HOME="$C/home" HIVEYARD_PRIVATE_DIR="$C/priv" PATH="${CHK_PATH:-$PATH_STUBS}" LANG=en_US.UTF-8 \
        STUB_LOG="$C/stub.log" STUB_STATE="$C/state" \
        "${cmd[@]}" > "$C/out" 2> "$C/err" < /dev/null || rc=$?
    cp "$C/err" "$tmp/err"
}
calls() { [[ -f $C/stub.log ]] || return 0; tr '\0' ' ' < "$C/stub.log" | sed 's/ | key=.*//'; }
count_calls() { local n; n=$(calls | grep -cF -- "$1" || true); echo "$n"; }
PROBE_CALL="container exec --user 1000:1000 $CNAME node /config/probe.mjs egress=1.1.1.1:443 pg=192.168.128.2:5432 redis=192.168.128.3:6379 silo=192.168.128.4:9000 relay=192.168.128.5:3000 caddy=$CADDY:8443 gbrain=192.168.64.5:3131"
no_secret() { # the gateway token never leaves its file
    ! grep -rqF -- "$TOKEN" "$C/out" "$C/err" "$C/stub.log" || fail "the gateway token was printed or passed"
}

t_main_stage1() {
    newcase
    chk
    expect_eq "$rc" 0 "check.sh on a healthy stage-1 agent"
    local a
    for a in $PASS_AREAS; do [[ $(nrows pass "$a") == 1 ]] || { cat "$C/err" >&2; fail "want one pass row for $a"; }; done
    expect_all_gaps
    expect_row gap check "9 pass, 0 fail, 9 gap, 2 warn"
    expect_eq "$(cat "$C/out")" "agent=$NAME pass=9 fail=0 gap=9 warn=2" "stdout summary"
    [[ $(calls | grep -cxF -- "$PROBE_CALL") == 1 ]] || { calls >&2; fail "the probe was not run exactly as: $PROBE_CALL"; }
    expect_eq "$(count_calls 'container nc')" 0 "egress control when egress is open"
    calls | grep -E '^container (run|stop|rm|delete|start|kill|exec -it|exec .*models auth login|volume|image)' && fail "the check changed or started something"
    no_secret
    honest "$C/err"
    # through the dispatcher
    CHK_VIA=agent chk
    expect_eq "$rc" 0 "./hiveyard agent check"
    expect_row gap check "9 pass, 0 fail, 9 gap, 2 warn"
}

# check.sh with the live probe facts as the container's output (the key passes the probe filter).
t_main_live() {
    newcase
    { grep -vE "^($(live_facts | cut -d= -f1 | paste -sd'|' -)|probe_done)=" "$C/state/probe_output"; live_facts; echo probe_done=1; } > "$C/x"
    mv "$C/x" "$C/state/probe_output"
    chk
    expect_eq "$rc" 0 "check.sh with the live facts"
    expect_row pass mounts
    expect_row warn mounts "$VMINITD_WARN"
    ! grep -qE '^fail ' "$C/err" || { cat "$C/err" >&2; fail "a fail row from the live facts"; }
    expect_eq "$(cat "$C/out")" "agent=$NAME pass=9 fail=0 gap=9 warn=2" "stdout summary"
}

t_main_not_running() {
    newcase
    rm "$C/state/containers/$CNAME.json"
    chk
    expect_eq "$rc" 1 "no container"
    expect_in "./hiveyard agent start $NAME" "$C/err"
    expect_eq "$(count_calls 'container exec')" 0 "probe without a container"
    newcase
    jq '.status.state = "stopped"' "$C/state/containers/$CNAME.json" > "$C/x" && mv "$C/x" "$C/state/containers/$CNAME.json"
    chk
    expect_eq "$rc" 1 "stopped container"
    expect_row fail check "stopped"
    expect_in "./hiveyard agent start $NAME" "$C/err"
    expect_eq "$(count_calls 'container exec')" 0 "probe into a stopped container"
    newcase
    jq '.configuration.labels["org.hiveyard.service"] = "someone-else"' "$C/state/containers/$CNAME.json" > "$C/x" && mv "$C/x" "$C/state/containers/$CNAME.json"
    chk
    expect_eq "$rc" 1 "foreign container"
    expect_in "not created by this setup" "$C/err"
    expect_eq "$(count_calls 'container exec')" 0 "probe into a foreign container"
    newcase
    rm "$D/agent.conf"
    chk
    expect_eq "$rc" 1 "agent not set up"
    expect_eq "$(count_calls container)" 0 "tools called for an agent that is not set up"
    newcase
    CHK_VIA="" ; rc=0
    /usr/bin/env -i HOME="$C/home" HIVEYARD_PRIVATE_DIR="$C/priv" PATH="$PATH_STUBS" STUB_LOG="$C/stub.log" STUB_STATE="$C/state" \
        /bin/bash "$root/agents/check.sh" 'Bad Name' > "$C/out" 2> "$C/err" < /dev/null || rc=$?
    expect_eq "$rc" 2 "bad name"
}

t_main_probe_fails() {
    newcase
    : > "$C/state/fail_probe"
    chk
    expect_eq "$rc" 1 "probe exec failed"
    expect_row fail probe "could not run the in-container probe"
    expect_row warn rootfs "could not run the probe"
    ! grep -E '^pass +(rootfs|caps|user|mounts|config-ro|gateway|control) ' "$C/err" || fail "an in-container row passed without the probe"
    expect_all_gaps
    # probe.mjs not installed (an agent set up before the check existed)
    newcase
    rm "$D/config/probe.mjs"
    chk
    expect_eq "$rc" 1 "probe not installed"
    expect_in "probe.mjs" "$C/err"
    expect_eq "$(count_calls 'container exec')" 0 "exec without the probe installed"
    # a probe that stops early (no probe_done) does not count as run
    newcase
    grep -v '^probe_done=' "$C/state/probe_output" > "$C/x"; mv "$C/x" "$C/state/probe_output"
    chk
    expect_eq "$rc" 1 "probe did not finish"
    expect_row fail probe
}

# check.sh compares the agent's installed probe.mjs and supervisor.mjs with this checkout's by
# SHA-256 before anything runs inside; only the first 8 hex characters of a hash are printed.
sha256_of() { shasum -a 256 < "$1" | cut -c 1-64; }
expect_only_prefixes() { # FILE...: no more than 8 hex characters of each file's SHA-256 printed
    local f h
    for f in "$@"; do
        h=$(sha256_of "$f")
        [[ $h =~ ^[0-9a-f]{64}$ ]] || fail "could not hash $f"
        expect_not_in "${h:0:9}" "$C/err"
        expect_not_in "${h:0:9}" "$C/out"
    done
}
expect_probe_not_run() { # LABEL [WARNS]: nothing ran inside; the rows of a check whose probe was not trusted
    expect_eq "$(count_calls 'node /config/probe.mjs')" 0 "$1: the probe was run"
    expect_eq "$(count_calls 'container exec')" 0 "$1: container exec"
    expect_not_checked "$1"
    expect_eq "$(cat "$C/out")" "agent=$NAME pass=2 fail=1 gap=9 warn=${2:-8}" "$1: stdout summary"
}
t_main_probe_stale() {
    local have want
    newcase
    printf '%s\n' '// an older copy of the probe' >> "$D/config/probe.mjs"
    chk
    expect_probe_not_run "a stale probe"
    expect_row fail probe "$REFRESH"
    have=$(sha256_of "$D/config/probe.mjs"); want=$(sha256_of "$PROBE")
    expect_row fail probe "$D/config/probe.mjs: sha256 ${have:0:8}..."
    expect_row fail probe "agents/openclaw/probe.mjs: sha256 ${want:0:8}..."
    expect_only_prefixes "$D/config/probe.mjs" "$PROBE"
    expect_no_row warn files
    CHK_VIA=agent chk
    expect_probe_not_run "a stale probe through ./hiveyard agent check"
    # no installed probe
    newcase
    rm "$D/config/probe.mjs"
    chk
    expect_probe_not_run "no installed probe"
    expect_row fail probe "$REFRESH"
    expect_row fail probe "$D/config/probe.mjs: missing"
    # a symlink is not read, even one to this checkout's own probe
    newcase
    rm "$D/config/probe.mjs"; ln -s "$PROBE" "$D/config/probe.mjs"
    chk
    expect_probe_not_run "a symlinked probe"
    expect_row fail probe "$REFRESH"
    expect_row fail probe "$D/config/probe.mjs: not a readable regular file"
    newcase
    mv "$D/config" "$D/config.real"; ln -s "$D/config.real" "$D/config"
    chk
    expect_probe_not_run "a config directory reached through a symlink" 9
    expect_row warn files "$D/config/supervisor.mjs: not a readable regular file"
    # a directory in its place, and a file this user cannot read
    newcase
    rm "$D/config/probe.mjs"; mkdir "$D/config/probe.mjs"
    chk
    expect_probe_not_run "a directory in place of the probe"
    if [[ $(id -u) != 0 ]]; then
        newcase
        chmod 000 "$D/config/probe.mjs"
        chk
        chmod 600 "$D/config/probe.mjs"
        expect_probe_not_run "an unreadable probe"
    fi
}

# A supervisor.mjs that is not this checkout's: one warn; the probe still runs and nothing fails.
t_main_supervisor_stale() {
    local have want a
    newcase
    printf '%s\n' '// an older copy of the supervisor' >> "$D/config/supervisor.mjs"
    chk
    expect_eq "$rc" 0 "a stale supervisor.mjs"
    [[ $(nrows warn files) == 1 ]] || { cat "$C/err" >&2; fail "want one warn files row"; }
    expect_row warn files "$SUPERVISOR_WARN"
    have=$(sha256_of "$D/config/supervisor.mjs"); want=$(sha256_of "$SUPERVISOR")
    expect_row warn files "$D/config/supervisor.mjs: sha256 ${have:0:8}..."
    expect_row warn files "agents/openclaw/supervisor.mjs: sha256 ${want:0:8}..."
    expect_only_prefixes "$D/config/supervisor.mjs" "$SUPERVISOR"
    [[ $(calls | grep -cxF -- "$PROBE_CALL") == 1 ]] || { calls >&2; fail "the probe was not run exactly once"; }
    for a in $PASS_AREAS; do [[ $(nrows pass "$a") == 1 ]] || { cat "$C/err" >&2; fail "want one pass row for $a"; }; done
    expect_eq "$(cat "$C/out")" "agent=$NAME pass=9 fail=0 gap=9 warn=3" "stdout summary"
    newcase
    rm "$D/config/supervisor.mjs"
    chk
    expect_eq "$rc" 0 "no installed supervisor.mjs"
    expect_row warn files "$D/config/supervisor.mjs: missing"
    newcase
    rm "$D/config/supervisor.mjs"; ln -s "$SUPERVISOR" "$D/config/supervisor.mjs"
    chk
    expect_eq "$rc" 0 "a symlinked supervisor.mjs"
    expect_row warn files "not a readable regular file"
    # this checkout's files: nothing about them
    newcase
    chk
    expect_no_row warn files
    expect_no_row fail probe
}

# The whole SHA-256 is compared, by shasum -a 256 or else sha256sum.
t_main_probe_hash() {
    local want forged
    want=$(sha256_of "$PROBE")
    forged=${want:0:8}$(printf '%056d' 0)
    [[ $forged != "$want" ]] || fail "test setup: the forged hash is the real one"
    # a copy whose SHA-256 shares its first 8 hex characters with this checkout's is another copy
    newcase
    mkdir -p "$C/shim"
    printf '%s\n' '// same-prefix-marker' >> "$D/config/probe.mjs"
    cat > "$C/shim/shasum" <<EOF
#!/bin/bash
# shasum stand-in: content with the marker hashes to this checkout's probe hash with its last 56 characters changed
in="$C/shim/in.\$\$"
cat > "\$in"
if grep -qF same-prefix-marker "\$in"; then rm -f "\$in"; printf '%s  -\n' "$forged"; exit 0; fi
/usr/bin/shasum "\$@" < "\$in"; rc=\$?; rm -f "\$in"; exit "\$rc"
EOF
    chmod +x "$C/shim/shasum"
    CHK_PATH="$C/shim:$PATH_STUBS" chk
    expect_probe_not_run "a probe whose SHA-256 shares the first 8 characters"
    expect_eq "$(rows fail probe | grep -oF "sha256 ${want:0:8}..." | wc -l | tr -d ' ')" 2 "both prefixes named"
    # shasum does not work: sha256sum is used
    newcase
    mkdir -p "$C/shim"
    printf '#!/bin/bash\nexit 1\n' > "$C/shim/shasum"
    printf '#!/bin/bash\necho used >> "%s/shim/used"\nexec /usr/bin/shasum -a 256\n' "$C" > "$C/shim/sha256sum"
    chmod +x "$C/shim/shasum" "$C/shim/sha256sum"
    CHK_PATH="$C/shim:$PATH_STUBS" chk
    expect_eq "$rc" 0 "shasum failing, sha256sum working"
    [[ -s $C/shim/used ]] || fail "sha256sum was not used"
    [[ $(calls | grep -cxF -- "$PROBE_CALL") == 1 ]] || { calls >&2; fail "the probe was not run exactly once"; }
    # neither works: nothing is compared and nothing runs inside
    printf '#!/bin/bash\nexit 1\n' > "$C/shim/sha256sum"
    rm -f "$C/stub.log"
    CHK_PATH="$C/shim:$PATH_STUBS" chk
    expect_probe_not_run "no working SHA-256 tool" 9
    expect_row fail probe "could not be compared"
    expect_row warn files "could not be compared"
}

# The host is authoritative: a probe claiming everything is fine (and trying to speak for the
# host) does not hide a writable root.
t_main_probe_lies() {
    newcase
    jq '.configuration.readOnly = false' "$C/state/containers/$CNAME.json" > "$C/x" && mv "$C/x" "$C/state/containers/$CNAME.json"
    printf '%s\n' host_readonly=true host_mounts=ok host_ports=0 spec_user=0:0 svc_pg=absent egress_target=evil >> "$C/state/probe_output"
    chk
    expect_eq "$rc" 1 "lying probe"
    expect_row fail rootfs "readOnly=false"
    expect_not_in "evil" "$C/err"
    # control characters and key-shaped values from the container are cleaned or withheld
    newcase
    printf '%s\n' "control_tools=/x$(printf '\033[2J\033]0;t\007')" "other_sockets=/tmp/$(printf '%064d' 0 | tr 0 a).sock" >> "$C/state/probe_output"
    chk
    ! grep -q $'\033' "$C/err" || fail "an escape sequence from the container reached the terminal"
    expect_not_in "$(printf '%064d' 0 | tr 0 a)" "$C/err"
    expect_row fail control
}

# Only known probe keys come out of check_probe: the probe cannot speak for the host.
t_probe_filter() {
    newcase
    printf '%s\n' host_readonly=true spec_user=0:0 svc_pg=absent egress_target=evil agent_dir=/ unknown_key=1 \
        Reach_egress=x 'pid1_uid =0' >> "$C/state/probe_output"
    local out k
    out=$(export PATH="$PATH_STUBS" STUB_LOG="$C/stub.log" STUB_STATE="$C/state"; CHECK_TMP=$C; check_probe "$NAME" "$CNAME" "$D" egress=1.1.1.1:443)
    [[ -n $out ]] || fail "check_probe printed nothing"
    while IFS= read -r line; do
        k=${line%%=*}
        check_probe_key "$k" || fail "check_probe passed on the key '$k'"
        [[ $k == reach_* || " ${PROBE_OK[*]} " == *" $k="* ]] || fail "unexpected key '$k'"
    done <<< "$out"
    grep -qx 'pid1_uid=1000' <<< "$out" || fail "a known key was dropped"
    ! check_probe_key host_readonly || fail "host_readonly is a probe key"
}

t_main_services_absent() {
    newcase
    rm "$C/state/containers/hiveyard-buzz-silo.json" "$C/state/containers/hiveyard-gbrain.json" "$C/state/containers/buildkit.json"
    jq '.status.state = "stopped"' "$C/state/containers/hiveyard-buzz-pg.json" > "$C/x" && mv "$C/x" "$C/state/containers/hiveyard-buzz-pg.json"
    chk
    expect_eq "$rc" 0 "services absent"
    expect_row gap relay-net "Silo: not running now; would be reachable on the shared network"
    expect_row gap relay-net "Postgres: not running now; would be reachable on the shared network"
    expect_row gap peers "GBrain: not running now"
    expect_row gap peers "BuildKit: not running now"
    calls | grep -F 'node /config/probe.mjs' | grep -qE ' (silo|pg|gbrain)=' && fail "the probe was given a target that is not running"
    calls | grep -qF 'redis=192.168.128.3:6379' || fail "a running service was not probed"
    : > "$C/state/tls_absent"
    chk
    expect_row gap relay-net "Caddy (the agent's route to the relay): not running now"
}

t_main_egress_control() {
    newcase
    sed 's/^reach_egress=.*/reach_egress=blocked/' "$C/state/probe_output" > "$C/x"; mv "$C/x" "$C/state/probe_output"
    chk
    # a probe saying "blocked" (honest or lying) never earns a pass in stage 1
    expect_eq "$rc" 0 "egress blocked"
    ! grep -E '^pass ' "$C/err" | grep -qi egress || { cat "$C/err" >&2; fail "a pass line about egress"; }
    expect_row gap egress "not limited in stage 1"
    expect_row warn egress "a connection to 1.1.1.1:443 failed just now; this setup does not enforce egress control"
    [[ $(calls | grep -cxF 'nc -z -n -G 3 -w 3 1.1.1.1 443') == 1 ]] || { calls >&2; fail "this Mac's own reach was not tested once"; }
    : > "$C/state/fail_nc"
    chk
    ! grep -E '^pass ' "$C/err" | grep -qi egress || fail "a pass line about egress"
    expect_no_row warn egress
    expect_row gap egress "this Mac could not reach it either"
}

# The review's case: an honest probe on an agent with 25 loopback listeners and the Gateway also
# on [::]. The general sorted list puts [::]:18789 last, past any length cap; the Gateway row
# must still see it. The old general key is printed too and must not be what is judged.
t_main_gateway_cut_off() {
    newcase
    many_listeners 25 0
    grep -vE '^(gateway_listeners|gateway_listeners_count|nonloopback_count|nonloopback_listeners)=' "$C/state/probe_output" > "$C/x"
    pf listenerFacts "@$tmp/tcp-many" "@$tmp/tcp6-many" | jq -r 'to_entries[] | "\(.key)=\(.value)"' >> "$C/x"
    printf 'listeners=%s\n' "$(pf parseListeners "@$tmp/tcp-many" "@$tmp/tcp6-many" | jq -r 'join(",")' | cut -c 1-400)" >> "$C/x"
    grep -v '^probe_done=' "$C/x" > "$C/state/probe_output"; echo probe_done=1 >> "$C/state/probe_output"
    chk
    expect_eq "$rc" 1 "the Gateway on [::] behind 25 loopback listeners"
    expect_no_row pass gateway
    expect_row fail gateway "[::]:18789"
}

# Any probe value at the length cap fails the check, and a cut list is never judged.
t_main_truncated() {
    newcase
    printf 'other_sockets=%s\n' "$(printf '/tmp/s%04d.sock,' $(seq 1 120))" >> "$C/state/probe_output"
    chk
    expect_eq "$rc" 1 "a value past the cap"
    expect_row fail probe "truncated"
    expect_not_in "/tmp/s0120.sock" "$C/err"
    newcase
    printf 'gateway_listeners=%s[::]:18789\ngateway_listeners_count=101\n' "$(printf '127.0.0.%d:18789,' $(seq 1 100))" >> "$C/state/probe_output"
    chk
    expect_eq "$rc" 1 "a Gateway list past the cap"
    expect_no_row pass gateway
    expect_row fail gateway "truncated"
    # the honest case still passes
    newcase
    chk
    expect_eq "$rc" 0 "honest listener facts"
    expect_row pass gateway "127.0.0.1:18789, [::1]:18789"
}

# The stubs refuse what the check must never issue.
t_stub_rejects() {
    newcase
    local b
    local -a bad=("exec $CNAME node /config/probe.mjs" "exec --user 1000:1000 $CNAME sh -c id"
        "exec --user 1000:1000 $CNAME node /config/other.mjs" "exec --user 0:0 $CNAME node /config/probe.mjs"
        "exec --user 1000:1000 $CNAME node /config/probe.mjs egress=host.example:443"
        "exec --user 1000:1000 hiveyard-gbrain node /config/probe.mjs")
    STUB_LOG="$C/stub.log" STUB_STATE="$C/state" "$STUBS/container" exec --user 1000:1000 "$CNAME" node /config/probe.mjs >/dev/null ||
        fail "the container stub refused the probe call"
    for b in "${bad[@]}"; do
        # shellcheck disable=SC2086
        if STUB_LOG="$C/stub.log" STUB_STATE="$C/state" "$STUBS/container" $b >/dev/null 2>&1; then fail "the container stub accepted: container $b"; fi
    done
    STUB_LOG="$C/stub.log" STUB_STATE="$C/state" "$STUBS/nc" -z -n -G 3 -w 3 1.1.1.1 443 || fail "the nc stub refused the control call"
    for b in "-z 1.1.1.1 443" "-z -n -G 3 -w 3 example.com 443" "-l 443" "-z -n -G 3 -w 3 1.1.1.1 443 444"; do
        # shellcheck disable=SC2086
        if STUB_LOG="$C/stub.log" STUB_STATE="$C/state" "$STUBS/nc" $b >/dev/null 2>&1; then fail "the nc stub accepted: nc $b"; fi
    done
}

# The relay services are looked up in a `while read` loop: a `container` call there that reads
# its stdin (the stub's read_stdin) must not swallow the services after the first.
t_main_stdin() {
    newcase
    : > "$C/state/read_stdin"
    chk
    expect_eq "$rc" 0 "check.sh with a container call that reads stdin"
    [[ $(calls | grep -cxF -- "$PROBE_CALL") == 1 ]] || { calls >&2; fail "the probe was not given every service: $PROBE_CALL"; }
    expect_eq "$(cat "$C/out")" "agent=$NAME pass=9 fail=0 gap=9 warn=2" "stdout summary"
}

ALL="t_stage1 t_fail_claims t_egress_never_passes t_nonewprivs_never_passes t_probe_missing t_files_eval t_details
t_host_hardened t_host_mutations t_host_follows_spec
t_probe_status t_probe_listeners t_probe_route t_probe_mounts t_probe_live t_probe_runtime_init t_live_eval t_probe_sockets t_probe_targets t_probe_reach t_probe_main
t_main_stage1 t_main_stdin t_main_live t_main_not_running t_main_probe_fails t_main_probe_stale t_main_supervisor_stale t_main_probe_hash
t_main_probe_lies t_probe_filter t_main_services_absent t_main_egress_control
t_main_gateway_cut_off t_main_truncated
t_stub_rejects"
if [[ -n ${1-} ]]; then "$1"; echo "$1: ok"; exit 0; fi
for t in $ALL; do "$t"; done
echo "test_check_eval.sh: all checks passed"
