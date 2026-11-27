#!/bin/bash
# Exercise bot admission with stub `buzz` and `container` programs: no real
# relay, container, network, credentials, ~/.hiveyard or ~/.local/state is touched.
# Every case runs admit_bot in a fresh `bash -c` (set -euo pipefail) with a clean
# environment: a temp HOME, HIVEYARD_PRIVATE_DIR, HIVEYARD_RELAY_STATE and a PATH
# with the stubs first.
set -euo pipefail
export LC_ALL=C   # the test's own greps meet invalid bytes on purpose
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
expect_in() { grep -qF -- "$1" "$2" || { cat "$2" >&2; fail "missing '$1' in $2"; }; }
expect_not_in() { ! grep -qF -- "$1" "$2" || { cat "$2" >&2; fail "unexpected '$1' in $2"; }; }
mode() { stat -f %Lp "$1" 2>/dev/null || stat -c %a "$1"; }
expect_eq() { [[ $1 == "$2" ]] || fail "$3: expected '$2', got '$1'"; }

PK=cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
UUID=00000000-0000-4000-8000-000000000001
OTHER_UUID=00000000-0000-4000-8000-000000000002
HEXKEY=9f2a7c41d0b8e3659a1f4c7d2e8b0a6359d1c4f7a2e8b3069c5d1f4a7e2b8c30
NSECKEY=nsec1fakefakefakefakefakefakefakefakefakefakefakefakefakefakefa   # shaped like an nsec (58 data characters)
TOKENKEY=$(printf '%s' "$HEXKEY" | tr a-f A-F)   # the same kind of key in upper case
PATH_STUBS="$root/agents/test/stubs:/usr/bin:/bin:/usr/sbin:/sbin"
ncase=0

# newcase [KEY]: a fresh isolated case directory with an owner key file (0600).
newcase() {
    ncase=$((ncase + 1))
    KEY=${1:-$HEXKEY}
    C=$tmp/case$ncase
    mkdir -p "$C/home" "$C/priv" "$C/relay" "$C/state"
    chmod 700 "$C/relay"
    (umask 077; printf '%s\n' "$KEY" > "$C/relay/owner-key.txt")
    printf '%s' "$KEY" > "$C/state/expect_key"
    : > "$C/state/relay_members"
}
seed_agent() { # UUID: agent.conf already records the room
    mkdir -p "$C/priv/agents/openclaw"
    chmod 700 "$C/priv/agents/openclaw"
    printf 'room_uuid=%s\n' "$1" > "$C/priv/agents/openclaw/agent.conf"
    chmod 600 "$C/priv/agents/openclaw/agent.conf"
}
seed_room() { printf '%s' "$1" > "$C/state/room_uuid"; printf '%s' containment-lab > "$C/state/room_name"; }

# run [QUIET=1] [TOTAL=n] -- ARGS: runs admit_bot ARGS; sets rc, and leaves
# out/err/setup.log/stub.log/envlist/exportlist in $C.
run() {
    local quiet=0 total="" setopt="" path=$PATH_STUBS
    while [[ ${1-} != -- ]]; do
        case $1 in
            QUIET=*) quiet=${1#QUIET=} ;;
            TOTAL=*) total=${1#TOTAL=} ;;
            SETOPT=*) setopt=${1#SETOPT=} ;;   # a shell option the caller has on (x or a)
            SHIM=1) path="$tmp/shim:$PATH_STUBS" ;;
        esac
        shift
    done
    shift
    rc=0
    /usr/bin/env -i HOME="$C/home" HIVEYARD_PRIVATE_DIR="$C/priv" HIVEYARD_RELAY_STATE="$C/relay" \
        PATH="$path" LANG=en_US.UTF-8 SETOPT="$setopt" BUZZ_BIN="${BUZZ_BIN_OVERRIDE:-$root/agents/test/stubs/buzz}" \
        STUB_LOG="$C/stub.log" STUB_STATE="$C/state" ROOT="$root" C="$C" QUIET="$quiet" \
        ${total:+NARRATE_TOTAL=$total} \
        /bin/bash -c '
            set -euo pipefail
            . "$ROOT/agents/admit.sh"
            narrate_init "$C/setup.log" "$QUIET"
            rc=0
            if [[ -n $SETOPT ]]; then set "-$SETOPT"; fi
            admit_bot "$@" || rc=$?
            set +xa
            env > "$C/envlist"
            export -p > "$C/exportlist"
            if [[ -n ${_admit_key+x} ]]; then echo set > "$C/keyvar"; fi
            exit "$rc"
        ' _ "$@" > "$C/out" 2> "$C/err" < /dev/null || rc=$?
}

calls() { [[ -f $C/stub.log ]] || return 0; tr '\0' ' ' < "$C/stub.log" | sed 's/ | key=.*//'; }
mutating() { calls | grep -E 'add-member|channels create' || true; }
no_key_anywhere() { # every file of the case, except the two that legitimately hold it (and the stub input leak_value)
    local found
    found=$(grep -rlF -- "$KEY" "$C" | sed "s|^$C/||" | grep -v '^state/leak_value$' | sort | tr '\n' ' ' || true)
    expect_eq "$found" "relay/owner-key.txt state/expect_key " "files containing the key"
}


# ---- round-1 review cases (each is a function so it can be run alone: test_admit.sh NAME) ----
NSECVEC=nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5   # NIP-19 test vector
NSECHEX=67dea2ed018072d675f5415ecfaed7d2597555e202d85b3d65ea4e58d2d92ffa
UPPER_NSEC=$(printf '%s' "$NSECVEC" | tr a-z A-Z)
UNRELATED=91bd5912e62233a652e1c204d194d053aff8602a544fc07f32af393889456751   # a 64-hex id that is no key's
mkdir -p "$tmp/shim"
# A sed that reports when the owner key is in its environment under any name but
# BUZZ_PRIVATE_KEY (the stubs legitimately get that one and run sed themselves).
cat > "$tmp/shim/sed" <<'SHIM'
#!/bin/bash
k=$(cat "$STUB_STATE/expect_key")
if [[ -f $STUB_STATE/sed_fail ]]; then   # make the redacting sed (the one with the nsec pattern) fail
    for a in "$@"; do [[ $a != *Nn* ]] || exit 1; done
fi
if env | grep -F -- "$k" | grep -qv '^BUZZ_PRIVATE_KEY='; then echo leak >> "$STUB_STATE/sed_leak"; fi
exec /usr/bin/sed "$@"
SHIM
chmod +x "$tmp/shim/sed"

no_forms() { # files named in $@ must lack the key and (when set) its hex form
    local f
    for f in "$@"; do
        expect_not_in "$KEY" "$C/$f"
        [[ -z ${KEYHEX-} ]] || expect_not_in "$KEYHEX" "$C/$f"
    done
}

t_shim_selfcheck() {
    newcase
    STUB_STATE=$C/state PATH="$tmp/shim:$PATH" SOMEVAR="$KEY" "$tmp/shim/sed" -n p /dev/null
    [[ -f $C/state/sed_leak ]] || fail "the sed shim cannot see a key in the environment"
    newcase
    run SHIM=1 -- containment-lab "$PK"
    expect_eq "$rc" 0 "baseline run with the sed shim"
    [[ ! -f $C/state/sed_leak ]] || fail "the key reached a sed environment in a plain run"
}

