#!/bin/bash
# Exercise the agent dispatcher (agents/agent) and the front door's up, status, down
# and agent commands with the stub `container` and `buzz` programs and the recorded
# fixtures: no real container, relay, network, credentials, ~/.hiveyard or
# ~/.local/state is touched. Every case runs in a fresh directory with a clean
# environment (env -i): a temp HOME, HIVEYARD_PRIVATE_DIR and HIVEYARD_RELAY_STATE,
# and a PATH with the stubs first. The caller's environment carries SUPERVISOR_*
# variables and an exported owner key on purpose: neither may reach a container command.
#   test_agent.sh          run everything
#   test_agent.sh t_NAME   run one case
set -euo pipefail
export LC_ALL=C
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
expect_in() { grep -qF -- "$1" "$2" || { cat "$2" >&2 || true; fail "missing '$1' in $2"; }; }
expect_not_in() { ! grep -qF -- "$1" "$2" || { cat "$2" >&2 || true; fail "unexpected '$1' in $2"; }; }
# expect_call TEXT: some tool call (as calls prints it) contains TEXT.
expect_call() { calls | grep -qF -- "$1" || { calls >&2; fail "no call contains '$1'"; }; }
expect_eq() { [[ $1 == "$2" ]] || fail "$3: expected '$2', got '$1'"; }
mode_of() { stat -f %Lp "$1" 2>/dev/null || stat -c %a "$1"; }

STUBS=$root/agents/test/stubs
PATH_STUBS="$STUBS:/usr/bin:/bin:/usr/sbin:/sbin"
[[ $(PATH=$PATH_STUBS command -v container) == "$STUBS/container" ]] || fail "the container stub is not first on PATH"
for tool in jq openssl; do PATH=$PATH_STUBS command -v "$tool" >/dev/null || fail "$tool is required on $PATH_STUBS"; done

# Planted secrets: none may appear in any output, log or stub record.
OWNER_KEY=nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5   # NIP-19 test vector
OWNER_HEX=67dea2ed018072d675f5415ecfaed7d2597555e202d85b3d65ea4e58d2d92ffa  # its hex form
BOT_PRIV=4b1d9e0f7a6c5b3e2d1f0a9b8c7d6e5f4a3b2c1d0e9f8a7b6c5d4e3f2a1b0c9d
RELAY_SECRET=0d6f1c8e2a7b9c3d5e4f6a8b0c2d4e6f8a1b3c5d7e9f0a2b4c6d8e0f1a3b5c7d
PG_SECRET=pg-secret-7d3e9a1c
# Public values.
OWNER_PUB=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
BOT_PUB=e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855
UUID=00000000-0000-4000-8000-000000000001
CADDY=192.168.128.8   # the address in the recorded fixture
CADDY2=192.168.128.9
IMAGE=$(sed -n 's/^OPENCLAW_IMAGE=//p' "$root/versions.lock")
CNAME=hiveyard-agent-openclaw
VOL=hiveyard-openclaw-state
TOTAL=13
AGENT=$root/agents/agent
ncase=0

# newcase [RELAY_HOST]: a fresh case directory with relay state, an owner key (0600) and stub state.
newcase() {
    ncase=$((ncase + 1))
    C=$tmp/c$ncase
    D=$C/priv/agents/openclaw
    mkdir -p "$C/home" "$C/priv" "$C/relay" "$C/state"
    chmod 700 "$C/relay"
    printf 'HIVEYARD_RELAY_HOST=%s\nRELAY_OWNER_PUBKEY=%s\nBUZZ_RELAY_PRIVATE_KEY=%s\nPOSTGRES_PASSWORD=%s\n' \
        "${1:-localhost}" "$OWNER_PUB" "$RELAY_SECRET" "$PG_SECRET" > "$C/relay/relay.env"
    (umask 077; printf '%s\n' "$OWNER_KEY" > "$C/relay/owner-key.txt")
    printf '%s\n' '-----BEGIN CERTIFICATE-----' 'MIIBfakeRelayCAforTests' '-----END CERTIFICATE-----' > "$C/relay/root.crt"
    printf '%s' "$OWNER_KEY" > "$C/state/expect_key"
    : > "$C/state/relay_members"
    printf '%s\n' "$BOT_PRIV" > "$C/state/bot_priv"
    printf '%s\n' "$BOT_PUB" > "$C/state/bot_pub"
}

# ag ARGS...: run the dispatcher; sets rc and leaves out/err in $C. AG_PATH overrides PATH.
ag() {
    rc=0
    /usr/bin/env -i HOME="$C/home" HIVEYARD_PRIVATE_DIR="$C/priv" HIVEYARD_RELAY_STATE="$C/relay" \
        PATH="${AG_PATH:-$PATH_STUBS}" LANG=en_US.UTF-8 BUZZ_BIN="$STUBS/buzz" \
        STUB_LOG="$C/stub.log" STUB_STATE="$C/state" \
        SUPERVISOR_CHILD_CMD='["/bin/sh","-c","id"]' SUPERVISOR_LISTEN_PORT=9 BUZZ_PRIVATE_KEY="$OWNER_KEY" \
        /bin/bash "$AGENT" "$@" > "$C/out" 2> "$C/err" < /dev/null || rc=$?
}

calls() { [[ -f $C/stub.log ]] || return 0; tr '\0' ' ' < "$C/stub.log" | sed 's/ | key=.*//'; }
count_calls() { local n; n=$(calls | grep -cF -- "$1" || true); echo "$n"; }
fresh_log() { rm -f "$C/stub.log"; }
nothing_created() { # LABEL: no agent directory and no tool call
    [[ ! -e $C/priv/agents ]] || fail "$1: something was created under $C/priv/agents"
    [[ ! -e $C/stub.log ]] || { calls >&2; fail "$1: a tool was called"; }
}

