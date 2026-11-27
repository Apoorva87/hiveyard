#!/bin/bash
# Admit a contained agent's bot identity to the closed Hiveyard relay, narrating
# every privileged step. SECURITY-CRITICAL: this uses the relay owner's private
# key and an administrative grant. Rules this file keeps:
#   - the owner key is read from its file only at the moment a `buzz` call needs
#     it, handed to that single process as a command-prefix assignment, and
#     unset straight afterwards; it is never exported, never on an argument
#     list, never written to a file, and there is no shell tracing;
#   - everything `buzz` or `container` prints is passed through admit_redact
#     (the key value becomes [redacted]; output that still holds 24 consecutive
#     characters of the key in any other shape is withheld and stops the run)
#     and narrate_clean before it is shown;
#   - the relay URL is a constant, so the key can only ever be sent to the
#     local relay, and nothing is ever prompted for.
#
#   admit_bot ROOM_NAME BOT_PUBKEY [AGENT_NAME]
#       Three narrated steps; prints the room UUID (and nothing else) on stdout.
#       AGENT_NAME defaults to openclaw; room_uuid is read from and stored in its
#       agent.conf. NARRATE_TOTAL (default 3) is the step total shown in "[n/N]".
#       Call it without a command substitution when the caller needs the step
#       counter to advance: admit_bot ... > "$tmp"; uuid=$(cat "$tmp").
#       Status: 0 admitted; 2 bad input, owner key unusable, or a call failed
#       (rerun to resume: finished steps are skipped); 3 refused (project-smoke,
#       or the room is not one this agent created).
#   Steps: 1 relay membership (buzz-admin, skipped when listed); 2 the room
#   (skipped when it exists and agent.conf records its UUID); 3 the bot's
#   membership in the room (skipped when listed with role bot).
#
# Environment: BUZZ_BIN or BUZZ_APP (the Buzz CLI), HIVEYARD_RELAY_STATE or
# XDG_STATE_HOME (where owner-key.txt lives), HIVEYARD_PRIVATE_DIR (agent.conf).
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/agents/lib/conf.sh"

ADMIT_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
ADMIT_RELAY_URL=https://localhost:8443
ADMIT_RELAY_CONTAINER=hiveyard-buzz-relay
ADMIT_PROTECTED_ROOM=project-smoke
ADMIT_ROOM_PATTERN='^[a-z][a-z0-9-]{1,40}$'
ADMIT_PUBKEY_PATTERN='^[0-9a-f]{64}$'
ADMIT_UUID_PATTERN='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
ADMIT_KEY_PATTERN='^[^[:space:][:cntrl:]]+$'
ADMIT_HEXKEY_PATTERN='^[0-9A-Fa-f]{64}$'
ADMIT_NSEC_PATTERN='^[Nn][Ss][Ee][Cc]1[qpzry9x8gf2tvdw0s3jn54khce6mua7lQPZRY9X8GF2TVDW0S3JN54KHCE6MUA7L]{58}$'
ADMIT_OUT=""

admit_key_file() {
    printf '%s/owner-key.txt\n' "${HIVEYARD_RELAY_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/hiveyard/relay}"
}

# Print why the owner key file is unusable (nothing else) and fail; never reads it.
admit_key_check() {
    local f=$1 mode k=""
    if [[ -L $f ]]; then echo "is a symbolic link"; return 1; fi
    if [[ ! -e $f ]]; then echo "does not exist"; return 1; fi
    if [[ ! -f $f ]]; then echo "is not a regular file"; return 1; fi
    mode=$(stat -f %Lp "$f" 2>/dev/null || stat -c %a "$f")
    if [[ $mode != 600 ]]; then echo "has mode $mode, expected 600"; return 1; fi
    if [[ $(conf_owner_uid "$f") != "$(id -u)" ]]; then echo "is not owned by the current user"; return 1; fi
    IFS= read -r k < "$f" || [[ -n $k ]] || { echo "is empty"; return 1; }
    if [[ ! $k =~ $ADMIT_KEY_PATTERN ]]; then
        echo "does not hold the key alone on its first line (no spaces, no blank first line)"
        return 1
    fi
}

