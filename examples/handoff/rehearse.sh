#!/bin/bash
# Rehearse the handoff check with no agents, containers or network.
# It plays the builder's two messages (a headerless draft, then the revision)
# and shows the verifier rejecting the first and accepting the second.
set -euo pipefail
cd "$(dirname "$0")/../.."
. checks/output.sh

fixture=checks/handoff/events.txt
work=$(mktemp -d "${TMPDIR:-/tmp}/hiveyard-rehearsal.XXXXXX")
trap 'rm -rf "$work"' EXIT

report step handoff "Fixture: $(wc -l < "$fixture" | tr -d ' ') events, $(sort -u "$fixture" | wc -l | tr -d ' ') distinct names"

# Message 1 from the builder: sorted counts, no header, as the first assignment asks.
LC_ALL=C sort "$fixture" | uniq -c | awk '{ printf "%s\t%s\n", $2, $1 }' > "$work/summary.tsv"
if python3 checks/handoff/verify.py "$work/summary.tsv" >/dev/null 2>"$work/verdict"; then
    report fail handoff 'The verifier accepted a draft with no header. It should not have.'
    exit 1
fi
report pass handoff "Draft rejected as expected: $(sed 's/^FAIL: //' "$work/verdict")"

# Message 2 from the builder, after the human asks for the exact header.
{ printf 'event\tcount\n'; cat "$work/summary.tsv"; } > "$work/revised.tsv"
verdict=$(python3 checks/handoff/verify.py "$work/revised.tsv")
report pass handoff 'Revision accepted'
printf '%s\n' "$verdict"
report step handoff 'In a real run, compare that SHA-256 with the digest the builder posted in the thread.'
