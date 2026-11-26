#!/bin/bash
# The curator's step: write one reviewed fact to shared-core and print the
# receipt to post in the Buzz thread. Run it as the human operator. It uses the
# shared-curator token, so keep that token away from the agents' own shells.
set -euo pipefail
. "$(dirname "$0")/lib.sh"

usage() {
    echo "Usage: $0 --slug notes/NAME --fact TEXT --evidence TEXT [--expected-revision REV]" >&2
    echo "Omit --expected-revision to create a page. Pass the revision from a fresh read to update one." >&2
    exit 2
}
slug= fact= evidence= revision=
while (( $# )); do
    case $1 in
        --slug) slug=${2:?}; shift 2 ;;
        --fact) fact=${2:?}; shift 2 ;;
        --evidence) evidence=${2:?}; shift 2 ;;
        --expected-revision) revision=${2:?}; shift 2 ;;
        *) usage ;;
    esac
done
[[ $slug =~ ^notes/[a-z0-9][a-z0-9-]*$ && -n $fact && -n $evidence ]] || usage

content=$(printf '%s\n\nEvidence: %s' "$fact" "$evidence")
request_id=$(uuidgen | tr 'A-Z' 'a-z')
report step promote "Writing shared-core/$slug with request $request_id"

args=$(jq -n --arg slug "$slug" --arg content "$content" --arg id "$request_id" --arg rev "$revision" '
    {source_id: "shared-core", slug: $slug, content: $content, content_origin: "tool_output",
     request_id: $id, wait_ms: 25000}
    + (if $rev != "" then {expected_revision: $rev} else {} end)')

# A slow write answers "write_pending" or times out. Either way the receipt
# for this request ID is the only authority on whether it committed.
if ! out=$(rpc shared-curator put_page <<< "$args" 2>&1); then
    [[ $out == write_pending || $out == *timed\ out* || $out == *"curl: (28)"* ]] \
        || { report fail promote "put_page was refused: $out"; exit 1; }
    report wait promote 'Write is pending. Resolving it by its request ID.'
fi
if ! committed=$(receipt "$request_id" shared-curator 2>&1); then
    report fail promote "No committed receipt: $committed"
    exit 1
fi
report pass promote "Committed revision $committed"

# Read it back with the builder's own grant, as the acceptance procedure asks.
if page=$(jq -n --arg slug "$slug" '{source_id: "shared-core", slug: $slug, include_content: true}' | rpc builder get_page 2>&1) \
   && [[ $(jq -r .content <<< "$page") == *"$fact"* ]]; then
    report pass promote 'The builder can read the promoted fact with its own grant'
else
    report fail promote "The builder could not read it back: ${page:-no output}"
    exit 1
fi

cat <<POST
Post this in the thread:
  source    shared-core
  slug      $slug
  revision  $committed
  request   $request_id
  evidence  $evidence
POST
