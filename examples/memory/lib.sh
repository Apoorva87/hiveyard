# Shared helpers for the memory example. Source this file; do not run it.
# Every call goes through config/gbrain/call, the same helper an agent uses
# from its own shell, so these scripts exercise the real agent path.

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
. "$root/checks/output.sh"
private=${HIVEYARD_PRIVATE_DIR:-"$HOME/.hiveyard"}/gbrain
mcp_url=${GBRAIN_URL:-http://127.0.0.1:3131/mcp}

# decode: read one native response (plain JSON or an SSE stream) and print the
# tool's own JSON payload. A JSON-RPC error or a tool error prints a reason on
# stderr and returns 1, so callers can branch on a denial.
decode() {
    local raw envelope payload code
    raw=$(cat)
    if grep -q '^data:' <<< "$raw"; then
        envelope=$(sed -n 's/^data: *//p' <<< "$raw" | jq -cs 'map(select(has("result") or has("error"))) | last')
    else
        envelope=$(jq -c . <<< "$raw")
    fi
    if [[ $(jq -r 'has("error")' <<< "$envelope") == true ]]; then
        echo "JSON-RPC error: $(jq -c .error <<< "$envelope")" >&2
        return 1
    fi
    payload=$(jq -r '.result.content[0].text' <<< "$envelope")
    if [[ $(jq -r '.result.isError // false' <<< "$envelope") == true ]]; then
        code=$(jq -r '(.error // .code // "unknown") | if type == "object" then (.code // "unknown") else . end' <<< "$payload" 2>/dev/null || echo unknown)
        echo "$code" >&2
        return 1
    fi
    printf '%s' "$payload"
}

# rpc ROLE TOOL < arguments.json   (ROLE names a token file: builder, coordinator, shared-curator)
rpc() {
    ROLE_TOKEN_FILE="$private/$1.token" "$root/config/gbrain/call" "$2" | decode
}

# receipt REQUEST_ID ROLE: wait until a write commits, then print its revision.
receipt() {
    local id=$1 role=$2 deadline=$((SECONDS + 45)) result state
    while :; do
        result=$(jq -n --arg id "$id" '{request_id: $id}' | rpc "$role" get_write_request) || return 1
        state=$(jq -r '.state // "unknown"' <<< "$result")
        if [[ $state == committed ]]; then jq -r '.revision' <<< "$result"; return 0; fi
        case "$state" in queued|running|recovering) ;; *) echo "write ended as $state" >&2; return 1 ;; esac
        (( SECONDS < deadline )) || { echo "write still $state after 45s" >&2; return 1; }
        sleep 1
    done
}