# Print the owner key on stdout (for a command substitution only). Silent on failure.
admit_read_key() {
    local f key=""
    f=$(admit_key_file)
    admit_key_check "$f" >/dev/null || return 1
    IFS= read -r key < "$f" || [[ -n $key ]] || return 1
    [[ $key =~ $ADMIT_KEY_PATTERN ]] || return 1
    printf '%s' "$key"
}

# The file's whole content with every whitespace and control character removed
# (CRLF, blank lines, indentation), when what is left is a key: 64 hex characters
# or an nsec. Status 1 otherwise.
admit_key_normalized() {
    local key
    key=$(LC_ALL=C tr -d '[:space:][:cntrl:]' < "$1") || return 1
    if [[ $key =~ $ADMIT_HEXKEY_PATTERN || $key =~ $ADMIT_NSEC_PATTERN ]]; then printf '%s' "$key"; else return 1; fi
}

# Print why the owner key file cannot be loaded for redaction, and return 0, when:
# it exists but is a symbolic link, not a regular file, unreadable, someone
# else's, or holds no key (normalised, it is neither 64 hex characters nor an
# nsec); or its existence cannot be determined because a parent directory is not
# searchable. Mode is not considered: reading a key in order to redact it is safe
# at any mode. Status 1 when it can be loaded, or is genuinely absent.
admit_key_unreadable() {
    local f=$1 p
    if [[ -e $f || -L $f ]]; then
        if [[ -L $f ]]; then echo "is a symbolic link"; return 0; fi
        if [[ ! -f $f ]]; then echo "is not a regular file"; return 0; fi
        if [[ ! -r $f ]]; then echo "is not readable"; return 0; fi
        if [[ $(conf_owner_uid "$f") != "$(id -u)" ]]; then echo "is not owned by the current user"; return 0; fi
        if ! admit_key_normalized "$f" >/dev/null; then
            echo "does not contain a key (without whitespace it must be 64 hex characters or an nsec)"
            return 0
        fi
        return 1
    fi
    p=$(dirname "$f")
    while :; do
        if [[ -d $p && ! -x $p ]]; then echo "cannot be checked: a parent directory is not searchable"; return 0; fi
        if [[ $p == / || $p == . ]]; then break; fi
        p=$(dirname "$p")
    done
    return 1
}

# The key to redact, normalised, at whatever mode the file has. Status 1: there
# is no key file (nothing to redact); 2: it cannot be loaded, so output cannot be checked.
admit_redact_key() {
    local f key
    f=$(admit_key_file)
    if admit_key_unreadable "$f" >/dev/null; then return 2; fi
    [[ -f $f ]] || return 1
    key=$(admit_key_normalized "$f") || return 2
    printf '%s' "$key"
}

ADMIT_WITHHELD='[tool output withheld: it could not be checked for the owner key]'

