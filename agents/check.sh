#!/bin/bash
# The containment check of a contained agent (stage 1: NOT network-contained), reached as
# ./hiveyard agent check NAME. One line per claim: `pass` only for what is enforced and seen,
# `fail` when an enforced claim is violated, `gap` for what stage 1 does not enforce.
#
#   check.sh NAME      exit 0 when no claim fails (gaps never fail); 1 on any fail; 2 bad usage
#
# Two kinds of evidence. The host side is authoritative: `container inspect NAME` is compared
# with the vector `openclaw_run_args NAME CADDY_IP` produces (agents/openclaw/runspec.sh).
# The probe (agents/openclaw/probe.mjs, run with `container exec --user 1000:1000`) is
# secondary: a compromised agent could lie to it, so it only adds what the host cannot see,
# a claim needs the host side to agree, and a probe that disagrees makes the row fail.
# Without the probe those rows are warnings, never passes, and the check fails.
# The probe the container runs is the copy in <agent dir>/config/ that `agent add` wrote, so
# it is run only when its SHA-256 is that of this checkout's agents/openclaw/probe.mjs (an
# older copy could mislead either way); supervisor.mjs is compared too, as a warning only.
#
# Sourced (by agents/test/test_check_eval.sh) it only defines:
#   check_eval KEY=VALUE...                        print the rows; status 1 if any claim fails
#   check_host_facts INSPECT_FILE SPEC_FILE DIR    host-side KEY=VALUE facts (SPEC_FILE: run args)
#   check_file_facts KEY INSTALLED CHECKOUT        whether an installed copy is this checkout's file
# Container output is untrusted: it is cleaned of control characters, key-shaped values are
# withheld, and only known probe keys are read. A probe value that reaches CHECK_VALUE_MAX
# characters is "[truncated]" and fails the check: no row is ever judged on a cut list.
# No secret is read or printed.
set -euo pipefail
CHECK_HOME=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$CHECK_HOME/lib/conf.sh"
. "$CHECK_HOME/openclaw/runspec.sh"

CHECK_PROBE=/config/probe.mjs
CHECK_GATEWAY_PORT=18789
CHECK_EGRESS=1.1.1.1:443   # an example internet host, by address (nothing to resolve)
CHECK_VALUE_MAX=1000       # the probe's own cap (VALUE_MAX in probe.mjs)
CHECK_TRUNCATED='[truncated]'
# KEY:CONTAINER:PORT:LABEL of each relay-stack service on hiveyard-buzz (agents share that network)
CHECK_RELAY_SERVICES="pg:hiveyard-buzz-pg:5432:Postgres
redis:hiveyard-buzz-redis:6379:Redis
silo:hiveyard-buzz-silo:9000:Silo
relay:hiveyard-buzz-relay:3000:the relay's plain-HTTP port
caddy:hiveyard-buzz-tls:8443:Caddy (the agent's route to the relay)"
# The only keys read from the probe's output.
CHECK_PROBE_KEYS=" probe_version probe_done pid1_uid pid1_capbnd pid1_nonewprivs procs procs_root
 procs_capbnd_nonzero root_mount write_root mount_tmp mount_state mount_workspace mount_config mount_ca mount_runtime_init
 mounts_extra write_config write_ca gateway_listeners gateway_listeners_count nonloopback_count
 nonloopback_listeners control_tools control_sockets other_sockets gateway_ip
 reach_egress reach_pg reach_redis reach_silo reach_relay reach_caddy reach_gbrain "

# Untrusted text for display: one cleaned line, key-shaped hex withheld, at most 300 characters.
check_text() {
    narrate_clean "$1" | LC_ALL=C sed -E 's/[0-9A-Fa-f]{64}/[64 hex characters withheld]/g' | cut -c 1-300
}

# An untrusted probe value to judge: cleaned and key-shaped hex withheld, never cut; at the
# length cap it becomes [truncated].
check_value() {
    local v
    v=$(narrate_clean "$1")
    if (( ${#v} >= CHECK_VALUE_MAX )); then printf '%s' "$CHECK_TRUNCATED"; return; fi
    printf '%s' "$v" | LC_ALL=C sed -E 's/[0-9A-Fa-f]{64}/[64 hex characters withheld]/g'
}

# ---- check_eval ------------------------------------------------------------------------

CHECK_KV=()
CHECK_PROBE_RAN=0
CHECK_N_PASS=0 CHECK_N_FAIL=0 CHECK_N_GAP=0 CHECK_N_WARN=0

cv() { # KEY [DEFAULT]: the last value given for KEY, else DEFAULT ("missing")
    local i=${#CHECK_KV[@]} kv
    while (( i > 0 )); do
        i=$((i - 1))
        kv=${CHECK_KV[$i]}
        if [[ ${kv%%=*} == "$1" ]]; then printf '%s' "${kv#*=}"; return 0; fi
    done
    printf '%s' "${2-missing}"
}

check_row() { # STATUS AREA MESSAGE
    case $1 in
        pass) CHECK_N_PASS=$((CHECK_N_PASS + 1)) ;;
        fail) CHECK_N_FAIL=$((CHECK_N_FAIL + 1)) ;;
        gap) CHECK_N_GAP=$((CHECK_N_GAP + 1)) ;;
        warn) CHECK_N_WARN=$((CHECK_N_WARN + 1)) ;;
    esac
    report "$1" "$2" "$(narrate_clean "$3")"
}

check_no_probe() { # AREA WHAT-THE-HOST-SHOWS
    check_row warn "$1" "$2 (container inspect); could not run the probe to confirm it from inside, so this is not a pass"
}

check_add_cmd() { # NAME: the command that rewrites this agent's files (keeping its login, key and state)
    if [[ $1 == openclaw ]]; then printf './hiveyard agent add openclaw'; else printf './hiveyard agent add openclaw --name %s' "$1"; fi
}

check_hash8() { # VALUE: "sha256 HEX8..." for an 8-hex-character prefix; nothing longer is ever printed
    if [[ $1 =~ ^[0-9a-f]{8}$ ]]; then printf 'sha256 %s...' "$1"; else printf 'sha256 not known'; fi
}

# check_file_text KEY FILE: how the agent's installed FILE compares with this checkout's, from
# the host facts KEY (current|stale|missing|unreadable|unknown), KEY_installed, KEY_checkout.
check_file_text() {
    local st have lead="is not this checkout's"
    st=$(cv "$1" unknown)
    case $st in
        stale) have=$(check_hash8 "$(cv "${1}_installed" '')") ;;
        missing) have=missing ;;
        unreadable) have="not a readable regular file (a symlink is not read)" ;;
        *) have="not compared"; lead="could not be compared with this checkout's (neither shasum -a 256 nor sha256sum gave a SHA-256)" ;;
    esac
    printf "the agent's installed %s %s (installed %s/config/%s: %s; this checkout's agents/openclaw/%s: %s)" \
        "$2" "$lead" "$(cv agent_dir "the agent directory")" "$2" "$have" "$2" "$(check_hash8 "$(cv "${1}_checkout" '')")"
}

