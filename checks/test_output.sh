#!/bin/bash
# The shared output helpers must print every status on stderr and nothing on stdout.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

expect() {
    local label=$1 want=$2
    if [[ $(cat "$tmp/err") != "$want" ]]; then
        echo "$label: expected stderr '$want', got '$(cat "$tmp/err")'" >&2
        exit 1
    fi
    if [[ -s $tmp/out ]]; then
        echo "$label: expected empty stdout, got '$(cat "$tmp/out")'" >&2
        exit 1
    fi
}

sh_report() { sh -c '. "$1"; report "$2" "$3" "$4"' sh "$root/checks/output.sh" "$@" >"$tmp/out" 2>"$tmp/err"; }
py_report() {
    python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import output; output.report(*sys.argv[2:])' \
        "$root/checks" "$@" >"$tmp/out" 2>"$tmp/err"
}

sh_report gap relay x
expect "output.sh gap" "gap   relay     x"
py_report gap relay x
expect "output.py gap" "gap   relay     x"
sh_report pass relay x
expect "output.sh pass" "pass  relay     x"
py_report pass relay x
expect "output.py pass" "pass  relay     x"
echo "output helpers ok"