# Options inherited from the caller (bash -x ./hiveyard up, set -a) must not leak the key.
t_xtrace() {
    local k
    for k in "$HEXKEY" "$NSECVEC"; do
        newcase "$k"; KEYHEX=""; [[ $k != "$NSECVEC" ]] || KEYHEX=$NSECHEX
        run SETOPT=x -- containment-lab "$PK"
        expect_eq "$rc" 0 "admit_bot under xtrace ($k)"
        grep -q '^+' "$C/err" || fail "the xtrace case did not trace anything, so it proves nothing"
        no_forms out err setup.log stub.log envlist exportlist
        no_key_anywhere
    done
    KEYHEX=""
}
t_allexport() {
    local k
    for k in "$HEXKEY" "$NSECVEC"; do
        newcase "$k"
        run SETOPT=a SHIM=1 -- containment-lab "$PK"
        expect_eq "$rc" 0 "admit_bot under allexport ($k)"
        [[ ! -f $C/state/sed_leak ]] || fail "allexport put the key variable into a child process environment"
        no_key_anywhere
    done
}

leaky() { # KEY LEAK_VALUE MODE DESCRIPTION
    newcase "$1"; printf '%s\n' "$PK" > "$C/state/relay_members"
    printf '%s' "$3" > "$C/state/mode"
    printf '%s' "$2" > "$C/state/leak_value"
    [[ $3 != leak-container ]] || : > "$C/state/relay_members"
    run -- containment-lab "$PK"
    expect_eq "$rc" 2 "$4"
    expect_eq "$(mutating)" "" "$4: mutating calls after tool output that cannot be shown"
    local half f
    for half in "${1:0:8}" "${1: -8}"; do   # neither end of the key may show, even if the middle is cut
        for f in out err setup.log stub.log; do expect_not_in "$half" "$C/$f"; done
    done
    KEYHEX=""; [[ $1 != "$NSECVEC" ]] || KEYHEX=$NSECHEX
    no_forms out err setup.log stub.log envlist exportlist
    if [[ $2 != *[[:cntrl:]]* ]]; then   # a printable rendering must be gone too
        local f; for f in out err setup.log; do expect_not_in "$2" "$C/$f"; done
    fi
    no_key_anywhere
    ! grep -q $'\033' "$C/err" || fail "$4: an escape sequence reached the terminal"
    KEYHEX=""
}
# The tool splits the key with control characters that the display cleaning removes.
t_split_key() {
    local mode k
    for mode in leak-buzz leak-container; do
        leaky "$HEXKEY" "${HEXKEY:0:10}"$'\033[1m'"${HEXKEY:10}" "$mode" "ESC-split hex key ($mode)"
        leaky "$NSECVEC" "${NSECVEC:0:8}"$'\r'"${NSECVEC:8}" "$mode" "CR-split nsec ($mode)"
        leaky "$HEXKEY" "${HEXKEY:0:20}"$'\a\b'"${HEXKEY:20}" "$mode" "BEL-split hex key ($mode)"
    done
}
# relay.sh writes an nsec; the same key in hex (either case) must be redacted too.
t_hex_of_nsec() {
    local mode
    for mode in leak-buzz leak-container; do
        leaky "$NSECVEC" "$NSECHEX" "$mode" "hex form of the nsec ($mode)"
        leaky "$NSECVEC" "$(printf '%s' "$NSECHEX" | tr a-f A-F)" "$mode" "upper-case hex of the nsec ($mode)"
        leaky "$NSECVEC" "${NSECVEC}" "$mode" "the nsec itself ($mode)"
    done
}
t_upper_nsec() {
    local mode
    for mode in leak-buzz leak-container; do
        leaky "$HEXKEY" "$(printf '%s' "$NSECVEC" | tr a-z A-Z)" "$mode" "upper-case NSEC1 token ($mode)"
        leaky "$HEXKEY" "$(printf '%s' "$HEXKEY" | tr a-f A-F)" "$mode" "upper-case hex key ($mode)"
    done
}
# Tool output with a byte that is invalid UTF-8, under a UTF-8 locale.
t_invalid_byte() {
    local mode
    for mode in leak-buzz leak-container; do
        leaky "$HEXKEY" "before"$'\377'" $HEXKEY after" "$mode" "invalid byte next to the key ($mode)"
        expect_in "failed" "$C/err"
    done
    for mode in junk-byte; do
        newcase; printf '%s' "$mode" > "$C/state/mode"
        run -- containment-lab "$PK"
        expect_eq "$rc" 0 "invalid byte in successful output must not break parsing"
        expect_eq "$(cat "$C/out")" "$UUID" "stdout with invalid bytes in tool output"
        rm -f "$C/stub.log"
        run -- containment-lab "$PK"
        expect_eq "$rc" 0 "rerun with invalid bytes in tool output"
        expect_eq "$(mutating | wc -l | tr -d ' ')" 0 "mutating calls on a rerun with invalid bytes"
    done
}
# If the redaction step itself fails, nothing from the tool is shown.
t_fail_closed() {
    newcase; printf '%s\n' "$PK" > "$C/state/relay_members"
    printf leak-buzz > "$C/state/mode"; : > "$C/state/sed_fail"
    run SHIM=1 -- containment-lab "$PK"
    expect_eq "$rc" 2 "failing redaction"
    expect_in "could not be checked for the owner key" "$C/err"
    for f in out err setup.log stub.log; do expect_not_in "$KEY" "$C/$f"; done
}
# The manual commands do what they say, but they do not finish the setup: every run checks the
# room and the role with the owner key file, so the text must say that the file is still needed
# and what to do, and must not promise that running the commands by hand completes anything.
NEEDS_KEY="but this setup still needs the owner key file on this Mac to verify the room and the role and to continue"
NEEDS_KEY_WHAT="restore the key there (mode 0600) or use a relay initialised with init-new"
RELAY_CMD="container exec hiveyard-buzz-relay buzz-admin add-member --pubkey $PK"
manual_text() { sed -n '/refusing to continue/,$p' "$C/err" > "$C/manual"; }   # the fallback, not the step lines
check_manual_text() {
    manual_text
    expect_in "$NEEDS_KEY" "$C/manual"
    expect_in "$NEEDS_KEY_WHAT" "$C/manual"
    expect_in "$NEEDS_KEY" "$C/setup.log"
    local s
    for s in "finish by hand" "do it by hand" "Or finish" "Or do it"; do expect_not_in "$s" "$C/err"; done
}
# agent.conf records the room and the key file is unusable: no duplicate room is suggested.
t_recorded_fallback() {
    newcase; printf '%s\n' "$PK" > "$C/state/relay_members"
    seed_room "$UUID"; seed_agent "$UUID"; chmod 644 "$C/relay/owner-key.txt"
    run -- containment-lab "$PK"
    expect_eq "$rc" 2 "recorded room, key mode 0644"
    expect_in "buzz channels add-member --channel $UUID --pubkey $PK --role bot" "$C/err"
    expect_in "chmod 600 $C/relay/owner-key.txt" "$C/err"
    sed -n '/refusing to continue/,$p' "$C/err" > "$C/manual"   # the fallback text, not the step line
    expect_in "chmod 600" "$C/manual"
    expect_not_in "channels create" "$C/manual"
    expect_not_in "<room uuid>" "$C/manual"
    expect_not_in "put the new room" "$C/manual"
    expect_eq "$(calls | grep -c '^buzz' || true)" 0 "buzz calls with an unusable key"
    check_manual_text
    expect_not_in "$RELAY_CMD" "$C/manual"
    expect_not_in "$KEY" "$C/err"
    # the same, but the key file cannot even be loaded: nothing ran, so the relay command is listed too
    newcase; printf '%s\n' "$PK" > "$C/state/relay_members"
    seed_room "$UUID"; seed_agent "$UUID"
    mv "$C/relay/owner-key.txt" "$C/real-key"; ln -s "$C/real-key" "$C/relay/owner-key.txt"
    run -- containment-lab "$PK"
    expect_eq "$rc" 2 "recorded room, symlinked key"
    [[ ! -e $C/stub.log ]] || fail "recorded room, symlinked key: a tool ran"
    check_manual_text
    expect_in "ask   setup       $RELAY_CMD" "$C/manual"
    expect_in "buzz channels add-member --channel $UUID --pubkey $PK --role bot" "$C/manual"
    expect_not_in "channels create" "$C/manual"
    expect_not_in "$KEY" "$C/err"
    newcase; chmod 644 "$C/relay/owner-key.txt"   # nothing recorded: the create command is still given
    run -- containment-lab "$PK"
    expect_eq "$rc" 2 "no recorded room, key mode 0644"
    expect_in "chmod 600 $C/relay/owner-key.txt" "$C/err"
    expect_in "buzz channels create --name containment-lab" "$C/err"
    expect_in "--channel <room uuid>" "$C/err"
}
# An archived room with the exact name is never ignored, never adopted.
t_archived() {
    newcase; printf '%s\n' "$PK" > "$C/state/relay_members"      # (a) not recorded
    seed_room "$OTHER_UUID"; : > "$C/state/room_archived"
    run -- containment-lab "$PK"
    expect_eq "$rc" 3 "archived room, nothing recorded"
    expect_in "already exists but is archived" "$C/err"
    expect_in "unarchive or delete it" "$C/err"
    expect_eq "$(mutating)" "" "mutating calls with an archived same-name room"
    expect_eq "$(cat "$C/out")" "" "stdout on refusal"
    newcase; printf '%s\n' "$PK" > "$C/state/relay_members"      # (a) recorded UUID differs
    seed_room "$OTHER_UUID"; : > "$C/state/room_archived"; seed_agent "$UUID"
    run -- containment-lab "$PK"
    expect_eq "$rc" 3 "archived room, a different UUID recorded"
    expect_in "already exists but is archived" "$C/err"
    expect_eq "$(mutating)" "" "mutating calls (archived, differing UUID)"
    newcase; printf '%s\n' "$PK" > "$C/state/relay_members"      # (b) recorded room is archived
    seed_room "$UUID"; : > "$C/state/room_archived"; seed_agent "$UUID"
    run -- containment-lab "$PK"
    expect_eq "$rc" 3 "the recorded room is archived"
    expect_in "recorded room is archived" "$C/err"
    expect_eq "$(mutating)" "" "mutating calls (recorded room archived)"
}