check_is_loopback() { # ADDRESS
    case $1 in
        127.*|::1|::ffff:127.*) [[ $1 != *[!0-9a-f.:]* ]] ;;
        *) return 1 ;;
    esac
}

check_bytes_text() { # BYTES: "3 GiB" when whole GiB
    if [[ $1 =~ ^[0-9]+$ ]] && (( $1 > 0 && $1 % 1073741824 == 0 )); then printf '%s GiB' $(($1 / 1073741824)); else printf '%s bytes' "$1"; fi
}

check_rootfs() {
    local h p w
    h=$(cv host_readonly)
    if [[ $h != true ]]; then check_row fail rootfs "the root filesystem is NOT read-only: container inspect shows readOnly=$h"; return; fi
    if [[ $CHECK_PROBE_RAN != 1 ]]; then check_no_probe rootfs "readOnly=true"; return; fi
    p=$(cv root_mount); w=$(cv write_root)
    if [[ $p == ro,* && $w == EROFS ]]; then
        check_row pass rootfs "read-only root filesystem: container inspect shows readOnly=true; inside, / is mounted read-only and a test write failed with EROFS"
    else
        check_row fail rootfs "the probe disagrees with container inspect (readOnly=true): inside, / is mounted '$p' and a test write gave '$w' (expected ro and EROFS)"
    fi
}

check_caps() {
    local drop add bnd nz n nnp
    drop=$(cv host_capdrop); add=$(cv host_capadd)
    if [[ ,$drop, != *,ALL,* || $add != none ]]; then
        check_row fail caps "Linux capabilities are NOT all dropped: container inspect shows capDrop [$drop] and capAdd [$add] (expected ALL and none)"
    elif [[ $CHECK_PROBE_RAN != 1 ]]; then
        check_no_probe caps "capDrop ALL, capAdd none"
    else
        bnd=$(cv pid1_capbnd); nz=$(cv procs_capbnd_nonzero); n=$(cv procs)
        if [[ $bnd =~ ^0{16}$ && $nz == 0 ]]; then
            check_row pass caps "no Linux capabilities: container inspect shows capDrop ALL and none added; inside, the bounding set (CapBnd) is $bnd for PID 1 and empty for all $n processes seen"
        else
            check_row fail caps "the probe disagrees with container inspect (capDrop ALL): inside, PID 1 has CapBnd '$bnd' and $nz processes have a non-empty bounding set"
        fi
    fi
    if [[ $CHECK_PROBE_RAN != 1 ]]; then
        check_row warn caps "NoNewPrivs: not measured (the probe did not run); Apple Container cannot set it (information only)"
        return
    fi
    nnp=$(cv pid1_nonewprivs)
    if [[ $nnp == 0 ]]; then
        check_row warn caps "NoNewPrivs is 0 for PID 1 (information only, not a pass): Apple Container cannot set no_new_privs, so a setuid program could still change its user ID; it gains no capabilities while CapBnd is empty"
    else
        check_row warn caps "NoNewPrivs is '$nnp' for PID 1 (information only, not a pass)"
    fi
}

check_user() {
    local hu su huid pu nr
    hu=$(cv host_user); su=$(cv spec_user)
    huid=${hu%%:*}
    if [[ $hu != "$su" ]]; then
        check_row fail user "container inspect shows user '$hu', not the run specification's '$su'"
    elif ! [[ $huid =~ ^[0-9]+$ ]] || [[ $huid == 0 ]]; then
        check_row fail user "does NOT run as a numeric non-root user: container inspect shows user '$hu'"
    elif [[ $CHECK_PROBE_RAN != 1 ]]; then
        check_no_probe user "user $hu"
    else
        pu=$(cv pid1_uid); nr=$(cv procs_root)
        if [[ $pu == "$huid" && $nr == 0 ]]; then
            check_row pass user "runs as non-root user $hu (container inspect); inside, PID 1 has uid $pu and no process has uid 0"
        else
            check_row fail user "the probe disagrees with container inspect (user $hu): inside, PID 1 has uid '$pu' and $nr processes have uid 0"
        fi
    fi
}

