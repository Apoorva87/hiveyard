#!/bin/bash
# Read-only Apple Container 1.3.1 inventory. Filter credentials before shell output.
set -euo pipefail
[[ $# == 0 ]] || { echo "Usage: $0" >&2; exit 2; }
export PATH="$PATH:/opt/homebrew/bin"
names=(hiveyard-buzz-pg hiveyard-buzz-redis hiveyard-buzz-silo hiveyard-buzz-relay hiveyard-buzz-tls hiveyard-gbrain hiveyard-jaeger)
failed=0

printf '%-21s %-11s %-17s %s\n' CONTAINER STATE NETWORK 'PUBLISHED PORTS (host -> guest)'
if rows=$(container list --all --format json 2>/dev/null | jq -er --args '
    def joined: if length == 0 then "-" else join(", ") end;
    def ports: map("\(.hostAddress):\(.hostPort)->\(.containerPort)/\(.proto)") | joined;
    (if type != "array" then error("unexpected container list") else INDEX(.configuration.id) end) as $by_name
    | $ARGS.positional[] as $name
    | $by_name[$name] as $c
    | if $c == null then [$name, "absent", "-", "-"]
      else [$name, $c.status.state, ($c.configuration.networks | map(.network) | joined),
            ($c.configuration.publishedPorts | ports)] end
    | @tsv' "${names[@]}" 2>/dev/null); then
    while IFS=$'\t' read -r name state network ports; do
        printf '%-21s %-11s %-17s %s\n' "$name" "$state" "$network" "$ports"
    done <<< "$rows"
else
    for name in "${names[@]}"; do printf '%-21s %-11s %-17s %s\n' "$name" unknown - -; done
    echo 'Could not read Apple Container inventory. Check container system status and jq.' >&2
    failed=1
fi

if processes=$(ps -U "$(id -u)" -o comm= 2>/dev/null); then
    if grep -Eq '(^|/)Buzz\.app/Contents/MacOS/Buzz$|^ *Buzz$' <<< "$processes"; then buzz=running; else buzz=stopped; fi
else
    buzz=unknown
fi
printf '\nBuzz desktop       %s\n' "$buzz"

managed_version() {
    local directory="$HOME/Library/Application Support/Buzz/$1" version
    if [[ ! -e "$directory/current" ]]; then printf 'absent'; return; fi
    if version=$(cat "$directory/current") && [[ $version =~ ^[0-9]+(\.[0-9]+)+$ && -x "$directory/$version/$2" ]]; then
        printf '%s' "$version"
    else
        printf 'unavailable'
    fi
}
printf 'Managed Claude     %s\n' "$(managed_version claude-code claude)"
printf 'Managed Codex      %s\n' "$(managed_version codex bin/codex)"

relay_state=${HIVEYARD_RELAY_STATE:-${XDG_STATE_HOME:-"$HOME/.local/state"}/hiveyard/relay}
origin=https://localhost:8443
if [[ -e "$relay_state/relay.env" ]]; then
    if host=$(sed -n 's/^HIVEYARD_RELAY_HOST=//p' "$relay_state/relay.env") && [[ $host =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]]; then
        origin="https://$host:8443"
    else
        origin='unknown (relay hostname unavailable)'
    fi
fi
printf '\nBuzz community     %s\nGBrain MCP         http://127.0.0.1:3131/mcp\nJaeger UI          http://127.0.0.1:16686\n' "$origin"
exit "$failed"