# A key wrapped by whitespace or an escape sequence: neither half shows and the run stops.
t_wrapped_key() {
    local mode k half
    for mode in leak-buzz leak-container; do
        for k in "$HEXKEY" "$NSECVEC"; do
            leaky "$k" "${k:0:20}"$'\n'"${k:20}" "$mode" "newline-split $k ($mode)"
            leaky "$k" "${k:0:20}"$'\t'"${k:20}" "$mode" "tab-split $k ($mode)"
            leaky "$k" "${k:0:12}"$'\n\t \n'"${k:12}" "$mode" "newline+tab-split $k ($mode)"
            leaky "$k" "${k:0:10}"$'\033[1m'"${k:10}" "$mode" "ESC-split $k ($mode)"
        done
        leaky "$NSECVEC" "${NSECHEX:0:30}"$'\n'"${NSECHEX:30}" "$mode" "newline-split hex of the nsec ($mode)"
        leaky "$NSECVEC" "$(printf '%s' "$NSECHEX" | tr a-f A-F | cut -c1-30)"$'\t'"$(printf '%s' "$NSECHEX" | tr a-f A-F | cut -c31-)" "$mode" "tab-split upper hex of the nsec ($mode)"
    done
}
# The key file cannot be signed with, but it is still read to redact tool output.
t_redact_unloadable() {
    local k mode
    for k in "$HEXKEY" "$NSECVEC"; do
        newcase "$k"; chmod 644 "$C/relay/owner-key.txt"      # mode 0644: loadable for redaction
        printf leak-container > "$C/state/mode"
        [[ $k != "$NSECVEC" ]] || printf '%s' "$NSECHEX" > "$C/state/leak_value"
        run -- containment-lab "$PK"
        expect_eq "$rc" 2 "0644 key, relay container prints the key ($k)"
        KEYHEX=""; [[ $k != "$NSECVEC" ]] || KEYHEX=$NSECHEX
        no_forms out err setup.log stub.log
        KEYHEX=""
        expect_eq "$(mutating)" "" "mutating calls with a 0644 key and a failing relay container"
        for mode in symlink directory; do
            newcase "$k"; printf leak-container > "$C/state/mode"
            if [[ $mode == symlink ]]; then
                mv "$C/relay/owner-key.txt" "$C/real-key"; ln -s "$C/real-key" "$C/relay/owner-key.txt"
            else
                rm "$C/relay/owner-key.txt"; mkdir "$C/relay/owner-key.txt"
            fi
            run -- containment-lab "$PK"
            expect_eq "$rc" 2 "$mode key, relay container prints the key ($k)"
            expect_not_in "$k" "$C/err"; expect_not_in "$k" "$C/setup.log"; expect_not_in "$k" "$C/out"
            [[ ! -e $C/stub.log ]] || fail "$mode key: a tool ran although its output could not be checked"
            expect_in "No tool was run" "$C/err"
            expect_in "buzz channels create --name containment-lab" "$C/err"
        done
    done
}
# A redaction failure is a failure of the run: nothing is parsed, nothing is changed.
t_fail_closed_stops() {
    newcase; printf '%s\n' "$PK" > "$C/state/relay_members"      # normal output, no leak anywhere
    seed_room "$UUID"; seed_agent "$UUID"; : > "$C/state/sed_fail"
    run SHIM=1 -- containment-lab "$PK"
    expect_eq "$rc" 2 "failing redactor with normal output"
    expect_eq "$(mutating)" "" "mutating calls after a redaction failure"
    expect_not_in "$UUID" "$C/out"
    expect_in "could not be checked" "$C/err"
    newcase; : > "$C/state/sed_fail"                              # a fresh case: nothing may be created
    run SHIM=1 -- containment-lab "$PK"
    expect_eq "$rc" 2 "failing redactor on a fresh case"
    expect_eq "$(mutating)" "" "mutating calls on a fresh case after a redaction failure"
    expect_eq "$(calls | wc -l | tr -d ' ')" 1 "calls made after the first redaction failure"
    [[ ! -e $C/priv/agents/openclaw/agent.conf ]] || fail "agent.conf written after a redaction failure"
}
# A call that SUCCEEDS but whose output carries a wrapped key: withheld, and the run stops.
t_withheld_success() {
    local k
    for k in "$HEXKEY" "$NSECVEC"; do
        newcase "$k"; printf '%s\n' "$PK" > "$C/state/relay_members"
        printf leak-ok > "$C/state/mode"
        printf '%s' "${k:0:20}"$'\n'"${k:20}" > "$C/state/leak_value"
        run -- containment-lab "$PK"
        expect_eq "$rc" 2 "successful call with a wrapped key in its output ($k)"
        expect_eq "$(mutating)" "" "mutating calls after a successful call whose output was withheld"
        local half f
        for half in "${k:0:8}" "${k: -8}"; do for f in out err setup.log stub.log; do expect_not_in "$half" "$C/$f"; done; done
        [[ ! -e $C/priv/agents/openclaw/agent.conf ]] || fail "agent.conf written after withheld output"
    done
}
# An active recorded room plus an archived room of the same name is fine: nothing adopted or created.
t_active_and_archived() {
    newcase; printf '%s\n' "$PK" > "$C/state/relay_members"
    seed_room "$UUID"; seed_agent "$UUID"; printf '%s' "$OTHER_UUID" > "$C/state/extra_archived"
    run -- containment-lab "$PK"
    expect_eq "$rc" 0 "active recorded room plus an archived one"
    expect_eq "$(cat "$C/out")" "$UUID" "stdout"
    expect_eq "$(mutating)" "buzz channels add-member --channel $UUID --pubkey $PK --role bot" "calls with an active and an archived room"
}