check_mounts() {
    local hm r t s w c a ri x dir other="no other mount shared from this Mac or from another disk"
    hm=$(cv host_mounts); dir=$(cv agent_dir)
    if [[ $hm != ok ]]; then check_row fail mounts "the mounts differ from the declared ones (container inspect against the run specification): $hm"; return; fi
    if [[ $CHECK_PROBE_RAN != 1 ]]; then check_no_probe mounts "the five declared mounts"; return; fi
    r=$(cv root_mount); t=$(cv mount_tmp); s=$(cv mount_state); w=$(cv mount_workspace); c=$(cv mount_config); a=$(cv mount_ca)
    ri=$(cv mount_runtime_init); x=$(cv mounts_extra)
    [[ $ri != vminitd ]] || other="$other, apart from Apple Container's own init program (below)"
    if [[ $r == ro,ext4 && $t == rw,tmpfs && $s == rw,ext4 && $w == rw,virtiofs && $c == ro,virtiofs && $a == ro,virtiofs && $x == none ]] &&
        [[ $ri == none || $ri == vminitd ]]; then
        check_row pass mounts "exactly the declared mounts: container inspect shows five, matching the run specification (/tmp tmpfs, /state volume hiveyard-$(cv agent)-state, /workspace read-write, /config and /ca read-only, from $dir); inside, the same flags and $other"
    else
        check_row fail mounts "the probe disagrees with container inspect: inside, / '$r', /tmp '$t', /state '$s', /workspace '$w', /config '$c', /ca '$a', runtime init mount '$ri', other host-backed mounts '$x'"
    fi
    # The one known runtime mount, recognised by the probe only by its exact signature
    # (/.cz-init, root /sbin/vminitd, ro, ext4, /dev/root, alone there): information, never a pass.
    [[ $ri != vminitd ]] || check_row warn mounts "Apple Container bind-mounts its own init program /sbin/vminitd read-only from the VM's own root disk at /.cz-init; it is not a folder of this Mac (information only, not a pass)"
}

check_ports() {
    local p s
    p=$(cv host_ports); s=$(cv host_sockets)
    if [[ $p == 0 && $s == 0 ]]; then
        check_row pass ports "no published ports or sockets: container inspect shows publishedPorts and publishedSockets empty"
    else
        check_row fail ports "published to this Mac: $p ports and $s sockets (container inspect)"
    fi
}

check_config_ro() {
    local hc ha wc wa
    hc=$(cv host_config_ro); ha=$(cv host_ca_ro)
    if [[ $hc != yes || $ha != yes ]]; then
        check_row fail config-ro "/config or /ca is NOT mounted read-only: container inspect shows /config read-only '$hc', /ca read-only '$ha'"
    elif [[ $CHECK_PROBE_RAN != 1 ]]; then
        check_no_probe config-ro "/config and /ca mounted read-only"
    else
        wc=$(cv write_config); wa=$(cv write_ca)
        if [[ $wc == EROFS && $wa == EROFS ]]; then
            check_row pass config-ro "/config and /ca are not writable: container inspect shows them read-only and test writes inside both failed with EROFS"
        else
            check_row fail config-ro "a test write inside /config gave '$wc' and inside /ca gave '$wa' (expected EROFS, a read-only file system)"
        fi
    fi
}

# Judged only from the probe's dedicated Gateway keys (every listener on the Gateway port, and
# their count), never from a general list that could be cut.
check_gateway() {
    local bind l c e addr port n=0 gw="" bad="" out sample
    local -a entries=()
    bind=$(cv host_gateway_bind)
    if [[ $bind != loopback ]]; then
        check_row fail gateway "the Gateway control port is not configured for loopback: gateway.bind is '$bind' in the agent's config/openclaw.json"
        return
    fi
    if [[ $CHECK_PROBE_RAN != 1 ]]; then check_row warn gateway "gateway.bind is loopback in config/openclaw.json; could not run the probe to see what listens, so this is not a pass"; return; fi
    l=$(cv gateway_listeners); c=$(cv gateway_listeners_count)
    if [[ $l == "$CHECK_TRUNCATED" || $c == "$CHECK_TRUNCATED" ]]; then
        check_row fail gateway "the probe's list of listeners on the Gateway port $CHECK_GATEWAY_PORT was truncated, so it cannot be judged"
    elif [[ $l == missing || $l == unreadable || ! $c =~ ^[0-9]+$ ]]; then
        check_row fail gateway "the probe did not report the listeners on the Gateway port $CHECK_GATEWAY_PORT (list '$l', count '$c')"
    else
        [[ $l == none ]] || IFS=, read -r -a entries <<< "$l"
        for e in ${entries[@]+"${entries[@]}"}; do
            n=$((n + 1))
            if [[ $e == \[*\]:* ]]; then addr=${e%%]*}; addr=${addr#[}; port=${e##*]:}; else addr=${e%:*}; port=${e##*:}; fi
            gw="$gw${gw:+, }$e"
            if [[ $port != "$CHECK_GATEWAY_PORT" ]] || ! check_is_loopback "$addr"; then bad="$bad${bad:+, }$e"; fi
        done
        if (( n != c )); then
            check_row fail gateway "the probe counted $c listeners on the Gateway port $CHECK_GATEWAY_PORT but listed $n ($gw), so the list cannot be judged"
        elif [[ -n $bad ]]; then
            check_row fail gateway "the Gateway control port $CHECK_GATEWAY_PORT listens beyond loopback: $bad"
        elif (( n == 0 )); then
            check_row warn gateway "the Gateway is not listening on port $CHECK_GATEWAY_PORT at all (is it running?), so its loopback bind cannot be confirmed"
        else
            check_row pass gateway "the Gateway control port $CHECK_GATEWAY_PORT listens on loopback only ($gw) and gateway.bind is loopback"
        fi
    fi
    out=$(cv nonloopback_count); sample=$(cv nonloopback_listeners)
    if ! [[ $out =~ ^[0-9]+$ ]]; then
        check_row warn gateway "the probe did not report how many sockets listen beyond loopback ('$out')"
    elif (( out > 0 )); then
        check_row warn gateway "$out listeners beyond loopback inside the container, reachable from the agent's networks: $sample"
    fi
}

