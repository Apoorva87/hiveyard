#!/bin/bash
# Check that GBrain is up and that each role's token works. Add --smoke to run
# the full grant, denial and promotion exercise (checks/memory.py) afterwards.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
[[ $# == 0 || ( $# == 1 && $1 == --smoke ) ]] || { echo "Usage: $0 [--smoke]" >&2; exit 2; }

report step memory "Checking GBrain at $mcp_url"
if ! curl --disable --noproxy '*' --silent --fail --max-time 5 "${mcp_url%/mcp}/health?deep=1" >/dev/null; then
    report fail memory 'GBrain is not answering. Start it with: ./hiveyard up --full'
    exit 1
fi
report pass memory 'GBrain is up'

failed=0
for role in coordinator builder shared-curator; do
    if [[ ! -s "$private/$role.token" ]]; then
        report fail "$role" "No token at $private/$role.token. Provision grants: infra/apple-container/memory/service provision"
        failed=1; continue
    fi
    if who=$(echo '{}' | rpc "$role" whoami 2>&1); then
        report pass "$role" "whoami: $(jq -c . <<< "$who")"
    else
        report fail "$role" "whoami failed: $who"
        failed=1
    fi
done
(( failed == 0 )) || exit 1

if [[ ${1:-} == --smoke ]]; then
    report step memory 'Running the grant, denial and promotion exercise'
    exec python3 "$root/checks/memory.py"
fi
report step memory 'Grants answer. Run again with --smoke for the full exercise.'