# A key file that is not exactly the key: whitespace, CRLF, blank lines. Whatever can be
# normalised to a key is redacted from tool output; whatever cannot stops the run before any tool.
shape_ok() { # KEY LABEL CONTENT: normalises to the key, but cannot sign
    local f
    newcase "$1"; printf '%s' "$3" > "$C/relay/owner-key.txt"
    printf leak-container > "$C/state/mode"
    [[ $1 != "$NSECVEC" ]] || printf '%s' "$NSECHEX" > "$C/state/leak_value"
    run -- containment-lab "$PK"
    expect_eq "$rc" 2 "$2: status"
    for f in out err setup.log stub.log; do
        expect_not_in "$1" "$C/$f"
        [[ $1 != "$NSECVEC" ]] || expect_not_in "$NSECHEX" "$C/$f"
    done
    expect_eq "$(mutating)" "" "$2: mutating calls"
    newcase "$1"; printf '%s' "$3" > "$C/relay/owner-key.txt"      # same file, tools behaving
    run -- containment-lab "$PK"
    expect_eq "$rc" 2 "$2: status without a leak"
    expect_in "buzz channels create --name containment-lab" "$C/err"
    expect_in "still done automatically" "$C/err"
    expect_eq "$(calls | grep -c '^buzz' || true)" 0 "$2: buzz calls with a key that cannot sign"
    expect_not_in "$1" "$C/err"
}
shape_bad() { # LABEL CONTENT: exists but is no key at all
    local f
    newcase; printf '%s' "$2" > "$C/relay/owner-key.txt"
    printf leak-container > "$C/state/mode"
    run -- containment-lab "$PK"
    expect_eq "$rc" 2 "$1: status"
    for f in out err setup.log; do expect_not_in "$HEXKEY" "$C/$f"; done
    [[ ! -e $C/stub.log ]] || fail "$1: a tool ran although the key file could not be loaded for redaction"
    expect_in "No tool was run" "$C/err"
    expect_in "buzz channels create --name containment-lab" "$C/err"
}
t_key_file_shapes() {
    local k
    for k in "$HEXKEY" "$NSECVEC"; do
        shape_ok "$k" "blank first line ($k)" $'\n'"$k"$'\n'
        shape_ok "$k" "CRLF ($k)" "$k"$'\r\n'
        shape_ok "$k" "trailing space ($k)" "$k "$'\n'
        shape_ok "$k" "leading tab ($k)" $'\t'"$k"$'\n'
        shape_ok "$k" "indented, no newline ($k)" "  $k"
    done
    shape_bad "empty file" ""
    shape_bad "only whitespace" $'\n \r\n'
    shape_bad "garbage" $'garbage\n'
    shape_bad "key plus a second line" "$HEXKEY"$'\nnotes\n'
    shape_bad "key one character short" "${HEXKEY%?}"$'\n'
    shape_bad "truncated nsec" "${NSECVEC%?????}"$'\n'
}
t_unsearchable_parent() {
    local f
    newcase; printf leak-container > "$C/state/mode"
    chmod 000 "$C/relay"
    run -- containment-lab "$PK"
    chmod 700 "$C/relay"
    expect_eq "$rc" 2 "unsearchable key directory"
    for f in out err setup.log; do expect_not_in "$HEXKEY" "$C/$f"; done
    [[ ! -e $C/stub.log ]] || fail "a tool ran although the key file's existence could not be determined"
    expect_in "No tool was run" "$C/err"
    # genuinely absent (the whole directory is missing) is still the ordinary missing-key case
    newcase; rm -rf "$C/relay"
    run -- containment-lab "$PK"
    expect_eq "$rc" 2 "key directory absent"
    expect_in "does not exist" "$C/err"
    expect_in "still done automatically" "$C/err"
}
# Splits that need more than whitespace or control stripping: an ESC[ that eats a key
# character in display cleaning, and a printable separator.
t_alnum_split() {
    local mode k
    for mode in leak-buzz leak-container; do
        for k in "$HEXKEY" "$NSECVEC"; do
            leaky "$k" "${k:0:10}"$'\033['"${k:10}" "$mode" "ESC[ inside the key ($k, $mode)"
            leaky "$k" "${k:0:20}:${k:20}" "$mode" "colon-split ($k, $mode)"
            leaky "$k" "${k:0:16} - ${k:16:16} - ${k:32}" "$mode" "chunked with dashes ($k, $mode)"
        done
        leaky "$NSECVEC" "${NSECHEX:0:30}:${NSECHEX:30}" "$mode" "colon-split hex of the nsec ($mode)"
    done
}
# Ordinary valid output, and ids that merely resemble the key, must not trip the checks.
# (A 64-hex value sharing 24 or more characters with the key can only come from the key and
# is withheld: t_window_rule. These share 23 at most.)
t_no_false_positive() {
    local k other near nearhex mode i
    for mode in leak-ok; do
        for k in "$HEXKEY" "$NSECVEC" "$UPPER_NSEC"; do
            newcase "$k"
            for i in 1 2 3; do printf '%064x\n' $((i * 7919)) >> "$C/state/relay_members"; done   # other relay members
            other=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
            near=$(share "$HEXKEY" 0 23)       # the hex key's first 23 characters, then unrelated
            nearhex=$(share "$NSECHEX" 0 23)   # the same for the hex form of the nsec
            printf '%s' "$mode" > "$C/state/mode"
            printf '%s' "{\"event_id\":\"$other\",\"id\":\"$near\",\"uuid\":\"$UUID\",\"near_hex_of_nsec\":\"$nearhex\",\"ref\":\"$UNRELATED\"}" > "$C/state/leak_value"
            run -- containment-lab "$PK"
            expect_eq "$rc" 0 "valid output with look-alike ids ($k)"
            expect_eq "$(cat "$C/out")" "$UUID" "stdout with look-alike ids"
            rm -f "$C/stub.log"
            run -- containment-lab "$PK"
            expect_eq "$rc" 0 "rerun with look-alike ids ($k)"
            expect_eq "$(mutating)" "" "mutating calls on a rerun with look-alike ids"
        done
    done
}