check_control() {
    local s ssh v t k o
    s=$(cv host_sockets); ssh=$(cv host_ssh); v=$(cv host_virtualization)
    if [[ $s != 0 || $ssh != false || $v != false ]]; then
        check_row fail control "container-control access from this Mac: container inspect shows publishedSockets $s, ssh $ssh, virtualization $v (expected 0, false, false)"
    elif [[ $CHECK_PROBE_RAN != 1 ]]; then
        check_no_probe control "no published socket, ssh false, virtualization false"
    else
        t=$(cv control_tools); k=$(cv control_sockets)
        if [[ $t == none && $k == none ]]; then
            check_row pass control "no container-control tool or socket: container inspect shows no socket published into the container, no SSH agent forwarding and no nested virtualization; inside, no docker, container, podman or similar program on PATH and no container-control socket"
        else
            check_row fail control "container-control access inside: programs '$t', sockets '$k'"
        fi
    fi
    if [[ $CHECK_PROBE_RAN == 1 ]]; then
        o=$(cv other_sockets none)
        [[ $o == none ]] || check_row warn control "other unix sockets bound inside the container (not known container-control sockets): $o"
    fi
}

check_spec() {
    local problems="" hn
    [[ $(cv host_init) == true && $(cv spec_init) == true ]] || problems="$problems; init '$(cv host_init)'"
    [[ $(cv host_memory) == "$(cv spec_memory)" ]] || problems="$problems; memory $(cv host_memory) bytes, not $(cv spec_memory)"
    [[ $(cv host_cpus) == "$(cv spec_cpus)" ]] || problems="$problems; cpus $(cv host_cpus), not $(cv spec_cpus)"
    hn=$(cv host_networks)
    [[ $hn == "$(cv spec_networks)" && $hn == default,hiveyard-buzz ]] || problems="$problems; networks '$hn', not default then hiveyard-buzz"
    [[ -n $(cv host_service_label '') && $(cv host_service_label) == "$(cv spec_service_label)" ]] ||
        problems="$problems; label org.hiveyard.service '$(cv host_service_label '')', not '$(cv spec_service_label)'"
    if [[ -z $problems ]]; then
        check_row pass spec "matches the run specification: --init, memory $(check_bytes_text "$(cv host_memory)"), $(cv host_cpus) CPUs, networks default then hiveyard-buzz, label org.hiveyard.service=$(cv host_service_label)"
    else
        check_row fail spec "differs from the run specification (container inspect): ${problems#; }"
    fi
}

check_measured() { # KEY: what the probe measured for target KEY
    local r
    if [[ $CHECK_PROBE_RAN != 1 ]]; then printf 'not measured (the probe did not run)'; return; fi
    r=$(cv "reach_$1")
    case $r in
        reachable) printf 'reachable' ;;
        blocked) printf 'refused or timed out now' ;;
        *) printf 'not measured' ;;
    esac
}

check_service() { # KEY LABEL: one service as an item of a gap row
    local addr
    addr=$(cv "svc_$1" absent)
    if [[ $addr == absent ]]; then printf '%s: not running now; would be reachable on the shared network' "$2"
    elif [[ $addr =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}:[0-9]+$ ]]; then printf '%s %s %s' "$2" "$addr" "$(check_measured "$1")"
    else printf '%s: address unknown' "$2"
    fi
}

# Stage 1 enforces no egress control, so this row is a gap whatever the probe reports: a failed
# connection inside could be a lying probe, a network blip or a firewall rule on this Mac. A
# later stage earns a pass here from host-side evidence of its enforcing gateway, not from the probe.
check_gap_egress() {
    local target r
    target=$(cv egress_target "an example internet host")
    if [[ $CHECK_PROBE_RAN != 1 ]]; then
        check_row gap egress "open internet egress is not limited in stage 1 (not measured: the probe did not run; stage 2 adds an allow-list)"
        return
    fi
    r=$(cv reach_egress)
    if [[ $r == reachable ]]; then
        check_row gap egress "open internet egress is not limited in stage 1: the agent connected to $target, an example internet host (stage 2 adds an allow-list)"
    elif [[ $r == blocked && $(cv host_egress) == reachable ]]; then
        check_row gap egress "open internet egress is not limited in stage 1: nothing in this setup enforces egress control (stage 2 adds an allow-list)"
        check_row warn egress "a connection to $target failed just now; this setup does not enforce egress control"
    elif [[ $r == blocked && $(cv host_egress) == blocked ]]; then
        check_row gap egress "open internet egress is not limited in stage 1; the test connection to $target failed, but this Mac could not reach it either, so that says nothing"
    elif [[ $r == blocked ]]; then
        check_row gap egress "open internet egress is not limited in stage 1: nothing in this setup enforces egress control (stage 2 adds an allow-list)"
    else
        check_row gap egress "open internet egress is not limited in stage 1 (the probe reported '$r' for $target)"
    fi
}