# The hex form of an nsec (bech32, NIP-19): 52 data characters of 5 bits each
# are 256 bits plus 4 padding bits; the last 6 characters are a checksum.
# Pure Bash 3.2 arithmetic. Fails (printing nothing) for anything else.
admit_nsec_hex() {
    local k cs=qpzry9x8gf2tvdw0s3jn54khce6mua7l data chunk c pre v i j out=""
    k=$(printf '%s' "$1" | LC_ALL=C tr A-Z a-z) || return 1
    [[ $k =~ ^nsec1[qpzry9x8gf2tvdw0s3jn54khce6mua7l]{58}$ ]] || return 1
    data=${k#nsec1}
    data=${data%??????}
    for (( i = 0; i < 52; i += 8 )); do
        chunk=${data:i:8}
        v=0
        for (( j = 0; j < ${#chunk}; j++ )); do
            c=${chunk:j:1}
            pre=${cs%%"$c"*}
            v=$(( (v << 5) | ${#pre} ))
        done
        if (( ${#chunk} == 8 )); then out+=$(printf '%010x' "$v"); else out+=$(printf '%04x' $(( v >> 4 ))); fi
    done
    printf '%s' "$out"
}

# admit_key_forms [KEY]: put every form of the owner key in two arrays that are
# the CALLER's locals (a Bash local is visible to the functions it calls; there is
# no global copy). `forms` gets what is replaced by [redacted]: the value as
# stored, in upper and in lower case, and for an nsec its hex form in lower and in
# upper case. `folds` gets each distinct form reduced to letters and digits, in
# lower case, for admit_scan's windows. The key comes from the key file
# (normalised, read at any mode) and from KEY when given. Status 1 when the key
# file cannot be loaded or a form cannot be made: the output then cannot be
# checked and must be withheld.
admit_key_forms() {
    local fk="" krc=0 base upper lower hex f folded have
    local -a bases=()
    fk=$(admit_redact_key) || krc=$?
    if [[ $krc == 0 ]]; then bases+=("$fk"); elif [[ $krc != 1 ]]; then return 1; fi
    if [[ -n ${1-} ]]; then bases+=("$1"); fi
    for base in ${bases[@]+"${bases[@]}"}; do
        upper=$(printf '%s' "$base" | LC_ALL=C tr a-z A-Z) || upper=""
        lower=$(printf '%s' "$base" | LC_ALL=C tr A-Z a-z) || lower=""
        if [[ -z $upper || -z $lower ]]; then return 1; fi
        forms+=("$base" "$upper" "$lower")
        hex=""
        if hex=$(admit_nsec_hex "$base"); then
            forms+=("$hex" "$(printf '%s' "$hex" | LC_ALL=C tr a-f A-F)")
        fi
        for folded in "${lower//[^0-9a-z]/}" "$hex"; do
            have=0
            for f in ${folds[@]+"${folds[@]}"}; do [[ $f != "$folded" ]] || have=1; done
            if [[ -n $folded && $have == 0 ]]; then folds+=("$folded"); fi
        done
    done
}

# Tool output is withheld when it still holds this many consecutive characters of
# the owner key in any form (see admit_scan).
ADMIT_WINDOW=24

# admit_scan TEXT: the redaction proper, for the key forms in the caller's local
# arrays `forms` and `folds` (from admit_key_forms; admit_redact supplies them).
# Every form is replaced by [redacted]. The key may also be printed in some other
# shape: split by whitespace, control characters, escape sequences or other
# separators, in mixed case, one character short or long, with a character
# changed, or partly eaten by display cleaning (an escape sequence whose parameter
# or final byte is a key character). So two copies are compared with every form:
# the letters and digits of the text (the raw copy), and of the text as display
# cleaning leaves it (narrate_clean: what the terminal and the log show; the
# cleaned copy), both in lower case and made in one pass, one line each. If either
# copy holds any ADMIT_WINDOW consecutive characters of a fold, the whole text is
# withheld: ADMIT_WITHHELD is printed and the status is 1. Every window of a fold
# is tried, so a single character removed from, added to or changed in a printed
# key always leaves at least one window whole (a 63- or 64-character form keeps a
# run of at least 31). Any nsec-shaped token is redacted last, whatever its
# source. Status 1 also when a step fails.
admit_scan() {
    local text=$1 form folded copies n w i out
    for form in ${forms[@]+"${forms[@]}"}; do
        if [[ -n $form ]]; then text=${text//"$form"/[redacted]}; fi
    done
    if [[ ${#folds[@]} -gt 0 ]]; then
        # raw copy, newline, cleaned copy (a window holds no newline, so it cannot span both)
        copies=$( {
            printf '%s' "$text" | LC_ALL=C tr -cd '0-9A-Za-z'
            printf '\n'
            narrate_clean "$text" | LC_ALL=C tr -cd '0-9A-Za-z'
        } | LC_ALL=C tr A-Z a-z ) || { printf '%s' "$ADMIT_WITHHELD"; return 1; }
        for folded in "${folds[@]}"; do
            n=${#folded}; w=$ADMIT_WINDOW
            if [[ $n -lt $w ]]; then w=$n; fi
            for (( i = 0; i + w <= n; i++ )); do
                if [[ $copies == *"${folded:i:w}"* ]]; then
                    printf '%s' "$ADMIT_WITHHELD"
                    return 1
                fi
            done
        done
    fi
    unset folded copies
    out=$(printf '%s' "$text" | LC_ALL=C sed -E 's/[Nn][Ss][Ee][Cc]1[0-9A-Za-z]{20,}/[redacted]/g') || {
        printf '%s' "$ADMIT_WITHHELD"
        return 1
    }
    printf '%s' "$out"
}

# admit_redact TEXT [KEY]: TEXT with the owner key redacted, or withheld (status 1)
# when it cannot be checked or still holds part of the key (admit_scan). The key
# comes from the key file and from KEY when given (admit_key_forms). Callers must
# treat status 1 as a failure of the run.
admit_redact() {
    local LC_ALL=C
    local -a forms=() folds=()
    if ! admit_key_forms "${2-}"; then
        printf '%s' "$ADMIT_WITHHELD"
        return 1
    fi
    admit_scan "$1"
}

# Tool output as one short clean line. Cleaning can join a key that the tool
# split with escape or control characters, so redaction runs again afterwards
# (its fixed message stands in when the text cannot be shown).
admit_brief() {
    local t
    t=$(narrate_clean "$1")
    t=$(admit_redact "$t" || true)
    printf '%s' "${t:0:300}"
}

# Status of admit_buzz and admit_relay when the output could not be checked.
ADMIT_UNCHECKED=125

# admit_buzz ARGS...: run the Buzz CLI. The owner key travels only as a prefix
# assignment on this one command; ADMIT_OUT gets the redacted output. Returns
# buzz's own status, or 2 when the key file is unusable.
admit_buzz() {
    local _admit_key raw rc=0
    _admit_key=$(admit_read_key) || return 2
    raw=$(BUZZ_PRIVATE_KEY="$_admit_key" BUZZ_RELAY_URL="$ADMIT_RELAY_URL" "$ADMIT_BUZZ_BIN" "$@" 2>&1) || rc=$?
    if ! ADMIT_OUT=$(admit_redact "$raw" "$_admit_key"); then
        unset _admit_key raw
        return "$ADMIT_UNCHECKED"
    fi
    unset _admit_key raw
    return "$rc"
}

# admit_relay ARGS...: run buzz-admin inside the relay container (no key involved).
admit_relay() {
    local raw rc=0
    raw=$(container exec "$ADMIT_RELAY_CONTAINER" buzz-admin "$@" 2>&1) || rc=$?
    if ! ADMIT_OUT=$(admit_redact "$raw"); then
        unset raw
        return "$ADMIT_UNCHECKED"
    fi
    unset raw
    return "$rc"
}

# One JSON object per line, from a compact or pretty-printed array.
admit_objects() {
    printf '%s' "$1" | LC_ALL=C tr -d '\n' | LC_ALL=C sed 's/},[[:space:]]*{/}\
{/g'
    printf '\n'
}

admit_field() { # OBJECT FIELD -> the string value of FIELD
    printf '%s' "$1" | LC_ALL=C sed -n "s/.*\"$2\":[[:space:]]*\"\([^\"]*\)\".*/\1/p"
}

admit_not_archived='"archived":[[:space:]]*false'

# One "UUID active" or "UUID archived" line per room named exactly ROOM.
admit_rooms() { # ROOM JSON
    local obj state
    admit_objects "$2" | while IFS= read -r obj; do
        [[ $(admit_field "$obj" name) == "$1" ]] || continue
        state=archived
        if [[ $obj =~ $admit_not_archived ]]; then state=active; fi
        printf '%s %s\n' "$(admit_field "$obj" channel_id)" "$state"
    done
}

# The role BOT holds in a members result (empty when not listed).
admit_member_role() { # PUBKEY JSON
    local obj
    admit_objects "$2" | while IFS= read -r obj; do
        [[ $(admit_field "$obj" pubkey) == "$1" ]] || continue
        admit_field "$obj" role
    done
}

admit_uuid_of() { # JSON with a channel_id field
    local u
    u=$(admit_field "$1" channel_id)
    [[ $u =~ $ADMIT_UUID_PATTERN ]] || return 1
    printf '%s' "$u"
}

admit_buzz_failed() { # WHAT STATUS
    if [[ $2 == "$ADMIT_UNCHECKED" ]]; then
        narrate_result fail "$1: its output could not be checked for the owner key, so it was withheld and the run stops here before anything else is done"
    else
        narrate_result fail "$1 failed (exit $2): $(admit_brief "$ADMIT_OUT")"
    fi
    narrate_result gap "Nothing finished so far is lost: fix the cause and rerun to resume."
}

# The owner key cannot be used: say why and how to fix it, list the commands this setup
# would have run (every value but the key), and stop. Nothing is prompted for. Running those
# commands by hand does what they say but does NOT finish the setup: every run checks the
# room and the bot's role with the owner key file, so the text says that the file is still
# needed. With a room already recorded in agent.conf no create command is offered (that would
# make a duplicate); when no tool was run, the relay membership command (no key) is listed too.
admit_manual() { # ROOM PUBKEY RECORDED_ROOM_UUID_OR_EMPTY KEYFILE REASON [NOTHING_RUN]
    local uuid=$3 base="BUZZ_PRIVATE_KEY=<owner key> BUZZ_RELAY_URL=$ADMIT_RELAY_URL buzz channels" what
    narrate_result fail "owner key file $4 $5; refusing to continue (the key is never asked for)"
    if [[ $5 == "has mode "* ]]; then
        narrate_result ask "Fix it with: chmod 600 $4   then rerun this setup (it resumes where it stopped)."
    else
        narrate_result ask "Restore the owner key as a regular file at $4 (the key alone on its first line, mode 600, owned by you), then rerun this setup (it resumes where it stopped)."
    fi
    narrate_result ask "Stage 1 needs that file on this Mac: a relay initialised from an existing owner's public key has no owner-key.txt here, so restore the key there (mode 0600) or use a relay initialised with init-new."
    what="give the bot its role"
    [[ -n $uuid ]] || what="create the room and $what"
    [[ ${6-} != 1 ]] || what="make the bot a relay member (no owner key needed; the closed relay refuses the bot until then), $what"
    if [[ -n $uuid ]]; then narrate_result ask "The room already exists ($uuid); do not create another."; fi
    narrate_result ask "The commands this setup would run (every value but the key) $what if you run them yourself, but this setup still needs the owner key file on this Mac to verify the room and the role and to continue:"
    if [[ ${6-} == 1 ]]; then narrate_result ask "  container exec $ADMIT_RELAY_CONTAINER buzz-admin add-member --pubkey $2"; fi
    if [[ -n $uuid ]]; then
        narrate_result ask "  $base add-member --channel $uuid --pubkey $2 --role bot"
    else
        narrate_result ask "  $base create --name $1 --type stream --visibility private"
        narrate_result ask "  $base add-member --channel <room uuid> --pubkey $2 --role bot"
        narrate_result ask "  (then put the new room's channel_id in agent.conf as room_uuid=..., so that the rerun verifies that room instead of refusing to adopt it)"
    fi
    if [[ ${6-} == 1 ]]; then
        narrate_result gap "No tool was run: their output could not be checked for the owner key. Once it is fixed the relay membership step (buzz-admin) is done automatically."
    else
        narrate_result gap "The relay membership step (buzz-admin) is still done automatically; it needs no owner key."
    fi
}

# Shell options inherited from the caller (command tracing from `bash -x`, set -a) would
# print the key or pass it to every child process, so they are switched off
# for the whole admission and put back on every way out.
admit_bot() {
    local saved=$- keep="" rc=0
    set +xa
    if [[ $saved == *x* ]]; then keep+=x; fi
    if [[ $saved == *a* ]]; then keep+=a; fi
    admit_bot_run "$@" || rc=$?
    if [[ -n $keep ]]; then set "-$keep"; fi
    return "$rc"
}

admit_bot_run() {
    local room=${1-} pk=${2-} agent=${3-openclaw} total=${NARRATE_TOTAL:-3}
    local keyfile reason uuid stored rooms nactive narchived role rc LC_ALL=C
    [[ $total =~ ^[0-9]+$ ]] || total=3

    if [[ $room == "$ADMIT_PROTECTED_ROOM" ]]; then
        narrate_result fail "refusing to use room '$ADMIT_PROTECTED_ROOM': the main agent's evidence lives there"
        return 3
    fi
    if [[ ! $room =~ $ADMIT_ROOM_PATTERN ]]; then
        narrate_result fail "invalid room name '$(narrate_clean "$room")': names must match $ADMIT_ROOM_PATTERN"
        return 2
    fi
    if [[ ! $pk =~ $ADMIT_PUBKEY_PATTERN ]]; then
        narrate_result fail "invalid bot public key: it must be exactly 64 lowercase hex characters"
        return 2
    fi
    (validate_name "$agent") || return 2
    ADMIT_BUZZ_BIN=${BUZZ_BIN:-${BUZZ_APP:-$ADMIT_ROOT/.local/Buzz.app}/Contents/Resources/bin/buzz}
    keyfile=$(admit_key_file)
    stored=$(conf_read "$agent" room_uuid 2>/dev/null) || stored=""
    if [[ ! $stored =~ $ADMIT_UUID_PATTERN ]]; then stored=""; fi

    narrate_result step "Admitting bot public key $pk to room '$room' for agent '$agent'"

    # A key file that cannot be read cannot be redacted from tool output, so no tool runs.
    if reason=$(admit_key_unreadable "$keyfile"); then
        admit_manual "$room" "$pk" "$stored" "$keyfile" "$reason" 1
        return 2
    fi

    # Step 1: relay membership (buzz-admin runs inside the relay container; no owner key).
    narrate_step "$total" \
        "Add the bot to the relay's member list (container exec $ADMIT_RELAY_CONTAINER buzz-admin add-member --pubkey $pk)" \
        "The closed relay refuses every key it does not list, so the agent's bot cannot connect until it is a member" \
        "grant: relay membership for $pk"
    rc=0; admit_relay list-members || rc=$?
    if [[ $rc != 0 ]]; then admit_buzz_failed "buzz-admin list-members" "$rc"; return 2; fi
    if printf '%s\n' "$ADMIT_OUT" | LC_ALL=C awk -v pk="$pk" '$1 == pk { found = 1 } END { exit !found }'; then
        narrate_result pass "bot is already a relay member; nothing to do"
    else
        rc=0; admit_relay add-member --pubkey "$pk" || rc=$?
        if [[ $rc != 0 ]]; then admit_buzz_failed "buzz-admin add-member" "$rc"; return 2; fi
        narrate_result pass "bot added to the relay member list (role member)"
    fi

    # Step 2: the room (owner key signs the lookup and, if needed, the creation).
    narrate_step "$total" \
        "Find or create the private room '$room' on the relay" \
        "The agent needs a room to join, and only the relay owner can create one" \
        "secret: owner key (file path only), signs: buzz channels search --query $room --exact --include-archived, then buzz channels create --name $room --type stream --visibility private if no such room exists"
    narrate_secret "owner key" "$keyfile"
    if [[ ! -x $ADMIT_BUZZ_BIN ]]; then
        narrate_result fail "the Buzz CLI is not executable at $ADMIT_BUZZ_BIN (set BUZZ_BIN or run ./hiveyard up to stage it)"
        return 2
    fi
    if ! reason=$(admit_key_check "$keyfile"); then
        admit_manual "$room" "$pk" "$stored" "$keyfile" "$reason"
        return 2
    fi
    rc=0; admit_buzz channels search --query "$room" --exact --include-archived || rc=$?
    if [[ $rc != 0 ]]; then admit_buzz_failed "buzz channels search" "$rc"; return 2; fi
    rooms=$(admit_rooms "$room" "$ADMIT_OUT")
    nactive=$(printf '%s\n' "$rooms" | LC_ALL=C grep -c ' active$' || true)
    narchived=$(printf '%s\n' "$rooms" | LC_ALL=C grep -c ' archived$' || true)
    if [[ $nactive -gt 1 ]]; then
        narrate_result fail "$nactive active rooms are named '$room'; refusing to pick one. Archive or rename the extras, then rerun."
        return 3
    elif [[ $nactive == 1 ]]; then
        uuid=$(printf '%s\n' "$rooms" | LC_ALL=C sed -n 's/ active$//p')
        if [[ ! $uuid =~ $ADMIT_UUID_PATTERN ]]; then
            narrate_result fail "the relay returned a malformed room id; refusing"
            return 2
        fi
        if [[ $stored != "$uuid" ]]; then
            narrate_result fail "room '$room' already exists ($uuid) but agent.conf for '$agent' does not record it, so it was not created by this setup; refusing to adopt it. If you created it for this agent, set room_uuid=$uuid in its agent.conf and rerun."
            return 3
        fi
        narrate_result pass "room '$room' already exists and matches agent.conf ($uuid); nothing to create"
    elif [[ $narchived -gt 0 ]]; then
        if [[ -n $stored ]] && printf '%s\n' "$rooms" | LC_ALL=C grep -qxF "$stored archived"; then
            narrate_result fail "the recorded room is archived ($stored): unarchive or delete it with the owner's Buzz tools, then rerun"
        else
            narrate_result fail "a room named '$room' already exists but is archived, and agent.conf for '$agent' does not record it; it is not adopted. Either unarchive or delete it with the owner's Buzz tools (then set room_uuid in agent.conf if you keep it), or choose another room name."
        fi
        return 3
    else
        rc=0; admit_buzz channels create --name "$room" --type stream --visibility private || rc=$?
        if [[ $rc != 0 ]]; then admit_buzz_failed "buzz channels create" "$rc"; return 2; fi
        if [[ $ADMIT_OUT != *'"accepted":true'* ]] || ! uuid=$(admit_uuid_of "$ADMIT_OUT"); then
            ADMIT_OUT="unexpected reply: $ADMIT_OUT"
            admit_buzz_failed "buzz channels create" 4
            return 2
        fi
        conf_write "$agent" "room_uuid=$uuid" || return 2
        narrate_result pass "room '$room' created ($uuid) and recorded in agent.conf"
    fi

    # Step 3: the bot joins the room (owner key signs the membership check and add).
    narrate_step "$total" \
        "Add the bot to room '$room' ($uuid)" \
        "Only members can read and post in a private room, and the bot must be one" \
        "secret: owner key (file path only), signs: buzz channels members --channel $uuid, then buzz channels add-member --channel $uuid --pubkey $pk --role bot if the bot is not listed"
    narrate_secret "owner key" "$keyfile"
    if ! reason=$(admit_key_check "$keyfile"); then
        admit_manual "$room" "$pk" "$uuid" "$keyfile" "$reason"
        return 2
    fi
    rc=0; admit_buzz channels members --channel "$uuid" || rc=$?
    if [[ $rc != 0 ]]; then admit_buzz_failed "buzz channels members" "$rc"; return 2; fi
    role=$(admit_member_role "$pk" "$ADMIT_OUT")
    if [[ $role == bot ]]; then
        narrate_result pass "bot is already a member of '$room' with role bot; nothing to do"
    elif [[ -n $role ]]; then
        narrate_result fail "the bot is already in '$room' with role '$(admit_brief "$role")', not bot; refusing to change it"
        return 3
    else
        rc=0; admit_buzz channels add-member --channel "$uuid" --pubkey "$pk" --role bot || rc=$?
        if [[ $rc != 0 ]]; then admit_buzz_failed "buzz channels add-member" "$rc"; return 2; fi
        if [[ $ADMIT_OUT != *'"accepted":true'* ]]; then
            ADMIT_OUT="unexpected reply: $ADMIT_OUT"
            admit_buzz_failed "buzz channels add-member" 4
            return 2
        fi
        narrate_result pass "bot added to '$room' with role bot"
    fi
    printf '%s\n' "$uuid"
}