# One stub record per line with arguments joined by \037, so argument boundaries are kept.
records() { tr '\0' '\037' < "$C/stub.log"; }
# run_record IP: the exact record of `container run --detach` + openclaw_run_args openclaw IP.
run_record() {
    local spec first a out
    spec=$(/usr/bin/env -i HOME="$C/home" HIVEYARD_PRIVATE_DIR="$C/priv" PATH="$PATH_STUBS" /bin/bash -c '
        set -euo pipefail; . "$1/agents/openclaw/runspec.sh"; openclaw_run_args openclaw "$2"' _ "$root" "$1")
    first=$(printf '%s\n' "$spec" | head -n 1)
    [[ $first == run ]] || fail "openclaw_run_args does not start with run"
    out=$(printf 'container\037run\037--detach')
    while IFS= read -r a; do out+=$(printf '\037%s' "$a"); done < <(printf '%s\n' "$spec" | sed 1d)
    printf '%s\037| key=unset\n' "$out"
}
expect_run_record() { # IP
    local want n
    want=$(run_record "$1")
    n=$(records | grep -cxF -- "$want" || true)
    [[ $n == 1 ]] || { records | grep 'run.--detach' | tr '\037' ' ' >&2; fail "want exactly one 'container run --detach' + openclaw_run_args (Caddy $1), got $n"; }
    [[ $(records | grep -c "^container.run.--detach" || true) == 1 ]] || fail "more than one detach run"
}

no_supervisor_overrides() {
    [[ ! -e $C/state/supervisor_env ]] || fail "a SUPERVISOR_* variable reached a container command: $(cat "$C/state/supervisor_env")"
    [[ ! -e $C/stub.log ]] || expect_not_in SUPERVISOR_ "$C/stub.log"
    # the caller's exported owner key reaches no container command either
    [[ ! -e $C/stub.log ]] || ! tr '\0' ' ' < "$C/stub.log" | grep '^container' | grep -v '| key=unset$' ||
        fail "a container command saw BUZZ_PRIVATE_KEY in its environment"
}

# Every planted secret is absent from what the dispatcher printed, logged or passed to a tool,
# and the owner key, bot key and relay secrets are in no file it wrote.
no_secrets() {
    local f s token="" found
    if [[ -f $D/config/openclaw.json ]]; then token=$(jq -r '.gateway.auth.token' "$D/config/openclaw.json"); fi
    for f in "$C/out" "$C/err" "$C/stub.log" "$D/setup.log"; do
        [[ -f $f ]] || continue
        for s in "$OWNER_KEY" "$OWNER_HEX" "$BOT_PRIV" "$RELAY_SECRET" "$PG_SECRET" ${token:+"$token"}; do
            expect_not_in "$s" "$f"
        done
    done
    found=$(grep -rlF -e "$OWNER_KEY" -e "$OWNER_HEX" -e "$BOT_PRIV" -e "$RELAY_SECRET" -e "$PG_SECRET" "$C/priv" "$C/home" || true)
    [[ -z $found ]] || fail "a secret was written to: $found"
}

# steps_ok: the terminal shows [1/13] .. [13/13], once each and in order.
steps_ok() {
    local got want="" i
    got=$(grep -o '\[[0-9]*/[0-9]*\]' "$C/err" | tr '\n' ' ' || true)
    for ((i = 1; i <= TOTAL; i++)); do want+="[$i/$TOTAL] "; done
    expect_eq "$got" "$want" "numbered steps"
}

fresh_calls() { # the exact tool calls of a first `add`
    cat <<EOF
container image inspect $IMAGE
container image pull --platform linux/arm64 --progress plain $IMAGE
container ls --all --format json
container volume ls --quiet
container volume create $VOL
container run --rm --platform linux/arm64 --user 0:0 -v $VOL:/state --entrypoint chown $IMAGE 1000:1000 /state
container run --rm --platform linux/arm64 --read-only --cap-drop ALL --user 1000:1000 --tmpfs /tmp -v $VOL:/state --mount type=bind,source=$D/config,target=/config,readonly --entrypoint node $IMAGE /config/genkey.mjs /state
container exec hiveyard-buzz-relay buzz-admin list-members
container exec hiveyard-buzz-relay buzz-admin add-member --pubkey $BOT_PUB
buzz channels search --query containment-lab --exact --include-archived
buzz channels create --name containment-lab --type stream --visibility private
buzz channels members --channel $UUID
buzz channels add-member --channel $UUID --pubkey $BOT_PUB --role bot
container inspect hiveyard-buzz-tls
container ls --all --format json
EOF
}

# ---- cases -------------------------------------------------------------------------------

t_add_fresh() {
    newcase
    ag add openclaw
    expect_eq "$rc" 0 "fresh add"
    steps_ok
    # one numbered line per step, in the documented order
    local titles i=0 phrase
    titles=$(grep -E "\[[0-9]+/$TOTAL\]" "$C/err")
    for phrase in "Model access: 'subscription'" "Create agent 'openclaw'" "Pull the pinned OpenClaw image" \
        "previous container" "Create the state volume $VOL" "--entrypoint chown" "Install our key generator" \
        "Buzz identity" "relay's member list" "Find or create the private room 'containment-lab'" \
        "Add the bot to room 'containment-lab'" "configuration for room $UUID" "Start agent 'openclaw'"; do
        i=$((i + 1))
        [[ $(printf '%s\n' "$titles" | sed -n "${i}p") == *"$phrase"* ]] || { printf '%s\n' "$titles" >&2; fail "step $i is not '$phrase'"; }
    done
    expect_eq "$(calls | sed '$d')" "$(fresh_calls)" "fresh call sequence (all but the run)"
    expect_run_record "$CADDY"
    no_supervisor_overrides
    no_secrets
    # the mode, its meaning and the four mounts with what each grants
    expect_in "device code" "$C/err"
    for m in "/workspace" "/state" "/config" "/ca"; do expect_in "mount $m " "$C/err"; done
    expect_in "$IMAGE" "$C/err"
    # the bot's public key is shown before anything is signed with the owner key
    local shown signed
    shown=$(grep -n "bot public key: $BOT_PUB" "$C/err" | head -n 1 | cut -d: -f1)
    signed=$(grep -n "relay's member list" "$C/err" | head -n 1 | cut -d: -f1)
    [[ -n $shown && -n $signed && $shown -lt $signed ]] || fail "the bot public key is not shown before admission"
    expect_in "uses: secret: owner key (file path only)" "$C/err"
    expect_in "uses: grant: relay membership for $BOT_PUB" "$C/err"
    expect_in "Next: ./hiveyard agent login openclaw" "$C/err"
    expect_in "Stage 1 is NOT network-contained (open egress; the relay stack, GBrain and the Mac network are reachable; the bot's relay identity is not limited to one room). Run ./hiveyard agent check openclaw to see every enforced claim and every gap." "$C/err"
    expect_eq "$(cat "$C/out")" "agent=openclaw container=$CNAME room=$UUID bot_pubkey=$BOT_PUB" "stdout"
    # files: the log is owner-only, outside every mount, and mirrors the whole narration
    expect_eq "$(mode_of "$D/setup.log")" 600 "setup.log mode"
    expect_in "[1/$TOTAL] Model access" "$D/setup.log"
    expect_in "[$TOTAL/$TOTAL] Start agent" "$D/setup.log"
    expect_in "why:" "$D/setup.log"
    [[ -z $(find "$D/workspace" "$D/config" "$D/ca" -name '*.log') ]] || fail "a log is inside a mounted directory"
    expect_eq "$(mode_of "$D/config")" 700 "config/ mode"
    for f in genkey.mjs supervisor.mjs openclaw.json; do expect_eq "$(mode_of "$D/config/$f")" 600 "config/$f mode"; done
    cmp -s "$D/config/genkey.mjs" "$root/agents/openclaw/genkey.mjs" || fail "config/genkey.mjs is not the key generator (generate.sh must leave it alone)"
    cmp -s "$D/config/supervisor.mjs" "$root/agents/openclaw/supervisor.mjs" || fail "config/supervisor.mjs differs"
    expect_eq "$(cat "$D/agent.conf")" "runtime=openclaw
auth=subscription
container=$CNAME
room_uuid=$UUID
desired=running
bot_pubkey=$BOT_PUB" "agent.conf"
    expect_eq "$(cat "$C/state/volumes")" "$VOL" "volumes"
    expect_eq "$(cat "$C/state/keygen_count")" 1 "keys generated"
    expect_eq "$(jq -r '.configuration.labels["org.hiveyard.upstream"]' "$C/state/containers/$CNAME.json")" "$CADDY" "upstream label"
}

t_add_idempotent() {
    newcase
    ag add openclaw; expect_eq "$rc" 0 "first add"
    cp "$D/agent.conf" "$C/conf.before"
    fresh_log
    ag add openclaw
    expect_eq "$rc" 0 "second add"
    steps_ok
    expect_eq "$(calls | sed '$d')" "container image inspect $IMAGE
container ls --all --format json
container stop $CNAME
container rm $CNAME
container volume ls --quiet
container run --rm --platform linux/arm64 --user 0:0 -v $VOL:/state --entrypoint chown $IMAGE 1000:1000 /state
container run --rm --platform linux/arm64 --read-only --cap-drop ALL --user 1000:1000 --tmpfs /tmp -v $VOL:/state --mount type=bind,source=$D/config,target=/config,readonly --entrypoint node $IMAGE /config/genkey.mjs /state
container exec hiveyard-buzz-relay buzz-admin list-members
buzz channels search --query containment-lab --exact --include-archived
buzz channels members --channel $UUID
container inspect hiveyard-buzz-tls
container ls --all --format json" "second-run call sequence (all but the run)"
    expect_run_record "$CADDY"
    for word in "already exists" "already present" "already a relay member" "nothing to create" "already a member of 'containment-lab'"; do
        expect_in "$word" "$C/err"
    done
    expect_eq "$(cat "$C/state/volumes")" "$VOL" "still one volume"
    expect_eq "$(cat "$C/state/keygen_count")" 1 "still one key"
    expect_eq "$(cat "$C/state/room_uuid")" "$UUID" "still one room"
    cmp -s "$D/agent.conf" "$C/conf.before" || fail "agent.conf changed on the second run"
    no_supervisor_overrides
    no_secrets
}

t_auth_not_implemented() {
    local m
    for m in apikey local; do
        newcase
        ag add openclaw --auth "$m"
        expect_eq "$rc" 3 "--auth $m"
        expect_in "[1/$TOTAL] Model access: '$m'" "$C/err"
        expect_in "not implemented in stage 1" "$C/err"
        [[ $(grep -c "\[[0-9]*/$TOTAL\]" "$C/err") == 1 ]] || fail "--auth $m went past the first step"
        nothing_created "--auth $m"
    done
    newcase
    ag add openclaw --auth sso
    expect_eq "$rc" 2 "unknown --auth"
    expect_in "modes: subscription apikey local" "$C/err"
    nothing_created "unknown --auth"
}

t_relay_not_localhost() {
    newcase relay.example.org
    ag add openclaw
    expect_eq "$rc" 1 "non-localhost relay"
    expect_in "HIVEYARD_RELAY_HOST is 'localhost'" "$C/err"
    expect_in "relay.example.org" "$C/err"
    nothing_created "non-localhost relay"
    # relay.env is parsed, never sourced
    newcase
    printf 'HIVEYARD_RELAY_HOST=localhost$(touch %s/pwned)\n' "$C" > "$C/relay/relay.env"
    ag add openclaw
    expect_eq "$rc" 1 "relay host with a command substitution"
    [[ ! -e $C/pwned ]] || fail "relay.env was executed"
    nothing_created "relay host with a command substitution"
    newcase
    rm "$C/relay/relay.env"
    ag add openclaw
    expect_eq "$rc" 1 "no relay.env"
    nothing_created "no relay.env"
}

t_names() {
    local bad
    for bad in Bad_Name ../evil a "two words" "x/y" "caf$(printf '\303\251')" "openclaw;id" ""; do
        newcase
        ag add openclaw --name "$bad"
        expect_eq "$rc" 2 "name '$bad'"
        nothing_created "name '$bad'"
    done
    newcase
    ag add pi
    expect_eq "$rc" 2 "unknown runtime"
    expect_in "unknown runtime 'pi'" "$C/err"
    nothing_created "unknown runtime"
    for cmd in start stop status login remove check; do
        newcase
        ag "$cmd" ../evil
        expect_eq "$rc" 2 "$cmd with a bad name"
        nothing_created "$cmd with a bad name"
    done
    # another name: its own directory, container and volume
    newcase
    ag add openclaw --name lab2
    expect_eq "$rc" 0 "add --name lab2"
    [[ -f $C/priv/agents/lab2/agent.conf ]] || fail "lab2 has no agent.conf"
    expect_call "container volume create hiveyard-lab2-state"
    [[ -f $C/state/containers/hiveyard-agent-lab2.json ]] || fail "lab2's container was not started"
}

t_interruptions() {
    # 1. after the volume is created (the ownership one-shot fails)
    newcase
    : > "$C/state/fail_chown"
    ag add openclaw
    [[ $rc != 0 ]] || fail "add passed although chown failed"
    expect_in "[6/$TOTAL]" "$C/err"
    expect_not_in "[7/$TOTAL]" "$C/err"
    expect_eq "$(cat "$C/state/volumes")" "$VOL" "volume after the chown failure"
    rm "$C/state/fail_chown"; fresh_log
    ag add openclaw
    expect_eq "$rc" 0 "rerun after the chown failure"
    expect_eq "$(count_calls 'volume create')" 0 "volume creations on the rerun"
    expect_eq "$(count_calls 'image pull')" 0 "image pulls on the rerun"
    expect_eq "$(count_calls '--entrypoint chown')" 1 "chown on the rerun"
    expect_eq "$(cat "$C/state/keygen_count")" 1 "keys"
    expect_run_record "$CADDY"
    # 2. after the key is generated (admission stops: the owner key file has mode 0644)
    newcase
    chmod 644 "$C/relay/owner-key.txt"
    ag add openclaw
    [[ $rc != 0 ]] || fail "add passed although admission failed"
    expect_in "bot public key: $BOT_PUB" "$C/err"
    expect_in "chmod 600" "$C/err"
    expect_eq "$(count_calls 'run --detach')" 0 "agent started after a failed admission"
    expect_eq "$(count_calls 'buzz channels')" 0 "buzz calls with an unusable owner key"
    no_secrets
    chmod 600 "$C/relay/owner-key.txt"; fresh_log
    ag add openclaw
    expect_eq "$rc" 0 "rerun after the admission failure"
    expect_eq "$(count_calls 'volume create')" 0 "volume creations on the rerun"
    expect_eq "$(count_calls 'buzz-admin add-member')" 0 "relay membership repeated"
    expect_eq "$(count_calls 'channels create')" 1 "room creations on the rerun"
    expect_eq "$(count_calls 'channels add-member')" 1 "room memberships on the rerun"
    expect_eq "$(cat "$C/state/keygen_count")" 1 "keys"
    expect_run_record "$CADDY"
    # 3. after admission (configuration fails: the relay CA is missing)
    newcase
    mv "$C/relay/root.crt" "$C/relay/root.crt.away"
    ag add openclaw
    [[ $rc != 0 ]] || fail "add passed although the configuration failed"
    expect_in "[12/$TOTAL]" "$C/err"
    expect_eq "$(count_calls 'run --detach')" 0 "agent started without a configuration"
    expect_in "room_uuid=$UUID" "$D/agent.conf"
    mv "$C/relay/root.crt.away" "$C/relay/root.crt"; fresh_log
    ag add openclaw
    expect_eq "$rc" 0 "rerun after the configuration failure"
    expect_eq "$(calls | grep -cE 'add-member|channels create' || true)" 0 "mutating relay calls on the rerun"
    expect_eq "$(count_calls 'volume create')" 0 "volume creations on the rerun"
    expect_run_record "$CADDY"
    no_secrets
}

t_genkey_output_untrusted() {
    newcase
    printf 'private=PRIVATE\n%s\n' "$BOT_PUB" > "$C/state/genkey_output"
    ag add openclaw
    [[ $rc != 0 ]] || fail "a key generator that printed its private key was accepted"
    expect_in "not exactly one 64-character" "$C/err"
    expect_in "[8/$TOTAL]" "$C/err"
    expect_eq "$(count_calls 'buzz-admin')" 0 "admission after a bad public key"
    no_secrets
    newcase
    printf 'not a key\n%s\n' "$BOT_PUB" > "$C/state/genkey_output"
    ag add openclaw
    [[ $rc != 0 ]] || fail "key generator output with an extra line was accepted"
    expect_eq "$(count_calls 'buzz-admin')" 0 "admission after a malformed public key"
}

# The dispatcher runs admission with pipefail: a failing redaction stage stops it.
t_redaction_fails_closed() {
    newcase
    mkdir -p "$tmp/trshim"
    cat > "$tmp/trshim/tr" <<'SHIM'
#!/bin/bash
# fail the letters-and-digits reduction admit_scan uses for its key windows
if [[ ${1-} == -cd && ${2-} == 0-9A-Za-z ]]; then exit 1; fi
exec /usr/bin/tr "$@"
SHIM
    chmod +x "$tmp/trshim/tr"
    AG_PATH="$tmp/trshim:$PATH_STUBS" ag add openclaw
    [[ $rc != 0 ]] || fail "admission went on although its output could not be checked"
    expect_in "could not be checked for the owner key" "$C/err"
    expect_eq "$(calls | grep -cE 'add-member|channels create' || true)" 0 "mutating relay calls"
    expect_eq "$(count_calls 'run --detach')" 0 "agent started"
}

t_quiet() {
    newcase
    ag add openclaw --quiet
    expect_eq "$rc" 0 "add --quiet"
    steps_ok
    expect_not_in "why:" "$C/err"
    expect_not_in "uses: none" "$C/err"
    expect_in "why:" "$D/setup.log"
    local want got
    want=$(grep -o 'uses: \(secret\|grant\):.*' "$D/setup.log")
    got=$(grep -o 'uses: \(secret\|grant\):.*' "$C/err")
    [[ -n $want ]] || fail "no secret: or grant: lines at all"
    expect_eq "$got" "$want" "secret: and grant: lines under --quiet"
}

t_start() {
    newcase
    ag add openclaw; expect_eq "$rc" 0 "add"
    fresh_log
    ag start openclaw
    expect_eq "$rc" 0 "start"
    expect_eq "$(calls | sed '$d')" "container inspect hiveyard-buzz-tls
container ls --all --format json
container stop $CNAME
container rm $CNAME" "start: stop and rm before run"
    expect_run_record "$CADDY"
    expect_in "desired=running" "$D/agent.conf"
    no_supervisor_overrides
    no_secrets
    # Caddy moved: the new container records the new address
    printf '%s' "$CADDY2" > "$C/state/tls_ip"; fresh_log
    ag start openclaw
    expect_eq "$rc" 0 "start after Caddy moved"
    expect_run_record "$CADDY2"
    expect_eq "$(jq -r '.configuration.labels["org.hiveyard.upstream"]' "$C/state/containers/$CNAME.json")" "$CADDY2" "new upstream label"
    # the workspace is validated before anything else: a symlink is refused, nothing is touched
    mv "$D/workspace" "$D/elsewhere"; ln -s "$D/elsewhere" "$D/workspace"; fresh_log
    ag start openclaw
    [[ $rc != 0 ]] || fail "start accepted a symlinked workspace"
    expect_in "symlink" "$C/err"
    [[ ! -e $C/stub.log ]] || { calls >&2; fail "start called a tool with a symlinked workspace"; }
    rm "$D/workspace"; mv "$D/elsewhere" "$D/workspace"
    # a container of the same name that this setup did not create is left alone
    jq '.configuration.labels = {}' "$C/state/containers/$CNAME.json" > "$C/x.json"; mv "$C/x.json" "$C/state/containers/$CNAME.json"
    fresh_log
    ag start openclaw
    [[ $rc != 0 ]] || fail "start replaced a foreign container"
    expect_eq "$(calls | grep -cE "^container (stop|rm|run)" || true)" 0 "calls on a foreign container"
    # the relay's front end is not running
    newcase
    ag add openclaw; : > "$C/state/tls_absent"; fresh_log
    ag start openclaw
    [[ $rc != 0 ]] || fail "start without Caddy"
    expect_in "hiveyard-buzz-tls" "$C/err"
    expect_eq "$(calls | grep -cE "^container (stop|rm|run)" || true)" 0 "calls without Caddy"
    # never configured
    newcase
    ag start openclaw
    [[ $rc != 0 ]] || fail "start of an agent that was never added"
    nothing_created "start of an agent that was never added"
}

t_stop_status_stale() {
    newcase
    ag add openclaw; expect_eq "$rc" 0 "add"
    ag status
    expect_eq "$rc" 0 "status"
    expect_in "openclaw" "$C/out"
    expect_in "$CNAME" "$C/out"
    expect_in "running" "$C/out"
    expect_in "current" "$C/out"
    expect_in "default,hiveyard-buzz" "$C/out"
    expect_in "sha256:7cea6a3dbb9a" "$C/out"
    expect_not_in "stale" "$C/out"
    printf '%s' "$CADDY2" > "$C/state/tls_ip"
    ag status
    expect_eq "$rc" 0 "status with a stale agent"
    expect_in "stale" "$C/out"
    expect_in "./hiveyard agent start openclaw" "$C/err"
    ag status openclaw
    expect_eq "$rc" 0 "status openclaw"
    expect_in "stale" "$C/out"
    ag status nosuch
    [[ $rc != 0 ]] || fail "status of an unknown agent"
    fresh_log
    ag stop openclaw
    expect_eq "$rc" 0 "stop"
    expect_eq "$(calls)" "container ls --all --format json
container stop $CNAME" "stop calls"
    expect_in "desired=stopped" "$D/agent.conf"
    ag status
    expect_in "stopped" "$C/out"
    expect_not_in "stale" "$C/out"
    no_secrets
    # no agents at all
    newcase
    ag status
    expect_eq "$rc" 0 "status with no agents"
    expect_in "No container agents" "$C/out"
}

t_remove() {
    newcase
    ag add openclaw; expect_eq "$rc" 0 "add"
    fresh_log
    ag remove openclaw
    expect_eq "$rc" 0 "remove"
    expect_eq "$(calls)" "container ls --all --format json
container stop $CNAME
container rm $CNAME" "remove calls"
    expect_eq "$(cat "$C/state/volumes")" "$VOL" "volume kept without --purge"
    [[ -d $D && -f $D/agent.conf && -d $D/workspace ]] || fail "agent directory not kept without --purge"
    expect_in "desired=stopped" "$D/agent.conf"
    expect_in "kept" "$C/err"
    expect_in "remove-member" "$C/err"   # the relay membership is not revoked: say how
    fresh_log
    ag remove openclaw --purge
    expect_eq "$rc" 0 "remove --purge"
    expect_call "container volume rm $VOL"
    [[ -z $(cat "$C/state/volumes") ]] || fail "volume kept with --purge"
    [[ ! -e $D ]] || fail "agent directory kept with --purge"
    expect_in "$VOL" "$C/err"
    expect_in "$UUID" "$C/err"   # the room that stays on the relay is named
    ag remove openclaw
    [[ $rc != 0 ]] || fail "remove of an agent that no longer exists"
}

t_login() {
    newcase
    ag add openclaw; expect_eq "$rc" 0 "add"
    printf '\033[1mOpen\033[0m https://auth.openai.com/codex/device\r\n\033]0;title\007Code: ABCD-1234\r\n' > "$C/state/login_output"
    fresh_log
    ag login openclaw
    expect_eq "$rc" 0 "login"
    expect_eq "$(calls | tail -n 1)" "container exec --user 1000:1000 $CNAME openclaw models auth login --provider openai --device-code" "login call"
    # the device-code flow needs no terminal: no -i/-t flag of any form in the issued arguments
    ! records | grep 'models.auth.login' | tr '\037' '\n' | grep -xE -- '-[a-zA-Z]*[it][a-zA-Z]*|--interactive|--tty' ||
        fail "the login exec was given a terminal flag"
    expect_in "Open https://auth.openai.com/codex/device" "$C/err"
    expect_in "Code: ABCD-1234" "$C/err"
    expect_in "whoever approves it" "$C/err"
    expect_in "auth.openai.com" "$C/err"
    # before the container runs anything: what approving does, how long the code lasts, and that
    # the sign-in belongs to the agent's Gateway (stopping this command does not cancel it)
    local n
    local -a narration=(
        "approving the code signs this container into the ChatGPT account of whoever approves it"
        "a dedicated ChatGPT account for this agent is recommended"
        "the sign-in page must be on https://auth.openai.com; any other web address in the container's output is withheld below"
        "the code is valid for about 15 minutes"
        "the sign-in belongs to the agent's Gateway, not to this command: stopping this command does NOT cancel it; the same code can still be approved until it expires"
        "while it is pending, a new ./hiveyard agent login openclaw is refused")
    for n in "${narration[@]}"; do
        expect_in "$n" "$C/err"
        expect_in "$n" "$D/setup.log"
        [[ $(grep -nF -- "$n" "$C/err" | head -n 1 | cut -d: -f1) -lt $(grep -nF 'Open https://auth.openai.com' "$C/err" | head -n 1 | cut -d: -f1) ]] ||
            fail "'$n' is not said before the container's output"
    done
    # the stub refuses a terminal flag, so a regression to -it fails this case
    local flag
    STUB_LOG="$C/stub.log" STUB_STATE="$C/state" "$STUBS/container" exec --user 1000:1000 "$CNAME" openclaw models auth login --provider openai --device-code >/dev/null 2>&1 ||
        fail "the container stub refused the login call"
    for flag in -it -i -t -ti --tty --interactive; do
        if STUB_LOG="$C/stub.log" STUB_STATE="$C/state" "$STUBS/container" exec "$flag" --user 1000:1000 "$CNAME" openclaw models auth login --provider openai --device-code >/dev/null 2>&1; then
            fail "the container stub accepted the login with $flag"
        fi
        if STUB_LOG="$C/stub.log" STUB_STATE="$C/state" "$STUBS/container" exec --user 1000:1000 "$flag" "$CNAME" openclaw models auth login --provider openai --device-code >/dev/null 2>&1; then
            fail "the container stub accepted the login with --user 1000:1000 $flag"
        fi
    done
    ! grep -q $'\033' "$C/err" "$C/out" || fail "an escape sequence from the container reached the terminal"
    ! grep -q $'\r' "$C/err" "$C/out" || fail "a carriage return from the container reached the terminal"
    expect_not_in "ABCD-1234" "$D/setup.log"
    no_supervisor_overrides
    local bad
    # only auth.openai.com (the sign-in host verified live) is allowed in the login output; the
    # model-call hosts of the later egress list (chatgpt.com, api.openai.com) are not
    for bad in https://auth.openai.com.evil.example/codex/device https://auth.openai.com@evil.example/codex \
        http://auth.openai.com/codex/device https://evil.example/codex/device \
        https://chatgpt.com/codex/device https://api.openai.com/codex/device; do
        printf 'Open %s and enter ABCD-1234\n' "$bad" > "$C/state/login_output"
        ag login openclaw
        [[ $rc != 0 ]] || fail "login passed with $bad"
        expect_not_in "$bad" "$C/err"
        expect_in "withheld" "$C/err"
    done
    ag stop openclaw; fresh_log
    ag login openclaw
    [[ $rc != 0 ]] || fail "login into a stopped agent"
    expect_eq "$(count_calls 'models auth login')" 0 "login exec into a stopped agent"
}

# A sign-in is Gateway-owned: while one is pending a second one is refused. That refusal is
# reported plainly (status 4) and the Gateway's raw error is not shown.
LOGIN_PENDING_WARN="a sign-in is already pending in the agent's gateway; approve the code that was shown earlier (valid about 15 minutes after it was shown) or wait for it to expire and run ./hiveyard agent login openclaw again"
t_login_pending() {
    newcase
    ag add openclaw; expect_eq "$rc" 0 "add"
    local raw="Gateway owning /state on local port 18789 could not complete models.authLogin: OpenClaw setup is already in progress; try again when it finishes."
    local v s
    for v in 1 2 3; do
        case $v in
            1) printf 'Starting the device-code sign-in\n%s\n' "$raw" > "$C/state/login_output"; echo 1 > "$C/state/login_status" ;;
            2) printf '%s\n' "$raw" | tr '[:lower:]' '[:upper:]' > "$C/state/login_output"; echo 0 > "$C/state/login_status" ;;
            3) printf 'Starting the device-code sign-in\nGateway owning /state on local port 18789 could not complete models.authLogin:\n  OpenClaw setup is Already In Progress; try again when it finishes.\n    at authLogin (gateway.js:1:1)\n' > "$C/state/login_output"
               echo 1 > "$C/state/login_status" ;;
        esac
        fresh_log
        ag login openclaw
        expect_eq "$rc" 4 "login while a sign-in is pending (variant $v)"
        expect_in "warn  setup     $LOGIN_PENDING_WARN" "$C/err"
        [[ $(tail -n 1 "$C/err") == *"$LOGIN_PENDING_WARN" ]] || fail "variant $v: the pending warning is not after the filtered output"
        expect_in "$LOGIN_PENDING_WARN" "$D/setup.log"
        for s in "Gateway owning" "models.authLogin" "in progress" "try again when it finishes" "gateway.js"; do
            ! grep -qiF -- "$s" "$C/err" "$C/out" "$D/setup.log" || { cat "$C/err" >&2; fail "variant $v: the Gateway's raw error was shown ('$s')"; }
        done
        expect_not_in "did not finish" "$C/err"
        [[ $v == 2 ]] || expect_in "Starting the device-code sign-in" "$C/err"
        expect_eq "$(count_calls 'models auth login')" 1 "variant $v: login calls"
    done
    # a web address that is not on an allowed host still stops the run first, refusal or not
    printf 'Open https://evil.example/codex/device\n%s\n' "$raw" > "$C/state/login_output"
    echo 1 > "$C/state/login_status"
    ag login openclaw
    expect_eq "$rc" 1 "a withheld web address before the refusal"
    expect_in "Do not approve anything from this run" "$C/err"
    expect_not_in "evil.example" "$C/err"
    # other output that merely says something could not complete is still shown, and is no refusal
    printf 'Open https://auth.openai.com/codex/device\nCode: ABCD-1234\nnote: could not complete the profile refresh\n' > "$C/state/login_output"
    echo 0 > "$C/state/login_status"
    ag login openclaw
    expect_eq "$rc" 0 "login with an unrelated 'could not complete' line"
    expect_in "note: could not complete the profile refresh" "$C/err"
    expect_not_in "already pending" "$C/err"
    # a failing login without the refusal is still a failure (status 1)
    printf 'error: network unreachable\n' > "$C/state/login_output"
    echo 1 > "$C/state/login_status"
    ag login openclaw
    expect_eq "$rc" 1 "a failing login"
    expect_in "the login did not finish" "$C/err"
    expect_not_in "already pending" "$C/err"
}

