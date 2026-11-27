#!/bin/bash
# Transparent setup narration: say what, why and which privilege before each
# consequential action, then the result, and mirror it all to an owner-only log.
# Sourced by the agent setup scripts; it prints through `report` (stderr).
#
#   narrate_init LOGFILE QUIET            open the 0600 log, reset numbering
#   narrate_step TOTAL WHAT WHY PRIVILEGE print "[n/TOTAL] WHAT", why:, uses:
#   narrate_result STATUS MESSAGE         report the outcome of the step
#   narrate_secret LABEL PATH             name a secret by label and path only
#   narrate_clean STRING                  strip control and escape sequences
#
# QUIET=1 drops why: and ordinary uses: lines from the terminal, never a
# secret: or grant: line. The log always keeps everything.
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/checks/output.sh"

NARRATE_LOG=""
NARRATE_QUIET=0
NARRATE_N=0
NARRATE_AREA=setup

# Container output is untrusted: remove escape sequences, then every remaining
# control character (newlines and tabs become spaces so a value stays one line).
narrate_clean() {
    local esc=$'\033' bel=$'\007'
    printf '%s' "$1" | LC_ALL=C tr '\n\t' '  ' | LC_ALL=C sed -E \
        -e "s/${esc}\[[0-?]*[ -/]*[@-~]//g" \
        -e "s/${esc}\][^${bel}${esc}]*(${bel}|${esc}\\\\)?//g" \
        -e "s/${esc}[ -/]*[0-~]//g" | LC_ALL=C tr -d '\000-\037\177'
    printf '\n'
}

narrate_init() {
    NARRATE_LOG=$1
    NARRATE_QUIET=${2:-0}
    NARRATE_N=0
    if [[ -n $NARRATE_LOG ]]; then
        (umask 077; : >> "$NARRATE_LOG")
        chmod 600 "$NARRATE_LOG"
    fi
}

# Print one cleaned line on the terminal (unless hidden) and always log it.
narrate_emit() {
    local status=$1 text=$2 show=${3:-1}
    if [[ $show == 1 ]]; then report "$status" "$NARRATE_AREA" "$text"; fi
    if [[ -n $NARRATE_LOG ]]; then
        printf '%s  %-4s  %-9s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$status" "$NARRATE_AREA" "$text" >> "$NARRATE_LOG"
    fi
}

narrate_step() {
    local total what why uses show_why=1 show_uses=1
    total=$(narrate_clean "$1")
    what=$(narrate_clean "$2")
    why=$(narrate_clean "$3")
    uses=$(narrate_clean "${4:-}")
    [[ -n $uses ]] || uses=none
    NARRATE_N=$((NARRATE_N + 1))
    if [[ $NARRATE_QUIET == 1 ]]; then
        show_why=0
        case $uses in secret:*|grant:*) ;; *) show_uses=0 ;; esac
    fi
    narrate_emit step "[$NARRATE_N/$total] $what"
    narrate_emit step "  why: $why" "$show_why"
    narrate_emit step "  uses: $uses" "$show_uses"
}

narrate_result() {
    narrate_emit "$(narrate_clean "$1")" "$(narrate_clean "$2")"
}

# Never reads the file: a secret is identified by its label and location only.
narrate_secret() {
    narrate_emit step "  uses: secret: $(narrate_clean "$1") at $(narrate_clean "$2")"
}