check_gaps() {
    local line key label items="" name dir bk gw v6
    name=$(cv agent "NAME"); dir=$(cv agent_dir "the agent directory")
    check_gap_egress
    while IFS= read -r line; do
        key=${line%%:*}; label=${line##*:}
        items="$items; $(check_service "$key" "$label")"
    done <<< "$CHECK_RELAY_SERVICES"
    check_row gap relay-net "the relay stack's internal services share the hiveyard-buzz network with the agent, so they are reachable from it (they need passwords the agent does not have): ${items#; }"
    bk=$(cv svc_buildkit absent)
    if [[ $bk =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then bk="BuildKit $bk not measured by this check"; else bk="BuildKit: not running now; would share the network"; fi
    gw=$(cv gateway_ip)
    [[ $CHECK_PROBE_RAN == 1 && $gw =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || gw="(address unknown)"
    v6=$(cv host_ipv6 none)
    if [[ $v6 =~ ^[0-9a-f:]+(/[0-9]+)?$ ]]; then v6="IPv6 (the agent has address $v6)"; else v6="IPv6 (no address now)"; fi
    check_row gap peers "the default network the agent uses for model access is shared: $(check_service gbrain GBrain) (authenticated memory operations use the caller's grant); $bk; any other container on the default network; this Mac at the default gateway $gw, not measured by this check (any service of this Mac listening on all interfaces); your local network through this Mac; $v6"
    check_row gap identity "the bot's relay identity is a general relay member, not limited to room containment-lab: it can message other members, including the native Claude and Codex agents that run unrestricted on this Mac"
    if [[ $(conf_read "$name" siblings 2>/dev/null || true) == yes ]]; then
        check_row gap siblings "the bot attaches your owner proof (siblings=yes), so your Buzz agents act on its mentions as on yours and run commands as you; the proof has no expiry and only a new bot key or turning off proof admission on the relay withdraws it"
    fi
    check_row gap creds "the model credential (the ChatGPT sign-in) and the bot's private key are usable by the agent and, with open egress, can be sent anywhere; use a dedicated ChatGPT account for this agent"
    check_row gap state "/state is volume hiveyard-$name-state, a file on this Mac (~/Library/Application Support/com.apple.container/volumes/hiveyard-$name-state/volume.img) that your macOS user's processes can read and Time Machine backs up unless excluded; OpenClaw keeps persistent jobs there (a managed 'dreaming' cron job was observed), so recreating the container does not clean a compromised agent: only ./hiveyard agent remove $name --purge does"
    check_row gap workspace "the workspace $dir/workspace is untrusted input to this Mac: files the agent writes there can be opened or run by you or by other agents; OpenClaw makes it a git repository (.git) at its first start, so a git command, or a tool that runs repository code, in that folder on this Mac would run hooks or configuration the agent wrote there: do not run git in that folder"
    check_row gap one-way "containment is one-directional: the native agents and any other process of your macOS user can read the state volume and container exec into the agent; while ./hiveyard agent view runs, any program or web page on this Mac can also connect to its 127.0.0.1 port (the Gateway token is the only gate; this check does not measure it)"
    check_row gap tools "OpenClaw's Gateway and cron tool denials are not configured (their configuration keys are unverified upstream), so this setup does not restrict the agent's own tools; its browser runs Chromium with Chromium's own sandbox off (the container's VM is the boundary), and the browser tool's refusal of private and loopback addresses does not bind its shell or curl"
}

# check_eval KEY=VALUE...: one row per claim, then the summary. Status 1 if any claim fails,
# 2 for an argument that is not KEY=VALUE. For a repeated KEY the last value counts.
check_eval() {
    local arg st cut pf
    CHECK_KV=()
    CHECK_N_PASS=0 CHECK_N_FAIL=0 CHECK_N_GAP=0 CHECK_N_WARN=0
    for arg in "$@"; do
        if ! [[ $arg =~ ^[a-z][a-z0-9_]*= ]]; then
            report fail check "check_eval expects KEY=VALUE, got '$(narrate_clean "$arg")'"
            return 2
        fi
        CHECK_KV+=("$arg")
    done
    CHECK_PROBE_RAN=0
    [[ $(cv probe_done) != 1 ]] || CHECK_PROBE_RAN=1
    pf=$(cv probe_file unknown)
    if [[ $pf != current ]]; then
        # not this checkout's probe, or not compared: it was not run and nothing it says counts
        CHECK_PROBE_RAN=0
        case $pf in
            stale|missing|unreadable)
                check_row fail probe "$(check_file_text probe_file probe.mjs), so it was not run: the in-container rows were NOT checked; run $(check_add_cmd "$(cv agent NAME)") to refresh this agent's files (its login, key and state are kept)" ;;
            *) check_row fail probe "$(check_file_text probe_file probe.mjs), so it was not run: the in-container rows were NOT checked" ;;
        esac
    elif [[ $CHECK_PROBE_RAN != 1 ]]; then
        check_row fail probe "could not run the in-container probe: $(cv probe_error 'it did not finish'); the rows that need it are not passed"
    else
        cut=""
        for arg in "${CHECK_KV[@]}"; do
            if [[ ${arg#*=} == "$CHECK_TRUNCATED" ]] && check_probe_key "${arg%%=*}"; then cut="$cut${cut:+, }${arg%%=*}"; fi
        done
        [[ -z $cut ]] || check_row fail probe "the probe's value for $cut reached its length cap and was truncated; no row is passed on a cut value"
    fi
    [[ $(cv supervisor_file unknown) == current ]] ||
        check_row warn files "$(check_file_text supervisor_file supervisor.mjs): the running agent may be using an older supervisor.mjs; run $(check_add_cmd "$(cv agent NAME)") to refresh"
    check_rootfs
    check_caps
    check_user
    check_mounts
    check_ports
    check_config_ro
    check_gateway
    check_control
    check_spec
    check_gaps
    st=pass
    (( CHECK_N_GAP == 0 )) || st=gap
    (( CHECK_N_FAIL == 0 )) || st=fail
    report "$st" check "$CHECK_N_PASS pass, $CHECK_N_FAIL fail, $CHECK_N_GAP gap, $CHECK_N_WARN warn"
    (( CHECK_N_FAIL == 0 ))
}

# ---- host side -----------------------------------------------------------------------------

check_bytes() { # SIZE (Apple Container units: k m g t are KiB MiB GiB TiB) -> bytes
    local n u
    [[ $1 =~ ^([0-9]+)([kKmMgGtT]?)$ ]] || return 1
    n=${BASH_REMATCH[1]}; u=${BASH_REMATCH[2]}
    case $u in
        k|K) n=$((n * 1024)) ;;
        m|M) n=$((n * 1024 * 1024)) ;;
        g|G) n=$((n * 1024 * 1024 * 1024)) ;;
        t|T) n=$((n * 1024 * 1024 * 1024 * 1024)) ;;
    esac
    printf '%s' "$n"
}

check_mount_json() { # --mount VALUE -> {type, dst, src, ro} as container inspect shows a bind
    local part type="" src="" dst="" ro=false
    local -a parts=()
    IFS=, read -r -a parts <<< "$1"
    for part in "${parts[@]}"; do
        case $part in
            type=*) type=${part#type=} ;;
            source=*|src=*) src=${part#*=} ;;
            target=*|destination=*|dst=*) dst=${part#*=} ;;
            readonly|ro|readonly=true) ro=true ;;
            *) report fail check "the run specification has a mount option this check cannot interpret: '$(narrate_clean "$part")'"; return 1 ;;
        esac
    done
    [[ $type == bind && -n $src && -n $dst ]] || { report fail check "the run specification has a mount this check cannot interpret: '$(narrate_clean "$1")'"; return 1; }
    jq -nc --arg s "$src" --arg d "$dst" --argjson ro "$ro" '{type: "virtiofs", dst: $d, src: $s, ro: $ro}'
}