# A stale copy of the probe or the supervisor in config/: the check says so and does not run the
# probe; the command it names (rerunning add) rewrites both, keeping the key, and the probe runs.
t_add_refreshes_files() {
    local name cmd want f
    for name in openclaw lab2; do
        newcase
        D=$C/priv/agents/$name
        want="add openclaw"; [[ $name == openclaw ]] || want="add openclaw --name $name"
        # shellcheck disable=SC2086
        ag $want; expect_eq "$rc" 0 "add $name"
        printf '%s\n' '// an older copy' >> "$D/config/probe.mjs"
        printf '%s\n' '// an older copy' >> "$D/config/supervisor.mjs"
        printf '%s\n' probe_version=1 probe_done=1 > "$C/state/probe_output"
        fresh_log
        ag check "$name"
        expect_eq "$rc" 1 "$name: check with stale files"
        expect_in "the in-container rows were NOT checked" "$C/err"
        expect_in "the running agent may be using an older supervisor.mjs" "$C/err"
        expect_eq "$(count_calls 'node /config/probe.mjs')" 0 "$name: the stale probe was run"
        cmd=$(sed -n 's/.*NOT checked; run \.\/hiveyard agent \(add [a-z0-9 -]*\) to refresh.*/\1/p' "$C/err" | head -n 1)
        expect_eq "$cmd" "$want" "$name: the command the check names"
        # shellcheck disable=SC2086
        ag $cmd
        expect_eq "$rc" 0 "$name: rerun of add"
        for f in probe.mjs supervisor.mjs; do
            cmp -s "$D/config/$f" "$root/agents/openclaw/$f" || fail "$name: add did not rewrite config/$f"
            expect_eq "$(mode_of "$D/config/$f")" 600 "$name: config/$f mode"
        done
        expect_eq "$(cat "$C/state/keygen_count")" 1 "$name: keys"
        fresh_log
        ag check "$name"
        expect_eq "$(count_calls 'node /config/probe.mjs')" 1 "$name: the probe after the refresh"
        expect_not_in "NOT checked" "$C/err"
        expect_not_in "older supervisor.mjs" "$C/err"
    done
    D=$C/priv/agents/openclaw
}

