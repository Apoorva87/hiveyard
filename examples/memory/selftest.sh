#!/bin/bash
# Check the memory example scripts against a stand-in service. No containers,
# no credentials and no network. This tests the scripts, not GBrain: for GBrain
# itself run ./hiveyard demo memory against a live service.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
cd "$here/../.."
. checks/output.sh

work=$(mktemp -d "${TMPDIR:-/tmp}/hiveyard-memory-selftest.XXXXXX")
server=
cleanup() { if [[ -n $server ]]; then kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; fi; rm -rf "$work"; }
trap cleanup EXIT
mkdir -p "$work/gbrain"
for role in coordinator builder shared-curator; do openssl rand -hex 16 > "$work/gbrain/$role.token"; done

python3 -I "$here/test/mock_gbrain.py" "$work/gbrain" "$work/port" &
server=$!
for _ in $(seq 50); do [[ -s $work/port ]] && break; sleep 0.1; done
[[ -s $work/port ]] || { report fail selftest 'The stand-in service did not start.'; exit 1; }
export GBRAIN_URL="http://127.0.0.1:$(cat "$work/port")/mcp" HIVEYARD_PRIVATE_DIR=$work

failures=0
check() { # check DESCRIPTION EXPECTED_EXIT PATTERN COMMAND...
    local description=$1 want=$2 pattern=$3; shift 3
    local out status=0
    out=$("$@" 2>&1) || status=$?
    if [[ $status == "$want" && $out == *$pattern* ]]; then report pass selftest "$description"
    else report fail selftest "$description (exit $status, wanted $want, pattern '$pattern')"; printf '%s\n' "$out" >&2; failures=1; fi
}

check 'preflight reaches the service and every role answers' 0 'whoami: {"role":"shared-curator"}' "$here/preflight.sh"
check 'promote creates a page and returns a receipt (slow write resolved by request ID)' 0 'Committed revision' \
    "$here/promote.sh" --slug notes/demo-fact --fact 'Reviews use the sorted-counts check.' --evidence 'checks/handoff/verify.py'
check 'promote prints the lines to post in the thread' 0 'slug      notes/other-fact' \
    "$here/promote.sh" --slug notes/other-fact --fact 'Another reviewed fact.' --evidence 'evidence reference'
check 'a stale expected revision is refused, not overwritten' 1 'revision_conflict' \
    "$here/promote.sh" --slug notes/demo-fact --fact 'Changed.' --evidence 'e' --expected-revision stale
check 'a correct expected revision updates the page' 0 'Committed revision' \
    "$here/promote.sh" --slug notes/demo-fact --fact 'Reviews use the sorted-counts check.' --evidence 'updated' --expected-revision rev-1
check 'a bad slug is rejected before any call' 2 'Usage:' "$here/promote.sh" --slug 'Bad Slug' --fact x --evidence y
check 'the call helper refuses a non-loopback URL' 2 'loopback' \
    env GBRAIN_URL=http://example.com/mcp ROLE_TOKEN_FILE="$work/gbrain/builder.token" config/gbrain/call whoami <<< '{}'
rm "$work/gbrain/builder.token"
check 'preflight reports a missing token' 1 'No token at' "$here/preflight.sh"

if (( failures )); then report fail selftest 'Some checks failed.'; exit 1; fi
report pass selftest 'All memory example checks passed against the stand-in service.'
