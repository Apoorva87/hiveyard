#!/bin/bash
# Exercise the setup narration library with no containers, network or credentials.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
. "$root/agents/lib/narrate.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
expect_in() { grep -qF -- "$1" "$2" || { cat "$2" >&2; fail "missing '$1' in $2"; }; }
expect_not_in() { ! grep -qF -- "$1" "$2" || { cat "$2" >&2; fail "unexpected '$1' in $2"; }; }
mode() { stat -f %Lp "$1" 2>/dev/null || stat -c %a "$1"; }

# A planted key must never reach stdout, stderr or the log; the path must.
fake_key='sk-test-FAKEKEY-0123456789abcdef'
printf '%s\n' "$fake_key" > "$tmp/owner.key"
log="$tmp/setup.log"
narrate_init "$log" 0
narrate_step 3 "Read the owner key" "Sign the agent's access request" "secret: owner key" >"$tmp/out1" 2>"$tmp/err1"
narrate_secret "owner key" "$tmp/owner.key" >"$tmp/out2" 2>"$tmp/err2"
narrate_result pass "owner key verified" >"$tmp/out3" 2>"$tmp/err3"
for f in "$tmp"/out? "$tmp"/err? "$log"; do expect_not_in "$fake_key" "$f"; done
expect_in "$tmp/owner.key" "$tmp/err2"
expect_in "owner key" "$tmp/err2"
expect_in "$tmp/owner.key" "$log"
[[ $(mode "$log") == 600 ]] || fail "log mode is $(mode "$log"), want 600"

# Steps are numbered, explain themselves and mirror to the log.
expect_in "[1/3] Read the owner key" "$tmp/err1"
expect_in "why: Sign the agent's access request" "$tmp/err1"
expect_in "uses: secret: owner key" "$tmp/err1"
expect_in "owner key verified" "$tmp/err3"
expect_in "[1/3] Read the owner key" "$log"
expect_in "owner key verified" "$log"
narrate_step 3 "Second action" "Because" "none" 2>"$tmp/err4"
expect_in "[2/3] Second action" "$tmp/err4"
narrate_step 3 "Third action" "Because" "" 2>"$tmp/err5"
expect_in "uses: none" "$tmp/err5"

# Re-initialising restarts numbering and keeps the log private.
narrate_init "$log" 0
narrate_step 2 "Again" "Reset" "none" 2>"$tmp/err6"
expect_in "[1/2] Again" "$tmp/err6"
[[ $(mode "$log") == 600 ]] || fail "log mode after re-init is $(mode "$log")"

# Quiet drops why: and ordinary uses: lines but never secret:/grant: lines.
qlog="$tmp/quiet.log"
narrate_init "$qlog" 1
{
    narrate_step 4 "Plain step" "Plain reason" "none"
    narrate_step 4 "Secret step" "Secret reason" "secret: bot key"
    narrate_step 4 "Grant step" "Grant reason" "grant: read-only mount of ~/notes"
    narrate_secret "bot key" "$tmp/owner.key"
} 2>"$tmp/quiet.err"
expect_in "[1/4] Plain step" "$tmp/quiet.err"
expect_in "[3/4] Grant step" "$tmp/quiet.err"
expect_not_in "why:" "$tmp/quiet.err"
expect_not_in "uses: none" "$tmp/quiet.err"
expect_in "uses: secret: bot key" "$tmp/quiet.err"
expect_in "uses: grant: read-only mount of ~/notes" "$tmp/quiet.err"
expect_in "$tmp/owner.key" "$tmp/quiet.err"
# The owner's log stays complete even when the terminal is quiet.
expect_in "why: Plain reason" "$qlog"
expect_in "uses: grant: read-only mount of ~/notes" "$qlog"
[[ $(mode "$qlog") == 600 ]] || fail "quiet log mode is $(mode "$qlog")"

# Untrusted text is cleaned before it is printed or logged.
esc=$'\033'
got=$(narrate_clean $'a\033[31mred\033[0m\rb\033]0;title\007c\033(Bd\x01\x7fe\tf\ng')
[[ $got == "aredbcde f g" ]] || fail "narrate_clean returned '$got'"
[[ $(narrate_clean "plain text 100% ok") == "plain text 100% ok" ]] || fail "plain text altered"
clog="$tmp/clean.log"
narrate_init "$clog" 0
narrate_step 1 "Run ${esc}[31mhostile${esc}[0m step" $'why\r\nforged: line' "none" 2>"$tmp/clean.err"
narrate_result warn $'container said \033[2Jboo\r' 2>>"$tmp/clean.err"
for f in "$tmp/clean.err" "$clog"; do
    if LC_ALL=C grep -q $'[\033\r]' "$f"; then fail "control characters leaked into $f"; fi
    expect_in "Run hostile step" "$f"
    expect_in "container said boo" "$f"
done
[[ $(grep -c '^forged:' "$tmp/clean.err") == 0 ]] || fail "newline injection created a line"
echo "narrate tests passed"