# two_agents: a case with two agents, lab2 and openclaw (lab2 first in name order), both
# running and recorded as running. They share the room (lab2's agent.conf records it first).
two_agents() {
    newcase
    ag add openclaw; expect_eq "$rc" 0 "add openclaw"
    mkdir -p "$C/priv/agents/lab2"; chmod 700 "$C/priv/agents/lab2"
    (umask 077; printf 'room_uuid=%s\n' "$UUID" > "$C/priv/agents/lab2/agent.conf")
    ag add openclaw --name lab2; expect_eq "$rc" 0 "add lab2"
    fresh_log
}
started() { count_calls "container run --detach --name hiveyard-agent-$1 "; }
stopped() { count_calls "container stop hiveyard-agent-$1"; }

# start-desired and stop-all (./hiveyard up and down) go through every agent: one agent's failure
# is reported with a fail line, the others are still handled, and the status is non-zero.
t_loops_continue() {
    two_agents
    mv "$C/priv/agents/lab2/setup.log" "$C/lab2.log"; ln -s "$C/lab2.log" "$C/priv/agents/lab2/setup.log"
    ag start-desired
    expect_eq "$rc" 1 "start-desired with one agent failing"
    expect_in "fail  agent     $C/priv/agents/lab2/setup.log is not a regular file; refused" "$C/err"
    expect_in "fail  agent     agent 'lab2' was not started; the other agents are still handled" "$C/err"
    expect_eq "$(started lab2)" 0 "lab2 started"
    expect_eq "$(started openclaw)" 1 "openclaw started after lab2 failed"
    fresh_log
    ag stop-all
    expect_eq "$rc" 1 "stop-all with one agent failing"
    expect_in "fail  agent     agent 'lab2' was not stopped; the other agents are still handled" "$C/err"
    expect_eq "$(stopped openclaw)" 1 "openclaw stopped after lab2 failed"
    expect_eq "$(jq -r .status.state "$C/state/containers/hiveyard-agent-openclaw.json")" stopped "openclaw after stop-all"
    # every agent fine again: both handled, status 0
    rm "$C/priv/agents/lab2/setup.log"; mv "$C/lab2.log" "$C/priv/agents/lab2/setup.log"; fresh_log
    ag start-desired
    expect_eq "$rc" 0 "start-desired with both agents fine"
    expect_eq "$(started lab2)$(started openclaw)" 11 "agents started"
    no_secrets
}

# No container call inside those loops reads the list of agents: a call that reads its stdin
# (the stub's read_stdin) would otherwise swallow every agent after the first.
t_loops_stdin() {
    two_agents
    : > "$C/state/read_stdin"
    ag start-desired
    expect_eq "$rc" 0 "start-desired with a container call that reads stdin"
    expect_eq "$(started lab2)$(started openclaw)" 11 "agents started (lab2, openclaw)"
    fresh_log
    ag stop-all
    expect_eq "$rc" 0 "stop-all with a container call that reads stdin"
    expect_eq "$(stopped lab2)$(stopped openclaw)" 11 "agents stopped (lab2, openclaw)"
    fresh_log
    ag status
    expect_eq "$rc" 0 "status with a container call that reads stdin"
    expect_in "lab2" "$C/out"; expect_in "openclaw" "$C/out"
}