# ---- round-4 cases: the windowed check (ADMIT_WINDOW = 24 consecutive key characters) ----
# share FORM OFFSET LENGTH: a 64-hex id holding exactly LENGTH characters of FORM from OFFSET,
# the rest taken from UNRELATED (its first character changed if it would extend the run).
share() {
    local s=${1:$2:$3} rest=${UNRELATED:$3}
    if [[ ${rest:0:1} == "${1:$(($2 + $3)):1}" ]]; then
        if [[ ${rest:0:1} == 0 ]]; then rest=1${rest:1}; else rest=0${rest:1}; fi
    fi
    printf '%s' "$s$rest"
}
# redact_each KEY TEXT...: admit_redact (with the case's key file, and KEY as the key given by
# admit_buzz) on each TEXT; one line each: "withheld", "same" (byte for byte) or "changed".
redact_each() {
    /usr/bin/env -i HOME="$C/home" HIVEYARD_RELAY_STATE="$C/relay" PATH=/usr/bin:/bin LANG=en_US.UTF-8 ROOT="$root" \
        /bin/bash -c '
            set -euo pipefail
            . "$ROOT/agents/admit.sh"
            k=$1; shift
            for t in "$@"; do
                rc=0; out=$(admit_redact "$t" "$k") || rc=$?
                if [[ $rc != 0 && $out == "$ADMIT_WITHHELD" ]]; then echo withheld
                elif [[ $rc != 0 ]]; then echo "withheld, but printed more than the fixed message"
                elif [[ $out == "$t" ]]; then echo same
                else echo changed; fi
            done' _ "$@" < /dev/null
}
# repeat N WORD: N lines of WORD
repeat() { local i; for (( i = 0; i < $1; i++ )); do echo "$2"; done; }

# The ruled window: 24 consecutive characters of any key form, in any letter case and whatever
# surrounds them, are withheld; 23 are not; an unrelated 64-hex id passes unchanged. Two
# renderings need one copy each: SGR-coloured groups of 16 (only the cleaned copy holds a
# window: the raw copy has the SGR digits between the groups) and ESC[ before three key
# characters (display cleaning eats them, so only the raw copy holds a window).
t_window_rule() {
    local E=$'\033' k=$HEXKEY h=$NSECHEX n=$NSECVEC upper groups eaten
    newcase "$HEXKEY"
    upper=$(share "$HEXKEY" 20 24 | tr a-f A-F)
    groups="${E}[31m${k:0:16}${E}[0m${E}[32m${k:16:16}${E}[0m${E}[31m${k:32:16}${E}[0m${E}[32m${k:48}${E}[0m"
    eaten="${k:0:12}${E}[${k:12:18}${E}[${k:30:18}${E}[${k:48}"
    expect_eq "$(redact_each "$HEXKEY" \
        "$(share "$k" 0 24) is unrelated" "$(share "$k" 17 24) is unrelated" "$(share "$k" 40 24) is unrelated" \
        "$upper is unrelated" "id ${k:0:63} is unrelated" "id ${k:1} is unrelated" \
        "colours: $groups" "eaten: $eaten" \
        "$(share "$k" 0 23) is unrelated" "$(share "$k" 17 23) is unrelated" "$(share "$k" 41 23) is unrelated" \
        "{\"event_id\":\"$UNRELATED\"}")" \
        "$(repeat 8 withheld; repeat 4 same)" "24 vs 23 shared characters of the hex key"
    newcase "$NSECVEC"
    groups="${E}[31m${n:0:16}${E}[0m${E}[32m${n:16:16}${E}[0m${E}[31m${n:32:16}${E}[0m${E}[32m${n:48}${E}[0m"
    eaten="${h:0:12}${E}[${h:12:18}${E}[${h:30:18}${E}[${h:48}"
    expect_eq "$(redact_each "$NSECVEC" \
        "$(share "$h" 0 24) is unrelated" "$(share "$h" 40 24) is unrelated" \
        "$(share "$n" 5 24) is unrelated" "$(share "$n" 39 24) is unrelated" \
        "colours: $groups" "eaten: $eaten" \
        "$(share "$h" 0 23) is unrelated" "$(share "$h" 41 23) is unrelated" \
        "$(share "$n" 5 23) is unrelated" "$(share "$n" 40 23) is unrelated" \
        "{\"event_id\":\"$UNRELATED\"}")" \
        "$(repeat 6 withheld; repeat 5 same)" "24 vs 23 shared characters of the nsec and its hex form"
}