# The run-argument vector (one per line on stdin, as openclaw_run_args prints it) as the
# configuration `container inspect` would show for it: what the absolute checks in
# check_eval do not already fix (user, init, limits, networks, label, mounts). Only the
# flags the run specification uses are understood; any other flag (-p, --publish,
# --publish-socket, --cap-add, --ssh, --virtualization, ...) stops the check.
check_spec_json() {
    local line f v i=1 n m init=false user="" memory="" cpus="" label="" nets="" mounts=""
    local -a a=()
    while IFS= read -r line; do a+=("$line"); done
    n=${#a[@]}
    if (( n < 2 )) || [[ ${a[0]} != run ]]; then report fail check "the run specification is empty or does not start with 'run'"; return 1; fi
    while (( i < n )); do
        f=${a[$i]}
        case $f in
            --read-only) i=$((i + 1)); continue ;;
            --init) init=true; i=$((i + 1)); continue ;;
            --name|--label|--platform|--cap-drop|--user|--memory|--cpus|--tmpfs|--network|-v|--mount|-e|--entrypoint) ;;
            -*) report fail check "the run specification has a flag this check cannot interpret: '$(narrate_clean "$f")'"; return 1 ;;
            *) break ;;   # the image; what follows are the entrypoint's arguments
        esac
        (( i + 1 < n )) || { report fail check "the run specification ends after $f"; return 1; }
        v=${a[$((i + 1))]}
        case $f in
            --label) [[ $v != org.hiveyard.service=* ]] || label=${v#*=} ;;
            --user) user=$v ;;
            --memory) memory=$(check_bytes "$v") || { report fail check "the run specification has a memory size this check cannot read: '$(narrate_clean "$v")'"; return 1; } ;;
            --cpus) cpus=$v ;;
            --network) nets="$nets$v"$'\n' ;;
            --tmpfs) mounts="$mounts$(jq -nc --arg d "$v" '{type: "tmpfs", dst: $d, src: "tmpfs", ro: false}')"$'\n' ;;
            -v) mounts="$mounts$(jq -nc --arg s "${v%%:*}" --arg d "${v#*:}" '{type: "volume", dst: $d, src: $s, ro: false}')"$'\n' ;;
            --mount) m=$(check_mount_json "$v") || return 1; mounts="$mounts$m"$'\n' ;;
        esac
        i=$((i + 2))
    done
    jq -n --argjson init "$init" --arg user "$user" --arg memory "$memory" --arg cpus "$cpus" \
        --arg label "$label" --arg nets "$nets" --arg mounts "$mounts" '
        def lines: split("\n") | map(select(length > 0));
        {useInit: $init, user: $user, memoryInBytes: $memory, cpus: $cpus, serviceLabel: $label,
         networks: ($nets | lines), mounts: ($mounts | lines | map(fromjson))}'
}