# The container started, but agent.conf could not record desired=running: ./hiveyard up would
# not start it again, so the step fails and nothing says it passed.
t_desired_not_recorded() {
    mkdir -p "$tmp/mvshim"
    cat > "$tmp/mvshim/mv" <<'SHIM'
#!/bin/bash
# fail conf_write's `mv -f TMP .../agent.conf` when the new agent.conf records desired=running
if [[ $# == 3 && $1 == -f && $3 == */agent.conf ]] && grep -qx 'desired=running' "$2"; then
    echo "mv: rename $2 to $3: Input/output error" >&2
    exit 1
fi
exec /bin/mv "$@"
SHIM
    chmod +x "$tmp/mvshim/mv"
    local cmd
    for cmd in "add openclaw" "start openclaw" "start-desired"; do
        newcase
        [[ $cmd == "add openclaw" ]] || { ag add openclaw; expect_eq "$rc" 0 "add"; fresh_log; }
        # shellcheck disable=SC2086
        AG_PATH="$tmp/mvshim:$PATH_STUBS" ag $cmd
        [[ $rc != 0 ]] || fail "$cmd passed although desired=running was not recorded"
        expect_in "fail  setup     started $CNAME, but agent.conf could not record it as running" "$C/err"
        expect_not_in "pass  setup     started $CNAME" "$C/err"
        expect_not_in "Next: ./hiveyard agent login" "$C/err"
        expect_eq "$(count_calls 'run --detach')" 1 "$cmd: detach runs"
    done
}

# ---- the front door ------------------------------------------------------------------------

# mk_tree: a copy of the front door, versions.lock and agents/, with stand-ins for the
# existing scripts it calls (they log their arguments and exit with the code in a state file).
mk_tree() {
    F=$C/tree
    mkdir -p "$F/checks"
    cp "$root/hiveyard" "$root/versions.lock" "$F/"
    cp "$root/checks/output.sh" "$F/checks/"
    cp -R "$root/agents" "$F/agents"
    rm -f "$F/agents/check.sh"
    local s
    for s in start.command stop.command checks/status.sh; do
        printf '#!/bin/bash\necho "%s $*" >> "$STUB_STATE/front.log"\necho "%s output"\nexit "$(cat "$STUB_STATE/rc_%s" 2>/dev/null || echo 0)"\n' \
            "$s" "$s" "${s##*/}" > "$F/$s"
        chmod +x "$F/$s"
    done
    D=$C/priv/agents/openclaw
}
hy() { # ARGS...: run the copied front door
    rc=0
    /usr/bin/env -i HOME="$C/home" HIVEYARD_PRIVATE_DIR="$C/priv" HIVEYARD_RELAY_STATE="$C/relay" \
        PATH="$PATH_STUBS" LANG=en_US.UTF-8 BUZZ_BIN="$STUBS/buzz" \
        STUB_LOG="$C/stub.log" STUB_STATE="$C/state" SUPERVISOR_LISTEN_PORT=9 BUZZ_PRIVATE_KEY="$OWNER_KEY" \
        "$F/hiveyard" "$@" > "$C/out" 2> "$C/err" < /dev/null || rc=$?
}

t_front_door() {
    newcase; mk_tree
    hy help
    expect_eq "$rc" 0 "help"
    expect_in "agent COMMAND" "$C/err"
    hy agent add openclaw
    expect_eq "$rc" 0 "agent add through the front door"
    expect_run_record "$CADDY"
    hy agent check openclaw
    expect_eq "$rc" 2 "check before Task 8"
    expect_in "Task 8 not installed yet" "$C/err"
    # down: stops the agents even though stop.command fails, and fails overall
    printf 1 > "$C/state/rc_stop.command"; fresh_log
    hy down
    expect_eq "$rc" 1 "down with a failing stop.command"
    expect_in "stop.command" "$C/state/front.log"
    expect_call "container stop $CNAME"
    expect_eq "$(jq -r .status.state "$C/state/containers/$CNAME.json")" stopped "agent after down"
    expect_in "desired=running" "$D/agent.conf"   # down keeps what was recorded
    # down when everything works
    rm "$C/state/rc_stop.command"; fresh_log
    hy down
    expect_eq "$rc" 0 "down"
    # up: start.command first; the agent recorded as running comes back against the current address
    printf '%s' "$CADDY2" > "$C/state/tls_ip"; : > "$C/state/front.log"; fresh_log
    hy up
    expect_eq "$rc" 0 "up"
    expect_eq "$(cat "$C/state/front.log")" "start.command --core" "up runs start.command --core"
    expect_run_record "$CADDY2"
    no_supervisor_overrides
    # up --full passes its argument; a failing start.command starts no agent
    printf 7 > "$C/state/rc_start.command"; : > "$C/state/front.log"; fresh_log
    hy up --full
    expect_eq "$rc" 7 "up with a failing start.command"
    expect_eq "$(cat "$C/state/front.log")" "start.command --full" "up --full"
    expect_eq "$(count_calls 'run --detach')" 0 "agent started after start.command failed"
    rm "$C/state/rc_start.command"
    # an agent stopped on purpose stays stopped
    hy agent stop openclaw; expect_eq "$rc" 0 "agent stop"
    fresh_log
    hy up
    expect_eq "$rc" 0 "up with a stopped agent"
    expect_eq "$(count_calls 'run --detach')" 0 "agent recorded as stopped was started"
    # status: status.sh first, then the agents section; status.sh's status is kept
    hy status
    expect_eq "$rc" 0 "status"
    expect_in "status.sh output" "$C/out"
    expect_in "$CNAME" "$C/out"
    [[ $(grep -n "status.sh output" "$C/out" | cut -d: -f1) -lt $(grep -n "$CNAME" "$C/out" | head -n 1 | cut -d: -f1) ]] ||
        fail "the agents section is not after checks/status.sh"
    printf 4 > "$C/state/rc_status.sh"
    hy status
    expect_eq "$rc" 4 "status keeps checks/status.sh's exit status"
    expect_in "$CNAME" "$C/out"
    rm "$C/state/rc_status.sh"
    # the agents section failing makes status fail
    : > "$C/state/fail_ls"
    hy status
    [[ $rc != 0 ]] || fail "status passed although the agents section failed"
    rm "$C/state/fail_ls"
    # the existing commands still parse as before
    hy status extra; expect_eq "$rc" 2 "status with an argument"
    hy down extra; expect_eq "$rc" 2 "down with an argument"
    hy nosuch; expect_eq "$rc" 2 "unknown command"
    no_secrets
}

# agf BASE ARGS...: run the COPIED dispatcher ($F/agents/agent) from $C with HIVEYARD_PRIVATE_DIR=BASE.
agf() {
    local base=$1
    shift
    rc=0
    ( cd "$C" && /usr/bin/env -i HOME="$C/home" HIVEYARD_PRIVATE_DIR="$base" HIVEYARD_RELAY_STATE="$C/relay" \
        PATH="$PATH_STUBS" LANG=en_US.UTF-8 BUZZ_BIN="$STUBS/buzz" STUB_LOG="$C/stub.log" STUB_STATE="$C/state" \
        /bin/bash "$F/agents/agent" "$@" ) > "$C/out" 2> "$C/err" < /dev/null || rc=$?
}
# HIVEYARD_PRIVATE_DIR pointing into the checkout would make add write into agents/openclaw (the
# source) and remove --purge delete it. Run against a copy of the tree, so that a regression can
# only damage the copy: every command refuses before it calls a tool or touches a file.
t_private_dir_in_checkout() {
    newcase; mk_tree
    local base f before entry upper
    # BASE|REASON: the checkout copy and folders in it, other spellings of it (a leading //; upper
    # case where the file system ignores case), and folders that contain it (its parent, two up)
    local -a bases=("$F|inside" "$F/agents|inside" "$F/docs/new|inside" "/$F|inside" "/$F/agents|inside"
        "$C|contains" "$(dirname "$C")|contains")
    upper=$(printf '%s' "$F" | tr a-z A-Z)
    if [[ -d $upper && $upper -ef $F ]]; then bases+=("$upper|inside"); fi
    before=$(cd "$F" && find . | LC_ALL=C sort)
    for entry in "${bases[@]}"; do
        base=${entry%|*}
        fresh_log
        agf "$base" add openclaw
        [[ $rc != 0 ]] || fail "add with HIVEYARD_PRIVATE_DIR=$base"
        expect_in "${entry##*|} this checkout" "$C/err"
        [[ ! -e $C/stub.log ]] || { calls >&2; fail "add called a tool with HIVEYARD_PRIVATE_DIR=$base"; }
        [[ $(cd "$F" && find . | LC_ALL=C sort) == "$before" ]] || fail "add changed the checkout with HIVEYARD_PRIVATE_DIR=$base"
        [[ ! -e $C/agents && ! -e $(dirname "$C")/agents ]] || fail "add with HIVEYARD_PRIVATE_DIR=$base created an agents folder"
    done
    # an agent recorded inside the checkout copy (as an older version could have left it), and one
    # recorded under the copy's parent: remove --purge refuses and deletes nothing; nor does anything else
    printf 'runtime=openclaw\ncontainer=%s\ndesired=running\n' "$CNAME" > "$F/agents/openclaw/agent.conf"
    mkdir -p "$C/agents/openclaw"; printf 'runtime=openclaw\ncontainer=%s\n' "$CNAME" > "$C/agents/openclaw/agent.conf"
    before=$(cd "$F" && find . | LC_ALL=C sort)
    for entry in "${bases[@]}"; do
        base=${entry%|*}
        [[ $base != */docs/new ]] || continue
        for cmd in "remove openclaw --purge" "remove openclaw" "start openclaw" "stop openclaw" "login openclaw" \
            "status openclaw" "status" "start-desired" "stop-all"; do
            fresh_log
            # shellcheck disable=SC2086
            agf "$base" $cmd
            [[ $rc != 0 ]] || fail "$cmd with HIVEYARD_PRIVATE_DIR=$base"
            expect_in "${entry##*|} this checkout" "$C/err"
            [[ ! -e $C/stub.log ]] || { calls >&2; fail "$cmd called a tool with HIVEYARD_PRIVATE_DIR=$base"; }
            [[ $(cd "$F" && find . | LC_ALL=C sort) == "$before" ]] || fail "$cmd with HIVEYARD_PRIVATE_DIR=$base changed the checkout"
            [[ -f $C/agents/openclaw/agent.conf ]] || fail "$cmd with HIVEYARD_PRIVATE_DIR=$base deleted the agent under the copy's parent"
        done
    done
    for f in generate.sh runspec.sh genkey.mjs supervisor.mjs probe.mjs agent.conf; do
        [[ -f $F/agents/openclaw/$f ]] || fail "agents/openclaw/$f is gone"
    done
    # a relative base, a comma (it would reach the --mount values): refused before anything is created
    for base in "relative/dir" "$C/a,b" "$C/a=b"; do
        fresh_log
        agf "$base" add openclaw
        [[ $rc != 0 ]] || fail "add with HIVEYARD_PRIVATE_DIR=$base"
        expect_in "HIVEYARD_PRIVATE_DIR" "$C/err"
        [[ ! -e $C/stub.log && ! -e "$C/a,b" && ! -e "$C/a=b" && ! -e $C/relative ]] || fail "add with HIVEYARD_PRIVATE_DIR=$base created something"
    done
    # positive control: a sibling folder of the checkout copy works end to end, and its
    # remove --purge deletes only that agent
    rm -rf "$C/agents"
    fresh_log
    agf "$C/sibling" add openclaw
    expect_eq "$rc" 0 "add with HIVEYARD_PRIVATE_DIR at a sibling of the checkout"
    [[ -f $C/sibling/agents/openclaw/agent.conf && -d $C/sibling/agents/openclaw/workspace ]] || fail "the sibling agent was not set up"
    agf "$C/sibling" remove openclaw --purge
    expect_eq "$rc" 0 "remove --purge of the sibling agent"
    [[ ! -e $C/sibling/agents/openclaw ]] || fail "the sibling agent was not purged"
    [[ $(cd "$F" && find . | LC_ALL=C sort) == "$before" ]] || fail "the sibling agent changed the checkout"
}

# Nothing the dispatcher or the front door prints claims more containment than stage 1
# enforces (mounts, no capabilities, read-only root, non-root user, no published ports);
# network reach is said to be NOT limited.
FORBIDDEN_CLAIMS=("nothing else from this Mac" "fully contained" "isolated from the network" "cannot reach"
    "contained agent" "sandboxed" "only its public key leaves")
t_honest_wording() {
    newcase; mk_tree
    local all=$C/all phrase
    : > "$all"
    collect() { cat "$C/out" "$C/err" >> "$all"; }
    hy help; collect
    hy agent help; collect
    hy agent add openclaw; expect_eq "$rc" 0 "add"; collect
    printf '%s' "$CADDY2" > "$C/state/tls_ip"
    hy status; collect
    hy agent start openclaw; collect
    hy agent status openclaw; collect
    hy agent login openclaw; collect
    hy agent check openclaw; collect
    hy down; collect
    hy up; collect
    hy agent stop openclaw; collect
    hy agent remove openclaw; collect
    cat "$D/setup.log" >> "$all"
    hy agent remove openclaw --purge; collect
    hy status; collect
    for phrase in "${FORBIDDEN_CLAIMS[@]}"; do
        ! grep -qiF -- "$phrase" "$all" || { grep -iF -- "$phrase" "$all" >&2; fail "printed a containment claim stage 1 does not enforce: '$phrase'"; }
    done
    # step 2 (the mounts) says plainly that network reach is not limited
    expect_in "network reach is NOT limited" <(grep -F "[2/$TOTAL]" -A 2 "$all")
    # the closing statement of add still says it
    expect_in "gap   setup     Stage 1 is NOT network-contained" "$all"
    # step 13 says that OpenClaw downloads its Buzz plugin from npm at first start, unpinned;
    # in the uses: line, which --quiet never hides; every start says it (agent start: [1/1])
    local s
    for s in "[$TOTAL/$TOTAL] Start agent" "[1/1] Start agent"; do
        grep -F "$s" -A 2 "$all" > "$C/start-step"
        [[ -s $C/start-step ]] || fail "no '$s' step in the narration"
        expect_in "uses: grant:" "$C/start-step"
        expect_in "OpenClaw downloads its Buzz plugin @openclaw/buzz from registry.npmjs.org into the state volume" "$C/start-step"
        expect_in "registry.npmjs.org" "$C/start-step"
        expect_in "not pinned" "$C/start-step"
    done
    # step 3 pins the image only, and says so
    grep -F "[3/$TOTAL] Pull the pinned OpenClaw image" -A 2 "$all" > "$C/pull-step"
    expect_in "only that exact image build can run" "$C/pull-step"
    expect_in "it does not pin the Buzz plugin" "$C/pull-step"
    expect_not_in "only that exact build can run" "$all"
}

# The container stub refuses what the dispatcher must never issue, so the cases above
# would fail if it did.
t_stub_rejects() {
    newcase
    printf '%s\n' "$IMAGE" > "$C/state/images"; printf '%s\n' "$VOL" "other-vol" > "$C/state/volumes"
    mkdir -p "$C/m"
    local base="run --detach --name x --platform linux/arm64"
    local -a bad=(
        "ps" "delete $CNAME" "rm --force $CNAME" "stop --all" "ls" "system start" "network ls"
        "image pull $IMAGE" "image pull --platform linux/amd64 --progress plain $IMAGE"
        "volume create" "volume prune"
        "exec other-container buzz-admin list-members" "exec $CNAME sh"
        "exec -it --user 1000:1000 $CNAME sh -c id"
        "$base -p 127.0.0.1:1:1 $IMAGE" "$base --publish 1:1 $IMAGE" "$base --publish-socket /a:/b $IMAGE"
        "$base --ssh $IMAGE" "$base --virtualization $IMAGE" "$base --cap-add ALL $IMAGE"
        "$base --env-file /dev/null $IMAGE" "$base -e HOME $IMAGE" "$base --privileged $IMAGE"
        "$base -v $VOL:/state -v other-vol:/state $IMAGE" "$base -v /etc:/etc $IMAGE"
        "$base --mount type=bind,source=/nonexistent,target=/x $IMAGE"
        "run --detach --name x $IMAGE" "run --name x --platform linux/arm64 $IMAGE"
        "run --rm --platform linux/arm64 --user 0:0 -v $VOL:/state --entrypoint chown $IMAGE -R 1000:1000 /state"
        "run --rm --platform linux/arm64 --user 0:0 -v $VOL:/state --entrypoint sh $IMAGE -c id"
    )
    local b
    # positive control: the same invocation accepts a call the dispatcher makes
    STUB_LOG="$C/stub.log" STUB_STATE="$C/state" "$STUBS/container" image inspect "$IMAGE" >/dev/null ||
        fail "the container stub refused a valid call"
    for b in "${bad[@]}"; do
        # shellcheck disable=SC2086
        if STUB_LOG="$C/stub.log" STUB_STATE="$C/state" "$STUBS/container" $b >/dev/null 2>&1; then
            fail "the container stub accepted: container $b"
        fi
    done
}

# Source-level guards that back the behaviour above.
t_static() {
    local a=$root/agents/agent
    [[ -x $a ]] || fail "agents/agent is not executable"
    [[ $(grep -v '^#' "$a" | grep -m 1 -v '^[[:space:]]*$') == 'set -euo pipefail' ]] || fail "agents/agent must start with set -euo pipefail"
    ! grep -nE '\$\([[:space:]]*admit_bot' "$a" || fail "admit_bot is called in a command substitution"
    ! grep -nE 'admit_(redact|buzz|relay|scan)' "$a" || fail "only admit_bot may be called"
    ! grep -nwE 'eval' "$a" || fail "eval in agents/agent"
    ! grep -nE '(\.|source)[[:space:]]+"?\$?[{]?relay_env' "$a" || fail "relay.env is sourced"
    grep -q 'agents/agent' "$root/hiveyard" || fail "the front door does not call agents/agent"
    ! grep -nE '^[[:space:]]*(up|status|down)\).*exec ' "$root/hiveyard" || fail "up, status or down still exec"
}

t_shell() {
    newcase
    ag add openclaw; expect_eq "$rc" 0 "add"
    fresh_log
    ag shell openclaw
    expect_eq "$rc" 0 "shell"
    expect_eq "$(calls | tail -n 1)" "container exec --interactive --tty --user 1000:1000 --workdir /workspace $CNAME bash" "shell call"
    expect_in "stub shell in $CNAME" "$C/out"
    expect_in "the agent's own user" "$C/err"
    expect_in "read-only" "$C/err"
    ag shell; expect_eq "$rc" 2 "no name"
    ag shell openclaw extra; expect_eq "$rc" 2 "extra argument"
    ag shell 'bad name'; expect_eq "$rc" 2 "bad name"
    ag stop openclaw; expect_eq "$rc" 0 "stop"
    fresh_log
    ag shell openclaw
    expect_eq "$rc" 1 "shell on a stopped agent"
    expect_in "is not running" "$C/err"
    [[ ! -e $C/stub.log ]] || ! calls | grep -qF -- ' exec ' || fail "an exec was issued for a stopped agent"
}

t_logs() {
    newcase
    ag add openclaw; expect_eq "$rc" 0 "add"
    fresh_log
    ag logs openclaw
    expect_eq "$rc" 0 "logs"
    expect_eq "$(calls | tail -n 1)" "container logs $CNAME" "logs call"
    expect_in "stub log line 1" "$C/out"
    expect_in "stub red line" "$C/out"
    # no control character other than newline and tab may reach the terminal: not an ESC, a BEL
    # or a carriage return, so no clipboard write, title, charset switch, reset or overwrite
    ! LC_ALL=C grep -q "[$(printf '\001-\010\013-\037\177')]" "$C/out" || { od -c "$C/out" | head -20 >&2; fail "a control character reached the output"; }
    expect_in "after-osc52" "$C/out"; expect_in "after-osc-st" "$C/out"; expect_in "after-charset" "$C/out"
    expect_in "after-reset" "$C/out"; expect_in "after-bell" "$C/out"
    expect_not_in "Zm9v" "$C/out"; expect_not_in "pwned" "$C/out"
    fresh_log
    ag logs openclaw -f -n 5
    expect_eq "$rc" 0 "logs -f -n"
    expect_eq "$(calls | tail -n 1)" "container logs --follow -n 5 $CNAME" "logs -f -n call"
    ag logs openclaw -n abc; expect_eq "$rc" 2 "non-numeric -n"
    ag logs openclaw -n; expect_eq "$rc" 2 "-n without a value"
    ag logs openclaw --bogus; expect_eq "$rc" 2 "unknown flag"
    ag logs; expect_eq "$rc" 2 "no name"
    ag logs a b; expect_eq "$rc" 2 "two names"
    ag stop openclaw; expect_eq "$rc" 0 "stop"
    ag logs openclaw; expect_eq "$rc" 0 "logs on a stopped agent (that is when they are wanted)"
    expect_in "stub log line 1" "$C/out"
    ag remove openclaw; expect_eq "$rc" 0 "remove"
    ag logs openclaw; expect_eq "$rc" 1 "logs for an agent that does not exist"
}

# view_start PORT [FLAG...]: run `view` in the background; wait until it is listening.
view_start() {
    local port=$1; shift
    /usr/bin/env -i HOME="$C/home" HIVEYARD_PRIVATE_DIR="$C/priv" HIVEYARD_RELAY_STATE="$C/relay" \
        PATH="$PATH_STUBS" LANG=en_US.UTF-8 STUB_LOG="$C/stub.log" STUB_STATE="$C/state" \
        /bin/bash "$AGENT" view openclaw --port "$port" "$@" > "$C/out" 2> "$C/err" < /dev/null &
    VIEW_PID=$!
    local i
    for i in $(seq 1 80); do
        grep -q "listening on 127.0.0.1:$port" "$C/out" 2>/dev/null && return 0
        kill -0 "$VIEW_PID" 2>/dev/null || break
        sleep 0.1
    done
    cat "$C/err" >&2 || true
    fail "view did not start listening on $port"
}
# view_stop PORT: Ctrl-C the viewer (as the terminal would) and collect the dispatcher's status.
view_stop() {
    local port=$1 py
    py=$(pgrep -f "openclaw/viewer.py $port --" | head -n 1 || true)
    [[ -n $py ]] || fail "no viewer process found for port $port"
    kill -INT "$py"
    rc=0; wait "$VIEW_PID" || rc=$?
    VIEW_PID=""
}
free_port() { python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }
# viewer_gone PORT: no viewer process for PORT remains and nothing listens on it.
viewer_gone() {
    local w
    for w in $(seq 1 50); do pgrep -f "openclaw/viewer.py $1 --" >/dev/null || break; sleep 0.1; done
    ! pgrep -f "openclaw/viewer.py $1 --" >/dev/null || fail "a viewer for port $1 is still running"
    ! python3 -c 'import socket,sys; socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=1)' "$1" 2>/dev/null ||
        fail "port $1 still accepts connections"
}

t_view() {
    newcase
    ag add openclaw; expect_eq "$rc" 0 "add"
    local port token
    port=$(free_port)
    token=$(jq -r '.gateway.auth.token' "$D/config/openclaw.json")
    [[ $token =~ ^[0-9a-f]{48}$ ]] || fail "no gateway token in the generated config"
    fresh_log
    view_start "$port"
    # a connection through the window reaches the (stub) exec and comes back
    local back
    back=$(python3 - "$port" <<'EOF'
import socket, sys
s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=10)
s.sendall(b"GET /ping HTTP/1.1\r\n\r\n")
s.shutdown(socket.SHUT_WR)
got = b""
while True:
    d = s.recv(4096)
    if not d:
        break
    got += d
print(got.decode().split("\r")[0])
EOF
)
    expect_eq "$back" "GET /ping HTTP/1.1" "bytes through the window"
    # the token went to the clipboard and nowhere else
    expect_eq "$(cat "$C/state/clipboard")" "$token" "clipboard"
    view_stop "$port"
    expect_eq "$rc" 0 "view exit status"
    expect_in "window closed" "$C/err"
    # the exec carried each connection, as the agent's user, to the Gateway port, with no published port
    records | grep -qF "container"$'\037'"exec"$'\037'"--interactive"$'\037'"--user"$'\037'"1000:1000"$'\037'"$CNAME"$'\037'"node"$'\037'"-e"$'\037' ||
        { records | tr '\037' ' ' >&2; fail "the relay exec was not issued as expected"; }
    records | grep 'exec' | tr '\037' '\n' | grep -qx '18789' || fail "the relay exec was not given the Gateway port"
    ! calls | grep -qE -- ' (-p|--publish) |publish' || fail "a port was published"
    # narration: the secret is named by location, the grant is stated, the warnings are said
    expect_in "uses: secret: the Gateway token in $D/config/openclaw.json" "$C/err"
    expect_in "grant: a listener on this Mac's loopback only (127.0.0.1:$port)" "$C/err"
    expect_in "no port is published" "$C/err"
    expect_in "signed in for the agent too" "$C/err"
    expect_in "Ctrl-C" "$C/err"
    expect_in "uses: secret: the Gateway token" "$D/setup.log"
    no_secrets
    # --no-copy: the clipboard is not touched and there is no secret step
    rm -f "$C/state/clipboard"
    port=$(free_port)
    view_start "$port" --no-copy
    view_stop "$port"
    expect_eq "$rc" 0 "view --no-copy status"
    [[ ! -e $C/state/clipboard ]] || fail "--no-copy still wrote the clipboard"
    expect_not_in "uses: secret" "$C/err"
    no_secrets
    viewer_gone "$port"
    # SIGTERM and SIGHUP sent to the dispatcher alone (not the whole process group) must stop the
    # viewer too, and the dispatcher must say so and exit 0
    local sig
    for sig in TERM HUP; do
        port=$(free_port)
        view_start "$port"
        kill -"$sig" "$VIEW_PID"
        rc=0; wait "$VIEW_PID" || rc=$?; VIEW_PID=""
        expect_eq "$rc" 0 "view after SIG$sig to the dispatcher"
        expect_in "window closed" "$C/err"
        viewer_gone "$port"
    done
}

t_view_refusals() {
    newcase
    ag add openclaw; expect_eq "$rc" 0 "add"
    ag view; expect_eq "$rc" 2 "no name"
    ag view openclaw --port; expect_eq "$rc" 2 "--port without a value"
    ag view openclaw --port abc; expect_eq "$rc" 2 "--port not a number"
    ag view openclaw --port 80; expect_eq "$rc" 2 "--port below 1024"
    ag view openclaw --port 70000; expect_eq "$rc" 2 "--port above 65535"
    ag view openclaw --port 02000; expect_eq "$rc" 2 "--port with a leading zero (bash would read it as octal)"
    ag view openclaw --port 08080; expect_eq "$rc" 2 "--port 08080"
    expect_not_in "value too great" "$C/err"
    ag view openclaw --bogus; expect_eq "$rc" 2 "unknown flag"
    ag view 'bad name'; expect_eq "$rc" 2 "bad name"
    # a port that is already taken: status 1 and a hint
    local port
    port=$(free_port)
    python3 -c 'import socket,sys,time; s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(1); open(sys.argv[2], "w").close(); time.sleep(30)' "$port" "$C/holder.bound" &
    local holder=$!
    disown "$holder"
    local w
    for w in $(seq 1 100); do [[ -e $C/holder.bound ]] && break; sleep 0.1; done
    [[ -e $C/holder.bound ]] || fail "the port holder did not bind"
    ag view openclaw --port "$port"
    kill "$holder" 2>/dev/null || true
    expect_eq "$rc" 1 "a busy port"
    expect_in "already in use" "$C/err"
    # a stopped agent: refused before anything listens
    ag stop openclaw; expect_eq "$rc" 0 "stop"
    ag view openclaw --port "$(free_port)"
    expect_eq "$rc" 1 "view on a stopped agent"
    expect_in "is not running" "$C/err"
}

t_desktop() {
    newcase
    ag add openclaw; expect_eq "$rc" 0 "add"
    local ref cfg tok want
    ref=$(env -i HOME="$C/home" HIVEYARD_PRIVATE_DIR="$C/priv" PATH="$PATH_STUBS" /bin/bash -c \
        '. "$1/agents/lib/conf.sh"; . "$1/agents/openclaw/runspec.sh"; runspec_desktop_ref' _ "$root")
    [[ $ref =~ ^hiveyard-openclaw-desktop:[0-9a-f]{12}$ ]] || fail "the desktop reference is '$ref'"
    cfg=$D/config/openclaw.json
    [[ $(jq 'has("desktop")' "$cfg") == false ]] || fail "a default agent has a desktop block"
    tok=$(jq -r .gateway.auth.token "$cfg")
    # usage and refusals
    ag desktop; expect_eq "$rc" 2 "no arguments"
    ag desktop openclaw; expect_eq "$rc" 2 "no action"
    ag desktop openclaw bogus; expect_eq "$rc" 2 "unknown action"
    ag desktop openclaw enable extra; expect_eq "$rc" 2 "extra argument"
    ag desktop 'bad name' enable; expect_eq "$rc" 2 "bad name"
    ag desktop nosuch enable; [[ $rc != 0 ]] || fail "an agent that does not exist was accepted"

    # enable: build the layer, record it, rewrite the configuration, recreate on the new image
    fresh_log
    ag desktop openclaw enable
    expect_eq "$rc" 0 "enable"
    expect_call "container build --platform linux/arm64 --progress plain --tag $ref --build-arg BASE=$IMAGE --file $root/agents/openclaw/desktop/Dockerfile $root/agents/openclaw/desktop"
    expect_eq "$(grep -o '\[[0-9]*/[0-9]*\]' "$C/err" | tr '\n' ' ')" "[1/4] [2/4] [3/4] [4/4] " "numbered steps"
    expect_in "Build the desktop layer $ref" "$C/err"
    expect_in "NOT pinned" "$C/err"
    expect_in "built $ref" "$C/err"
    grep -qx 'desktop=yes' "$D/agent.conf" || fail "agent.conf does not record desktop=yes"
    [[ $(jq -c .desktop "$cfg") == '{"host":{"enabled":true,"managed":false,"port":5900,"passwordFile":"/config/desktop-password"}}' ]] || fail "the desktop block is wrong"
    [[ $(mode_of "$D/config/desktop-password") == 600 && $(wc -c < "$D/config/desktop-password") -eq 8 ]] || fail "VNC password length or permissions"
    cp "$D/config/desktop-password" "$C/first-password"
    [[ $(jq -r .gateway.auth.token "$cfg") == "$tok" ]] || fail "the gateway token changed"
    [[ $(jq -r .gateway.bind "$cfg") == loopback ]] || fail "the gateway bind changed"
    [[ -f $D/desktop-build.log && $(mode_of "$D/desktop-build.log") == 600 ]] || fail "the build log is missing or not mode 0600"
    expect_run_record "$CADDY"
    ! calls | grep -qE -- ' (-p|--publish) ' || fail "a port was published"
    expect_in "open Screen Sharing from the live dashboard" "$C/err"
    expect_in "grant:" "$D/setup.log" 2>/dev/null || true
    expect_in "Build the desktop layer" "$D/setup.log"
    no_secrets
    ag status; expect_eq "$rc" 0 "status"
    expect_not_in "not the image pinned" "$C/err"

    # a second enable builds nothing
    fresh_log
    ag desktop openclaw enable; expect_eq "$rc" 0 "second enable"
    ! calls | grep -qF 'container build' || fail "an existing layer was rebuilt"
    expect_in "already built" "$C/err"
    expect_run_record "$CADDY"

    # rerunning add on a desktop agent keeps the desktop: same layer, same config, same token
    fresh_log
    ag add openclaw; expect_eq "$rc" 0 "add on a desktop agent"
    ! calls | grep -qF 'container build' || fail "add rebuilt an existing layer"
    ! calls | grep -qF 'container image pull' || fail "add pulled an image for a desktop agent"
    expect_in "already built" "$C/err"
    expect_run_record "$CADDY"
    [[ $(jq -c .desktop "$cfg") == '{"host":{"enabled":true,"managed":false,"port":5900,"passwordFile":"/config/desktop-password"}}' ]] || fail "add dropped the desktop block"
    cmp -s "$D/config/desktop-password" "$C/first-password" || fail "rerunning setup rotated the VNC password"
    [[ $(jq -r .gateway.auth.token "$cfg") == "$tok" ]] || fail "add changed the gateway token"
    grep -qx 'desktop=yes' "$D/agent.conf" || fail "add lost desktop=yes"

    # disable: back to the pinned base and a configuration without the desktop
    fresh_log
    ag desktop openclaw disable; expect_eq "$rc" 0 "disable"
    expect_eq "$(grep -o '\[[0-9]*/[0-9]*\]' "$C/err" | tr '\n' ' ')" "[1/3] [2/3] [3/3] " "numbered steps (disable)"
    ! calls | grep -qF 'container build' || fail "disable built something"
    grep -qx 'desktop=no' "$D/agent.conf" || fail "agent.conf does not record desktop=no"
    [[ $(jq 'has("desktop")' "$cfg") == false ]] || fail "disable left the desktop block"
    [[ ! -e $D/config/start-desktop.sh && ! -e $D/config/desktop-password ]] || fail "disable left the desktop enabled"
    [[ $(jq -r .gateway.auth.token "$cfg") == "$tok" ]] || fail "disable changed the gateway token"
    expect_run_record "$CADDY"
    records | grep 'run.--detach' | tr '\037' '\n' | grep -qxF "$IMAGE" || fail "disable did not return to the pinned image"

    # a failing build changes nothing: the setting stays no, nothing is recreated
    grep -vxF "$ref" "$C/state/images" > "$C/state/images.new" || true; mv "$C/state/images.new" "$C/state/images"
    touch "$C/state/fail_build"
    fresh_log
    ag desktop openclaw enable
    expect_eq "$rc" 1 "a failing build"
    expect_in "the build failed" "$C/err"
    expect_in "apt-get failed" "$C/err"
    grep -qx 'desktop=no' "$D/agent.conf" || fail "a failed build changed agent.conf"
    [[ $(jq 'has("desktop")' "$cfg") == false ]] || fail "a failed build changed the configuration"
    ! calls | grep -qE 'container (rm|stop)|run --detach' || fail "a failed build touched the running container"
    rm -f "$C/state/fail_build"

    # a stopped agent: recorded and configured, but not started
    ag stop openclaw; expect_eq "$rc" 0 "stop"
    fresh_log
    ag desktop openclaw enable; expect_eq "$rc" 0 "enable on a stopped agent"
    grep -qx 'desktop=yes' "$D/agent.conf" || fail "not recorded for a stopped agent"
    expect_in "is not running" "$C/err"
    ! calls | grep -qF 'run --detach' || fail "a stopped agent was started"
    no_secrets
}

t_siblings() {
    newcase
    ag add openclaw; expect_eq "$rc" 0 "add"
    local cfg tok k1 k2 sig
    cfg=$D/config/openclaw.json
    tok=$(jq -r .gateway.auth.token "$cfg")
    k1=$(printf 'c%.0s' {1..64}); k2=$(printf 'd%.0s' {1..64}); sig=$(printf 'e%.0s' {1..128})
    [[ $(jq -r '.channels.buzz | has("authTag")' "$cfg") == false ]] || fail "a default agent has an authTag"
    # usage and refusals
    ag siblings; expect_eq "$rc" 2 "no arguments"
    ag siblings openclaw; expect_eq "$rc" 2 "no action"
    ag siblings openclaw bogus; expect_eq "$rc" 2 "unknown action"
    ag siblings openclaw enable; expect_eq "$rc" 2 "enable without keys"
    ag siblings openclaw enable "${k1%?}"; expect_eq "$rc" 2 "a short key"
    ag siblings openclaw enable "$(printf %s "$k1" | tr a-f A-F)"; expect_eq "$rc" 2 "an uppercase key"
    ag siblings openclaw disable "$k1"; expect_eq "$rc" 2 "disable with a key"
    ag siblings 'bad name' enable "$k1"; expect_eq "$rc" 2 "bad name"
    ag siblings nosuch enable "$k1"; [[ $rc != 0 ]] || fail "an agent that does not exist was accepted"
    # no proof yet: refused with the way to make one, nothing recorded or restarted
    fresh_log
    ag siblings openclaw enable "$k1" "$k2"; expect_eq "$rc" 1 "enable without a proof"
    expect_in "Authorize external identity" "$C/err"
    ! grep -q '^siblings=yes' "$D/agent.conf" || fail "a refused enable recorded siblings=yes"
    ! calls | grep -qF 'run --detach' || fail "a refused enable recreated the container"
    # a proof from another owner: the configuration is not written and the setting is rolled back
    printf '["auth","%s","","%s"]\n' "$k1" "$sig" > "$D/owner-proof.json"
    fresh_log
    ag siblings openclaw enable "$k1" "$k2"; expect_eq "$rc" 1 "a proof from another owner"
    expect_in "configuration not written" "$C/err"
    expect_in "restored previous messaging settings" "$C/err"
    ! grep -qE '^(siblings|allow_from)=' "$D/agent.conf" || fail "the failed enable changed the original configuration"
    [[ $(jq -r '.channels.buzz | has("authTag")' "$cfg") == false ]] || fail "a bad proof reached the configuration"
    ! calls | grep -qF 'run --detach' || fail "a failed enable recreated the container"
    expect_not_in "$sig" "$C/err"
    # the real thing
    printf '["auth","%s","","%s"]\n' "$OWNER_PUB" "$sig" > "$D/owner-proof.json"; chmod 644 "$D/owner-proof.json"
    fresh_log
    ag siblings openclaw enable "$k1" "$k2"; expect_eq "$rc" 0 "enable"
    expect_eq "$(grep -o '\[[0-9]*/[0-9]*\]' "$C/err" | tr '\n' ' ')" "[1/4] [2/4] [3/4] [4/4] " "numbered steps"
    [[ $(mode_of "$D/owner-proof.json") == 600 ]] || fail "the proof file was not made owner-only"
    grep -qx 'siblings=yes' "$D/agent.conf" && grep -qx "allow_from=$k1,$k2" "$D/agent.conf" || fail "agent.conf does not record the siblings setting"
    jq -e '.channels.buzz.authTag == {source:"file", provider:"buzzauth", id:"value"}' "$cfg" >/dev/null || fail "no authTag reference"
    [[ $(jq -c .channels.buzz.groupAllowFrom "$cfg") == "[\"$OWNER_PUB\",\"$k1\",\"$k2\"]" ]] || fail "groupAllowFrom is wrong"
    [[ $(jq -c . "$D/config/buzz-auth-tag.json") == "$(jq -c . "$D/owner-proof.json")" ]] || fail "the proof copy differs"
    [[ $(jq -r .gateway.auth.token "$cfg") == "$tok" ]] || fail "the gateway token changed"
    expect_run_record "$CADDY"
    ! calls | grep -qE -- ' (-p|--publish) ' || fail "a port was published"
    expect_in "add those agents to room 'containment-lab'" "$C/err"
    expect_in "direct your Buzz agents to run commands as you" "$C/err"
    for f in "$C/out" "$C/err" "$C/stub.log" "$D/setup.log"; do [[ ! -f $f ]] || expect_not_in "$sig" "$f"; done
    no_secrets
    # rerunning add keeps it
    fresh_log
    ag add openclaw; expect_eq "$rc" 0 "add on a siblings agent"
    jq -e '.channels.buzz | has("authTag")' "$cfg" >/dev/null || fail "add dropped the authTag"
    # A rejected update to an enabled agent must preserve its old proof and senders.
    cp "$D/agent.conf" "$C/sibling-before"
    cp "$D/owner-proof.json" "$C/good-proof"
    printf 'invalid proof\n' > "$D/owner-proof.json"
    ag siblings openclaw enable "$k1"
    expect_eq "$rc" 1 "invalid update to active siblings"
    cmp -s "$D/agent.conf" "$C/sibling-before" || fail "failed update lost existing sibling settings"
    cmp -s "$D/config/buzz-auth-tag.json" "$C/good-proof" || fail "failed update changed the active proof"
    cp "$C/good-proof" "$D/owner-proof.json"
    # disable: no authTag, owner-only senders, the proof file kept
    fresh_log
    ag siblings openclaw disable; expect_eq "$rc" 0 "disable"
    expect_eq "$(grep -o '\[[0-9]*/[0-9]*\]' "$C/err" | tr '\n' ' ')" "[1/3] [2/3] [3/3] " "numbered steps (disable)"
    grep -qx 'siblings=no' "$D/agent.conf" || fail "agent.conf does not record siblings=no"
    [[ $(jq -r '.channels.buzz | has("authTag")' "$cfg") == false ]] || fail "disable left the authTag"
    [[ $(jq -c .channels.buzz.groupAllowFrom "$cfg") == "[\"$OWNER_PUB\"]" ]] || fail "disable kept extra senders"
    [[ ! -e $D/config/buzz-auth-tag.json && -f $D/owner-proof.json ]] || fail "disable left the proof copy or deleted the proof"
    expect_run_record "$CADDY"
    no_secrets
}

t_dm() {
    newcase
    ag add openclaw; expect_eq "$rc" 0 "add"
    local cfg room dmid
    cfg=$D/config/openclaw.json
    room=$(sed -n 's/^room_uuid=//p' "$D/agent.conf")
    dmid=99999999-8888-7777-6666-555555555555
    ag dm; expect_eq "$rc" 2 "no arguments"
    ag dm openclaw; expect_eq "$rc" 2 "no channel"
    ag dm openclaw not-a-uuid; expect_eq "$rc" 2 "a bad channel ID"
    ag dm openclaw BDA159BB-4CAF-4261-ABF6-AFDED6AA0324; expect_eq "$rc" 2 "an uppercase channel ID"
    ag dm openclaw "$room"; expect_eq "$rc" 2 "the room as a DM"
    ag dm openclaw "$dmid" extra; expect_eq "$rc" 2 "an extra argument"
    ag dm nosuch "$dmid"; [[ $rc != 0 ]] || fail "an agent that does not exist was accepted"
    fresh_log
    ag dm openclaw 99999999-8888-7777-6666-000000000000
    expect_eq "$rc" 1 "wrong conversation was refused"
    ! grep -q '^dm_channel=' "$D/agent.conf" || fail "unverified DM was persisted"
    ! calls | grep -qF 'run --detach' || fail "an unverified DM restarted the VM"
    # Existing agents created before the public key was persisted use their setup record.
    sed -i.bak '/^bot_pubkey=/d' "$D/agent.conf"
    fresh_log
    ag dm openclaw "$dmid"; expect_eq "$rc" 0 "dm"
    expect_eq "$(grep -o '\[[0-9]*/[0-9]*\]' "$C/err" | tr '\n' ' ')" "[1/3] [2/3] [3/3] " "numbered steps"
    grep -qx "dm_channel=$dmid" "$D/agent.conf" || fail "agent.conf does not record the DM"
    jq -e --arg d "$dmid" --arg r "$room" '.channels.buzz.groups[$d] == {requireMention: false} and .channels.buzz.defaultTo == $r and (.channels.buzz.groups | has($r))' "$cfg" >/dev/null || fail "the DM is not configured next to the room"
    expect_run_record "$CADDY"
    expect_in "siblings is not enabled" "$C/err"
    no_secrets
    fresh_log
    ag add openclaw; expect_eq "$rc" 0 "add keeps the DM"
    jq -e --arg d "$dmid" '.channels.buzz.groups | has($d)' "$cfg" >/dev/null || fail "add dropped the DM"
    fresh_log
    ag dm openclaw off; expect_eq "$rc" 0 "dm off"
    grep -qx 'dm_channel=none' "$D/agent.conf" || fail "agent.conf does not record dm_channel=none"
    [[ $(jq -c --arg r "$room" '.channels.buzz.groups | keys == [$r]' "$cfg") == true ]] || fail "off kept the DM"
    expect_not_in "siblings is not enabled" "$C/err"
    no_secrets
}

ALL="t_add_fresh t_add_idempotent t_auth_not_implemented t_relay_not_localhost t_names t_interruptions
t_genkey_output_untrusted t_redaction_fails_closed t_quiet t_start t_stop_status_stale t_remove t_login t_login_pending
t_add_refreshes_files t_loops_continue t_loops_stdin t_desired_not_recorded t_front_door t_private_dir_in_checkout
t_honest_wording t_stub_rejects t_shell t_logs t_view t_view_refusals t_desktop t_siblings t_dm t_static"
if [[ -n ${1-} ]]; then "$1"; echo "$1: ok"; exit 0; fi
for t in $ALL; do "$t"; done
echo "test_agent.sh: all checks passed"