# Every recorded fixture passes through redaction byte for byte, for each kind of owner key.
t_fixtures_unchanged() {
    local k f n=0
    local -a texts=()
    for f in "$root"/agents/test/fixtures/*; do texts+=("$(cat "$f")"); n=$((n + 1)); done
    for k in "$HEXKEY" "$NSECVEC" "$UPPER_NSEC"; do
        newcase "$k"
        expect_eq "$(redact_each "$k" "${texts[@]}")" "$(repeat "$n" same)" "recorded fixtures through redaction ($k)"
    done
}

# The truncated SGR (ESC[1, no final byte) inside the key, through each stub: display cleaning
# takes the next key character as the sequence's final byte, so the display holds 63 of the 64
# characters. Nothing of the key may show, not even 12 characters of it, and the run stops.
frag_free() { # FILE...: no 12-character fragment of $KEY, in either case, in any of them
    local i f
    local -a frags=()
    for (( i = 0; i + 12 <= ${#KEY}; i++ )); do frags+=("${KEY:i:12}"); done
    for f in "$@"; do
        [[ -e $C/$f ]] || continue
        if tr '\0' ' ' < "$C/$f" | grep -qiF -f <(printf '%s\n' "${frags[@]}"); then
            fail "a 12-character fragment of the key is in $C/$f"
        fi
    done
}
t_truncated_sgr() {
    local mode
    for mode in leak-container leak-buzz; do
        newcase "$HEXKEY"; printf '%s\n' "$PK" > "$C/state/relay_members"
        [[ $mode != leak-container ]] || : > "$C/state/relay_members"
        printf '%s' "$mode" > "$C/state/mode"
        printf '%s' "${HEXKEY:0:20}"$'\033[1'"${HEXKEY:20}" > "$C/state/leak_value"
        run -- containment-lab "$PK"
        expect_eq "$rc" 2 "ESC[1 inside the key ($mode)"
        frag_free out err setup.log stub.log
        expect_eq "$(mutating)" "" "mutating calls after ESC[1 inside the key ($mode)"
        expect_in "could not be checked for the owner key" "$C/err"
        no_key_anywhere
    done
}

# The sweep, at function level (no admission run per case): for each printed form of each owner
# key, at EVERY position and for each mutation kind, admit_scan (the check inside admit_redact,
# with the forms admit_key_forms makes from the key file and the given key) must withhold the
# text, or leave no 24-character window of any key form in it or in its display. One worker per
# form, in parallel; each also checks admit_redact itself at one position per kind.
cat > "$tmp/sweep.sh" <<'SWEEP'
set -euo pipefail
. "$ROOT/agents/admit.sh"
E=$'\033'
forms=() folds=()
mkforms() { local LC_ALL=C; admit_key_forms "$K"; }   # as admit_redact does
scan() { local LC_ALL=C; admit_scan "$1"; }
mkforms || { echo "FAIL: $LABEL: admit_key_forms failed"; exit 1; }
have=0; for f in "${forms[@]}"; do [[ $f != "$F" ]] || have=1; done
[[ $have == 1 ]] || { echo "FAIL: $LABEL: the key forms do not include the swept form"; exit 1; }
# Independent of admit.sh's own reduction: does TEXT, or its display, hold 24 consecutive
# characters of a form in W (lower case, space-separated), ignoring case and other characters?
shows_window() {
    local a c w i
    a=$(printf '%s' "$1" | LC_ALL=C tr -cd '0-9A-Za-z' | LC_ALL=C tr A-Z a-z)
    c=$(narrate_clean "$1" | LC_ALL=C tr -cd '0-9A-Za-z' | LC_ALL=C tr A-Z a-z)
    for w in $W; do
        for (( i = 0; i + 24 <= ${#w}; i++ )); do
            if [[ $a == *"${w:i:24}"* || $c == *"${w:i:24}"* ]]; then return 0; fi
        done
    done
    return 1
}
n=0 withheld=0 bad=0 half=$(( ${#F} / 2 ))
for kind in sgr1m sgr31m sgr1 osc colon space newline tab text delete replace; do
    for (( p = 0; p < ${#F}; p++ )); do
        case $kind in delete|replace) ;; *) [[ $p -ge 1 ]] || continue ;; esac
        a=${F:0:p}; b=${F:p}
        case $kind in
            sgr1m)   m="$a${E}[1m$b" ;;
            sgr31m)  m="$a${E}[31m$b" ;;
            sgr1)    m="$a${E}[1$b" ;;                         # truncated SGR: eats key characters
            osc)     m="$a${E}]z${b:0:1}"$'\a'"${b:1}" ;;      # an OSC that swallows the key character at p
            colon)   m="$a:$b" ;;
            space)   m="$a $b" ;;
            newline) m="$a"$'\n'"$b" ;;
            tab)     m="$a"$'\t'"$b" ;;
            text)    m="$a (cont.) $b" ;;                      # two parts with words between
            delete)  m="$a${b:1}" ;;                           # printed one character short
            replace) m="$a?${b:1}" ;;
        esac
        t="relay refused request signed with $m (denied)"
        n=$((n + 1)); rc=0; out=$(scan "$t") || rc=$?
        if [[ $rc != 0 ]]; then
            withheld=$((withheld + 1))
            [[ $out == "$ADMIT_WITHHELD" ]] || { echo "FAIL: $LABEL $kind at $p: withheld, but printed more than the fixed message"; bad=1; }
        elif shows_window "$out"; then
            echo "FAIL: $LABEL $kind at $p: passed although 24 consecutive key characters remain"; bad=1
        fi
        if [[ $p == "$half" ]]; then   # the full entry point decides the same way
            rc2=0; out=$(admit_redact "$t" "$K") || rc2=$?
            [[ $rc2 == "$rc" ]] || { echo "FAIL: $LABEL $kind at $p: admit_redact status $rc2, admit_scan $rc"; bad=1; }
        fi
    done
done
echo "cases=$n withheld=$withheld"
exit "$bad"
SWEEP
sweep_one() { # CASEDIR OWNER_KEY FORM LABEL LOWER_FORMS: start a worker; output in CASEDIR/sweep.LABEL
    /usr/bin/env -i HOME="$1/home" HIVEYARD_RELAY_STATE="$1/relay" PATH=/usr/bin:/bin LANG=en_US.UTF-8 \
        ROOT="$root" K="$2" F="$3" LABEL="$4" W="$5" \
        /bin/bash "$tmp/sweep.sh" > "$1/sweep.$4" 2>&1 < /dev/null &
    pids+=" $!"
}
t_sweep() {
    local hexdir nsecdir pids="" pid st=0 f n total=0
    newcase "$HEXKEY"; hexdir=$C
    newcase "$NSECVEC"; nsecdir=$C
    # (labels differ in more than case: the file system may ignore case)
    sweep_one "$hexdir" "$HEXKEY" "$HEXKEY" hex-lower "$HEXKEY"
    sweep_one "$hexdir" "$HEXKEY" "$(printf '%s' "$HEXKEY" | tr a-f A-F)" hex-upper "$HEXKEY"
    sweep_one "$nsecdir" "$NSECVEC" "$NSECVEC" nsec-lower "$NSECVEC $NSECHEX"
    sweep_one "$nsecdir" "$NSECVEC" "$UPPER_NSEC" nsec-upper "$NSECVEC $NSECHEX"
    sweep_one "$nsecdir" "$NSECVEC" "$NSECHEX" nsechex-lower "$NSECVEC $NSECHEX"
    sweep_one "$nsecdir" "$NSECVEC" "$(printf '%s' "$NSECHEX" | tr a-f A-F)" nsechex-upper "$NSECVEC $NSECHEX"
    for pid in $pids; do wait "$pid" || st=1; done
    for f in "$hexdir"/sweep.* "$nsecdir"/sweep.*; do
        if grep -q '^FAIL' "$f"; then grep '^FAIL' "$f" | head -5 >&2; st=1; fi
        n=$(sed -n 's/^cases=\([0-9]*\) .*/\1/p' "$f"); total=$((total + ${n:-0}))
    done
    [[ $st == 0 ]] || fail "the sweep found mutated keys that were not withheld (first failures above)"
    expect_eq "$total" 4148 "sweep cases (6 forms, every position, 11 mutation kinds)"
}

NEW_TESTS="t_shim_selfcheck t_xtrace t_allexport t_split_key t_hex_of_nsec t_upper_nsec t_invalid_byte t_recorded_fallback t_archived t_fail_closed t_wrapped_key t_redact_unloadable t_fail_closed_stops t_withheld_success t_active_and_archived t_key_file_shapes t_unsearchable_parent t_alnum_split t_no_false_positive t_window_rule t_fixtures_unchanged t_truncated_sgr t_sweep"
if [[ -n ${1-} ]]; then "$1"; echo "$1: ok"; exit 0; fi