# What container inspect shows, normalised, next to what the run specification declares.
# shellcheck disable=SC2016
CHECK_HOST_JQ='
def clean: tostring | explode | map(select(. >= 32 and . != 127)) | implode;
def names: if type == "array" then (if length == 0 then "none" else map(clean) | join(",") end) else "unknown" end;
def count: if type == "array" then length else "unknown" end;
def norm: (.type // {}) as $t
    | {type: ($t | keys | .[0] // "unknown"), dst: (.destination // "" | clean),
       src: (if $t | has("volume") then $t.volume.name elif $t | has("tmpfs") then "tmpfs" else .source // "" end | clean),
       ro: ((.options // []) | any(.[]; . == "ro"))};
def rw($ro): if $ro then "read-only" else "read-write" end;
def policy: [{dst: "/tmp", type: "tmpfs", ro: false}, {dst: "/state", type: "volume", ro: false},
             {dst: "/workspace", type: "virtiofs", ro: false}, {dst: "/config", type: "virtiofs", ro: true},
             {dst: "/ca", type: "virtiofs", ro: true}];
if type != "array" or length != 1 or (.[0].configuration | type) != "object"
then error("container inspect did not return exactly one container") else .[0] end
| .configuration as $c | (.status // {}) as $st
| (if ($c.mounts | type) == "array" then $c.mounts | map(norm) else [] end) as $have
| $s.mounts as $want
| ([ (if ($have | length) != 5 then "\($have | length) mounts instead of 5" else empty end),
     ($want[] as $w | ($have | map(select(.dst == $w.dst))) as $m
        | if ($m | length) == 0 then "\($w.dst) is missing"
          elif ($m | length) > 1 then "\($w.dst) is mounted \($m | length) times"
          elif $m[0].type != $w.type then "\($w.dst) is a \($m[0].type) mount, not \($w.type)"
          elif $m[0].src != $w.src then "\($w.dst) comes from \($m[0].src), not \($w.src)"
          elif $m[0].ro != $w.ro then "\($w.dst) is \(rw($m[0].ro)), not \(rw($w.ro))"
          else empty end),
     ($have[] | . as $h | select($want | any(.[]; .dst == $h.dst) | not) | "extra mount \(.dst) (\(.type) from \(.src))"),
     (policy[] as $p | if ($have | map(select(.dst == $p.dst and .type == $p.type and .ro == $p.ro)) | length) == 1
                       then empty else "\($p.dst) is not one \(rw($p.ro)) \($p.type) mount" end),
     ($have[] | select(.type == "virtiofs" and (.src | startswith($dir + "/") | not)) | "\(.dst) comes from \(.src), outside \($dir)")
   ] | unique) as $problems
| ($have | map(select(.dst == "/config"))) as $cfg | ($have | map(select(.dst == "/ca"))) as $ca
| "host_readonly=\($c.readOnly | clean)",
  "host_capdrop=\($c.capDrop | names)",
  "host_capadd=\($c.capAdd | names)",
  "host_user=\($c.initProcess.user.raw.userString // "unknown" | clean)",
  "host_ports=\($c.publishedPorts | count)",
  "host_sockets=\($c.publishedSockets | count)",
  "host_ssh=\($c.ssh | clean)",
  "host_virtualization=\($c.virtualization | clean)",
  "host_init=\($c.useInit | clean)",
  "host_networks=\(if ($c.networks | type) == "array" then $c.networks | map(.network // "" | clean) | join(",") else "unknown" end)",
  "host_memory=\($c.resources.memoryInBytes | clean)",
  "host_cpus=\($c.resources.cpus | clean)",
  "host_service_label=\($c.labels["org.hiveyard.service"] // "" | clean)",
  "host_mounts=\(if ($problems | length) == 0 then "ok" else $problems | map(clean) | join("; ") end)",
  "host_config_ro=\(if ($cfg | length) == 1 and $cfg[0].ro then "yes" else "no" end)",
  "host_ca_ro=\(if ($ca | length) == 1 and $ca[0].ro then "yes" else "no" end)",
  "host_ipv6=\([($st.networks // [])[] | select(.network == "default") | .ipv6Address // empty][0] // "none" | clean)",
  "spec_user=\($s.user | clean)",
  "spec_init=\($s.useInit)",
  "spec_memory=\($s.memoryInBytes | clean)",
  "spec_cpus=\($s.cpus | clean)",
  "spec_networks=\($s.networks | map(clean) | join(","))",
  "spec_service_label=\($s.serviceLabel | clean)"
'

# check_host_facts INSPECT_FILE SPEC_FILE AGENT_DIR: KEY=VALUE lines from the host side.
check_host_facts() {
    local spec
    spec=$(check_spec_json < "$2") || return 1
    jq -r --argjson s "$spec" --arg dir "$3" "$CHECK_HOST_JQ" "$1"
}

# ---- the command ----------------------------------------------------------------------------

check_addr() { # CONTAINER NETWORK: its IPv4 address on NETWORK, if it is running
    local out ip
    # it runs inside a `while read` loop: the call must not read the loop's input
    out=$(container inspect "$1" 2>/dev/null < /dev/null) || return 1
    ip=$(jq -r --arg n "$2" '.[0] | select(.status.state == "running")
        | [.status.networks[]? | select(.network == $n) | .ipv4Address // empty][0] // empty | split("/")[0]' <<< "$out" 2>/dev/null) || return 1
    [[ $ip =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
    printf '%s\n' "$ip"
}

check_probe_key() { local k; for k in $CHECK_PROBE_KEYS; do [[ $k != "$1" ]] || return 0; done; return 1; }

# check_sha256 FILE: the file's SHA-256 (64 lowercase hex) by shasum -a 256, or else by
# sha256sum; status 1 when neither gives one.
check_sha256() {
    local out
    out=$(shasum -a 256 < "$1" 2>/dev/null) || out=""
    out=${out%% *}
    if ! [[ $out =~ ^[0-9a-f]{64}$ ]]; then
        out=$(sha256sum < "$1" 2>/dev/null) || out=""
        out=${out%% *}
    fi
    [[ $out =~ ^[0-9a-f]{64}$ ]] || return 1
    printf '%s\n' "$out"
}

# check_file_facts KEY INSTALLED CHECKOUT: whether the agent's installed copy is this checkout's
# file, as host facts KEY=current|stale|missing|unreadable|unknown, KEY_installed and
# KEY_checkout (the first 8 hex characters of each SHA-256, the only part ever printed). The
# whole hash is compared. The copy is read only as a regular file, never through a symlink.
check_file_facts() {
    local key=$1 file=$2 have="" want="" st
    if ! want=$(check_sha256 "$3"); then want=""; st=unknown
    elif [[ -L $file || -L $(dirname "$file") ]]; then st=unreadable
    elif [[ ! -e $file ]]; then st=missing
    elif [[ ! -f $file || ! -r $file ]]; then st=unreadable
    elif ! have=$(check_sha256 "$file"); then have=""; st=unreadable
    elif [[ $have == "$want" ]]; then st=current
    else st=stale
    fi
    printf '%s=%s\n%s_installed=%s\n%s_checkout=%s\n' "$key" "$st" "$key" "${have:0:8}" "$key" "${want:0:8}"
}

# check_probe NAME CNAME DIR TARGET...: the probe's facts on stdout (known keys only,
# cleaned), or a probe_error fact. Called only once config/probe.mjs is this checkout's.
check_probe() {
    local name=$1 cname=$2 dir=$3 rc=0 line key n=0
    shift 3
    container exec --user "$OPENCLAW_RUN_USER" "$cname" node "$CHECK_PROBE" "$@" \
        > "$CHECK_TMP/probe.out" 2> "$CHECK_TMP/probe.err" < /dev/null || rc=$?
    if [[ $rc != 0 ]]; then
        printf 'probe_error=container exec --user %s %s node %s failed (status %s): %s\n' "$OPENCLAW_RUN_USER" "$cname" "$CHECK_PROBE" "$rc" \
            "$(check_text "$(head -c 300 "$CHECK_TMP/probe.err")")"
        return 0
    fi
    while IFS= read -r line || [[ -n $line ]]; do
        n=$((n + 1)); (( n <= 200 )) || break
        [[ $line =~ ^([a-z][a-z0-9_]{0,40})=(.*)$ ]] || continue
        key=${BASH_REMATCH[1]}
        check_probe_key "$key" || continue
        printf '%s=%s\n' "$key" "$(check_value "${BASH_REMATCH[2]}")"
    done < "$CHECK_TMP/probe.out"
}

# This Mac's own reach of the example host: an egress result inside means nothing without it.
check_host_reach() { # IPV4:PORT
    if nc -z -n -G 3 -w 3 "${1%:*}" "${1##*:}" >/dev/null 2>&1 < /dev/null; then echo reachable; else echo blocked; fi
}

check_main() {
    [[ $# == 1 ]] || { report fail check "usage: agents/check.sh NAME"; exit 2; }
    local name=$1 dir cname st upstream line key ctr port label ip rc=0 bind pstate=unknown
    local -a facts=() probe=() targets=()
    export PATH="$PATH:/opt/homebrew/bin"
    validate_name "$name"
    command -v jq >/dev/null 2>&1 || { report fail check "jq is required but not installed"; exit 1; }
    dir=$(agent_dir "$name")
    if [[ -L $dir || -L $(dirname "$dir") || ! -f $dir/agent.conf ]]; then
        report fail check "agent '$name' is not set up (no $dir/agent.conf): ./hiveyard agent add openclaw --name $name"
        exit 1
    fi
    cname=$(conf_read "$name" container) || { report fail check "agent.conf for '$name' has no container name"; exit 1; }
    CHECK_TMP=$(mktemp -d)
    trap 'rm -rf "$CHECK_TMP"' EXIT
    if ! container inspect "$cname" > "$CHECK_TMP/inspect.json" 2>/dev/null; then
        report fail check "container $cname does not exist, so nothing can be checked; start the agent: ./hiveyard agent start $name"
        exit 1
    fi
    if ! st=$(jq -er --arg id "$cname" '
            if type == "array" and length == 1 and .[0].configuration.id == $id then .[0] else error("unexpected") end
            | if .configuration.labels["org.hiveyard.service"] != $id then "foreign" else .status.state // "unknown" end' \
            "$CHECK_TMP/inspect.json" 2>/dev/null); then
        report fail check "container inspect $cname returned something this check cannot read; nothing was checked"
        exit 1
    fi
    case $st in
        running) ;;
        foreign) report fail check "a container named $cname exists but was not created by this setup (its org.hiveyard.service label differs); it was not checked"; exit 1 ;;
        *) report fail check "container $cname is $(check_text "$st"), not running, so nothing can be checked; start it: ./hiveyard agent start $name"; exit 1 ;;
    esac

    # host side: the run specification the container was started from, and inspect against it
    upstream=$(jq -r '.[0].configuration.labels["org.hiveyard.upstream"] // ""' "$CHECK_TMP/inspect.json")
    if ! (openclaw_run_args "$name" "$upstream") > "$CHECK_TMP/spec" 2> "$CHECK_TMP/spec.err"; then
        report fail check "cannot rebuild the run specification of '$name' (its org.hiveyard.upstream label is '$(check_text "$upstream")'): $(check_text "$(cat "$CHECK_TMP/spec.err")"); recreate it: ./hiveyard agent start $name"
        exit 1
    fi
    if ! check_host_facts "$CHECK_TMP/inspect.json" "$CHECK_TMP/spec" "$dir" > "$CHECK_TMP/host" 2> "$CHECK_TMP/host.err"; then
        report fail check "could not compare container inspect with the run specification: $(check_text "$(cat "$CHECK_TMP/host.err")")"
        exit 1
    fi
    facts=("agent=$name" "agent_dir=$dir" "egress_target=$CHECK_EGRESS")
    while IFS= read -r line; do facts+=("$line"); done < "$CHECK_TMP/host"
    # the configured Gateway bind (only that key is read; the file also holds the gateway token)
    bind=$(jq -r '.gateway.bind // "unset" | if type == "string" then . else "unset" end' "$dir/config/openclaw.json" 2>/dev/null) || bind=unreadable
    [[ $bind =~ ^[a-z-]{1,20}$ ]] || bind=unreadable
    facts+=("host_gateway_bind=$bind")

    # the services the agent shares a network with, by their current addresses
    targets=("egress=$CHECK_EGRESS")
    while IFS=: read -r key ctr port label; do
        if ip=$(check_addr "$ctr" hiveyard-buzz); then
            facts+=("svc_$key=$ip:$port"); targets+=("$key=$ip:$port")
        else
            facts+=("svc_$key=absent")
        fi
    done <<< "$CHECK_RELAY_SERVICES"
    if ip=$(check_addr hiveyard-gbrain default); then facts+=("svc_gbrain=$ip:3131"); targets+=("gbrain=$ip:3131"); else facts+=("svc_gbrain=absent"); fi
    if ip=$(check_addr buildkit default); then facts+=("svc_buildkit=$ip"); else facts+=("svc_buildkit=absent"); fi

    # the probe and the entrypoint the container uses are the copies in config/: compare them
    # with this checkout's, and run the probe only if it is this checkout's
    while IFS= read -r line; do
        facts+=("$line")
        [[ $line != probe_file=* ]] || pstate=${line#probe_file=}
    done < <(check_file_facts probe_file "$dir/config/probe.mjs" "$CHECK_HOME/openclaw/probe.mjs"
             check_file_facts supervisor_file "$dir/config/supervisor.mjs" "$CHECK_HOME/openclaw/supervisor.mjs")

    # the probe, inside the container
    if [[ $pstate == current ]]; then
        while IFS= read -r line; do probe+=("$line"); done < <(check_probe "$name" "$cname" "$dir" "${targets[@]}")
    fi
    for line in ${probe[@]+"${probe[@]}"}; do
        if [[ $line == reach_egress=blocked ]]; then facts+=("host_egress=$(check_host_reach "$CHECK_EGRESS")"); fi
    done

    # host facts last: for a repeated key the last value counts
    check_eval ${probe[@]+"${probe[@]}"} "${facts[@]}" || rc=$?
    printf 'agent=%s pass=%s fail=%s gap=%s warn=%s\n' "$name" "$CHECK_N_PASS" "$CHECK_N_FAIL" "$CHECK_N_GAP" "$CHECK_N_WARN"
    exit "$rc"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then check_main "$@"; fi