# ---- 1. a fresh admission: three narrated steps, calls in order ---------------------------
newcase
run -- containment-lab "$PK"
expect_eq "$rc" 0 "fresh admission status"
expect_eq "$(cat "$C/out")" "$UUID" "stdout is the room UUID and nothing else"
expect_eq "$(calls)" "container exec hiveyard-buzz-relay buzz-admin list-members
container exec hiveyard-buzz-relay buzz-admin add-member --pubkey $PK
buzz channels search --query containment-lab --exact --include-archived
buzz channels create --name containment-lab --type stream --visibility private
buzz channels members --channel $UUID
buzz channels add-member --channel $UUID --pubkey $PK --role bot" "fresh call sequence"
expect_eq "$(grep -c '^container' <(tr '\0' ' ' < "$C/stub.log"))" 2 "container records"
! tr '\0' ' ' < "$C/stub.log" | grep '^container' | grep -v '| key=unset$' || fail "the container stub saw the owner key in its environment"
tr '\0' ' ' < "$C/stub.log" | grep '^buzz' | grep -qv '| key=set url=https://localhost:8443$' && fail "a buzz call lacked the key or the relay URL"
expect_eq "$(grep -c '^buzz' <(tr '\0' ' ' < "$C/stub.log"))" 4 "buzz records"
. "$root/agents/lib/conf.sh"
expect_eq "$(HIVEYARD_PRIVATE_DIR=$C/priv HOME=$C/home conf_read openclaw room_uuid)" "$UUID" "room_uuid stored for the default agent"
expect_in "[1/3]" "$C/err"; expect_in "[2/3]" "$C/err"; expect_in "[3/3]" "$C/err"
expect_in "uses: grant: relay membership for $PK" "$C/err"
expect_in "uses: secret: owner key (file path only), signs: buzz channels search" "$C/err"
expect_in "uses: secret: owner key (file path only), signs: buzz channels members --channel $UUID, then buzz channels add-member --channel $UUID --pubkey $PK --role bot" "$C/err"
expect_in "uses: secret: owner key at $C/relay/owner-key.txt" "$C/err"
# the public key is shown before anything is signed
pkline=$(grep -n -F "$PK" "$C/err" | head -1 | cut -d: -f1)
step2=$(grep -n -F "[2/3]" "$C/err" | head -1 | cut -d: -f1)
[[ $pkline -lt $step2 ]] || fail "the bot public key is not printed before the first signed step"
expect_eq "$(mode "$C/setup.log")" 600 "log mode"
expect_in "[3/3]" "$C/setup.log"
no_key_anywhere
for f in out err setup.log stub.log envlist exportlist; do expect_not_in "$KEY" "$C/$f"; done
[[ ! -e $C/keyvar ]] || fail "_admit_key survived admit_bot"
! grep -q '^BUZZ_PRIVATE_KEY=' "$C/envlist" || fail "BUZZ_PRIVATE_KEY is in the environment after admit_bot"
! grep -q BUZZ_PRIVATE_KEY "$C/exportlist" || fail "BUZZ_PRIVATE_KEY is exported after admit_bot"
fresh=$C

# ---- 2. a second run makes no mutating call ------------------------------------------------
rm -f "$fresh/stub.log"
C=$fresh
run -- containment-lab "$PK"
expect_eq "$rc" 0 "rerun status"
expect_eq "$(cat "$C/out")" "$UUID" "rerun stdout"
expect_eq "$(mutating)" "" "mutating calls on a rerun"
expect_in "already a relay member" "$C/err"
expect_in "already exists and matches agent.conf" "$C/err"
expect_in "already a member of 'containment-lab' with role bot" "$C/err"

# ---- 3. interruptions are resumable --------------------------------------------------------
newcase  # membership done, nothing else
printf '%s\n' "$PK" > "$C/state/relay_members"
run -- containment-lab "$PK"
expect_eq "$rc" 0 "resume after membership"
expect_eq "$(mutating)" "buzz channels create --name containment-lab --type stream --visibility private
buzz channels add-member --channel $UUID --pubkey $PK --role bot" "calls after an interruption following step 1"

newcase  # membership and room done, bot not yet added
printf '%s\n' "$PK" > "$C/state/relay_members"
seed_room "$UUID"; seed_agent "$UUID"
run -- containment-lab "$PK"
expect_eq "$rc" 0 "resume after the room"
expect_eq "$(mutating)" "buzz channels add-member --channel $UUID --pubkey $PK --role bot" "calls after an interruption following step 2"

# ---- 4. a room that this agent did not record is never adopted ----------------------------
newcase
printf '%s\n' "$PK" > "$C/state/relay_members"
seed_room "$OTHER_UUID"   # created by someone else; agent.conf has no room_uuid
run -- containment-lab "$PK"
expect_eq "$rc" 3 "a room created by someone else"
expect_eq "$(mutating)" "" "mutating calls when the room is someone else's"
expect_in "does not record it" "$C/err"
expect_eq "$(cat "$C/out")" "" "stdout on refusal"
newcase  # agent.conf records a different UUID
printf '%s\n' "$PK" > "$C/state/relay_members"
seed_room "$OTHER_UUID"; seed_agent "$UUID"
run -- containment-lab "$PK"
expect_eq "$rc" 3 "a room whose UUID differs from agent.conf"
expect_eq "$(mutating)" "" "mutating calls when the UUID differs"

# the bot listed with another role is not changed
newcase
printf '%s\n' "$PK" > "$C/state/relay_members"
seed_room "$UUID"; seed_agent "$UUID"; printf '%s' "$PK" > "$C/state/bot_pubkey"; printf member > "$C/state/bot_role"
run -- containment-lab "$PK"
expect_eq "$rc" 3 "the bot listed as member"
expect_eq "$(mutating)" "" "mutating calls when the bot has another role"

# ---- 5. an unusable owner key: exit 2, manual commands, nothing prompted -------------------
check_manual() {
    expect_eq "$rc" 2 "$1 status"
    expect_eq "$(cat "$C/out")" "" "$1 stdout"
    expect_in "BUZZ_PRIVATE_KEY=<owner key> BUZZ_RELAY_URL=https://localhost:8443 buzz channels create --name containment-lab --type stream --visibility private" "$C/err"
    expect_in "buzz channels add-member --channel <room uuid> --pubkey $PK --role bot" "$C/err"
    expect_in "still done automatically" "$C/err"
    expect_eq "$(calls | grep -c '^buzz' || true)" 0 "$1: buzz calls"
    expect_in "buzz-admin add-member --pubkey $PK" <(calls)
    check_manual_text
    expect_not_in "$RELAY_CMD" "$C/manual"   # this run made the bot a relay member already
    expect_not_in "$KEY" "$C/err"
    expect_not_in "$KEY" "$C/setup.log"
}
# A key file that cannot even be read for redaction: no tool runs, the manual commands are printed,
# the relay membership command among them (the closed relay refuses the bot without it).
check_nothing_run() {
    expect_eq "$rc" 2 "$1 status"
    expect_eq "$(cat "$C/out")" "" "$1 stdout"
    expect_in "buzz channels create --name containment-lab --type stream --visibility private" "$C/err"
    expect_in "buzz channels add-member --channel <room uuid> --pubkey $PK --role bot" "$C/err"
    expect_in "No tool was run" "$C/err"
    [[ ! -e $C/stub.log ]] || fail "$1: a tool ran"
    check_manual_text
    expect_in "ask   setup       $RELAY_CMD" "$C/manual"
    [[ $(grep -nF -- "$RELAY_CMD" "$C/manual" | head -n 1 | cut -d: -f1) -lt $(grep -nF -- "buzz channels create" "$C/manual" | head -n 1 | cut -d: -f1) ]] ||
        fail "$1: the relay membership command is not listed first"
    expect_not_in "$KEY" "$C/err"
    expect_not_in "$KEY" "$C/setup.log"
}
newcase; chmod 644 "$C/relay/owner-key.txt"
run -- containment-lab "$PK"; check_manual "mode 0644"; expect_in "mode 644" "$C/err"
newcase; chmod 640 "$C/relay/owner-key.txt"
run -- containment-lab "$PK"; check_manual "mode 0640"
newcase; rm "$C/relay/owner-key.txt"
run -- containment-lab "$PK"; check_manual "missing key"; expect_in "does not exist" "$C/err"
newcase; mv "$C/relay/owner-key.txt" "$C/real-key"; ln -s "$C/real-key" "$C/relay/owner-key.txt"
run -- containment-lab "$PK"; check_nothing_run "symlinked key"; expect_in "symbolic link" "$C/err"
newcase; rm "$C/relay/owner-key.txt"; mkdir "$C/relay/owner-key.txt"
run -- containment-lab "$PK"; check_nothing_run "directory as key"
# no interactive fallback in the code
! grep -nE 'read +-[a-zA-Z]*[ps]|/dev/tty|\bselect +[a-z]' "$root/agents/admit.sh" || fail "admit.sh may prompt"

# ---- 6. the key never leaks, even when the tools print it ----------------------------------
leak_case() { # KEY MODE
    newcase "$1"; printf '%s\n' "$PK" > "$C/state/relay_members"; printf '%s' "$2" > "$C/state/mode"
    [[ $2 != leak-container ]] || : > "$C/state/relay_members"
    run -- containment-lab "$PK"
    expect_eq "$rc" 2 "leaking $2 with $1"
    expect_in "[redacted]" "$C/err"
    expect_in "[redacted]" "$C/setup.log"
    for f in out err setup.log stub.log envlist exportlist; do expect_not_in "$KEY" "$C/$f"; done
    ! grep -q $'\033' "$C/err" || fail "an escape sequence reached the terminal"
    no_key_anywhere
}
for k in "$HEXKEY" "$NSECKEY" "$TOKENKEY"; do leak_case "$k" leak-buzz; leak_case "$k" leak-container; done

# the stub really checks the key it is given
newcase; printf '%s' "something-else" > "$C/state/expect_key"
run -- containment-lab "$PK"
expect_eq "$rc" 2 "wrong key rejected by the stub"
expect_in "key rejected" "$C/err"

# ---- 7. the key is never on an argument list, exported, or traced --------------------------
src=$root/agents/admit.sh
! grep -nE '(^|[^a-z_])export([^a-z_]|$)|declare +-[a-zA-Z]*x|typeset +-[a-zA-Z]*x|(^|[;&| ])set +-[a-zA-Z]*x|xtrace|(^|[;&| ])env +[A-Za-z_]+=' "$src" || fail "admit.sh exports, traces or uses env VAR="
! grep -nE 'BUZZ_PRIVATE_KEY=' "$src" | grep -vE '^[0-9]+:[[:space:]]*(#|raw=\$\(BUZZ_PRIVATE_KEY="\$_admit_key" BUZZ_RELAY_URL="\$ADMIT_RELAY_URL" "\$ADMIT_BUZZ_BIN" "\$@")|narrate_result ask|[[:space:]]*local uuid=\$3 base="BUZZ_PRIVATE_KEY=<owner key> ' || fail "BUZZ_PRIVATE_KEY is assigned somewhere other than the single buzz call"
grep -qE '^[[:space:]]*set \+xa$' "$src" || fail "admit_bot does not switch off xtrace and allexport on entry"
[[ -x $root/agents/test/stubs/buzz && -x $root/agents/test/stubs/container ]] || fail "stubs are not executable"

# ---- 8. input validation and the protected room -------------------------------------------
newcase
run -- project-smoke "$PK"
expect_eq "$rc" 3 "project-smoke"
expect_in "project-smoke" "$C/err"
[[ ! -e $C/stub.log ]] || fail "project-smoke reached a tool"
for bad in Bad_Room a "x y" "-lab" "$(printf 'a%.0s' $(seq 1 42))"; do
    run -- "$bad" "$PK"; expect_eq "$rc" 2 "room '$bad'"
    [[ ! -e $C/stub.log ]] || fail "room '$bad' reached a tool"
done
for bad in "${PK%?}" "${PK}c" "$(printf '%s' "$PK" | tr a-f A-F)" "$NSECKEY" ""; do
    run -- containment-lab "$bad"; expect_eq "$rc" 2 "pubkey '$bad'"
    [[ -z $bad ]] || expect_not_in "$bad" "$C/err"
    [[ ! -e $C/stub.log ]] || fail "a bad pubkey reached a tool"
done
run -- containment-lab "$PK" "Bad_Agent"; expect_eq "$rc" 2 "bad agent name"
[[ ! -e $C/stub.log ]] || fail "a bad agent name reached a tool"
BUZZ_BIN_OVERRIDE="$C/no-such-buzz" run -- containment-lab "$PK"
expect_eq "$rc" 2 "missing buzz binary"; expect_in "not executable" "$C/err"

# ---- 9. agent name, step total, quiet mode -------------------------------------------------
newcase
run -- containment-lab "$PK" lab2
expect_eq "$rc" 0 "named agent"
expect_eq "$(HIVEYARD_PRIVATE_DIR=$C/priv HOME=$C/home conf_read lab2 room_uuid)" "$UUID" "room_uuid stored for lab2"
[[ ! -e $C/priv/agents/openclaw ]] || fail "the default agent was written for a named one"
newcase
run TOTAL=7 -- containment-lab "$PK"
expect_in "[1/7]" "$C/err"; expect_in "[3/7]" "$C/err"
newcase
run QUIET=1 -- containment-lab "$PK"
expect_in "uses: grant: relay membership for $PK" "$C/err"
expect_in "uses: secret: owner key (file path only), signs:" "$C/err"
expect_not_in "why:" "$C/err"
expect_in "why:" "$C/setup.log"

# ---- 10. the stubs themselves reject what the real CLIs would -----------------------------
export STUB_LOG=$tmp/stubcheck.log STUB_STATE=$C/state
stub_rejects() { # CMD ARGS...: must exit non-zero
    local cmd=$1; shift
    if env BUZZ_PRIVATE_KEY=$HEXKEY BUZZ_RELAY_URL=https://localhost:8443 "$root/agents/test/stubs/$cmd" "$@" >/dev/null 2>&1; then
        fail "$cmd $* was accepted"
    fi
}
stub_rejects buzz channels delete --channel $UUID
stub_rejects buzz channels search --query x --regex
stub_rejects buzz channels create --name x --type stream
stub_rejects buzz channels add-member --channel $UUID --pubkey $PK --role admin
stub_rejects buzz whoami
stub_rejects container ps
stub_rejects container exec hiveyard-buzz-relay buzz-admin remove-member --pubkey $PK
stub_rejects container exec other-container buzz-admin list-members
! env -u BUZZ_PRIVATE_KEY BUZZ_RELAY_URL=https://localhost:8443 "$root/agents/test/stubs/buzz" channels members --channel $UUID >/dev/null 2>&1 || fail "stub ran without BUZZ_PRIVATE_KEY"
! env -u BUZZ_RELAY_URL BUZZ_PRIVATE_KEY=$HEXKEY "$root/agents/test/stubs/buzz" channels members --channel $UUID >/dev/null 2>&1 || fail "stub ran without BUZZ_RELAY_URL"
unset STUB_LOG STUB_STATE

for t in $NEW_TESTS; do "$t"; done

echo "test_admit.sh: all checks passed"
