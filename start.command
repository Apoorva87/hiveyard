#!/bin/bash
# Run from Finder or an owner's Terminal on the Mac.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
. ./versions.lock
if ! command -v container >/dev/null; then export PATH="/opt/homebrew/bin:$PATH"; fi

if ! container system status >/dev/null 2>&1; then container system start; fi
container ls --all >/dev/null

relay=infra/apple-container/relay/relay.sh
state=${HIVEYARD_RELAY_STATE:-${XDG_STATE_HOME:-"$HOME/.local/state"}/hiveyard/relay}
memory=infra/apple-container/memory/service
private=${HIVEYARD_PRIVATE_DIR:-"$HOME/.hiveyard"}

if [[ ! -f "$state/relay.env" ]]; then
    echo 'Enter the existing owner’s 64-character hex PUBLIC key, or type NEW to generate a dedicated local owner.'
    IFS= read -r owner
    if [[ "$owner" == NEW ]]; then "$relay" init-new; else "$relay" init "$owner"; fi
fi
"$relay" up

image="hiveyard-gbrain:$GBRAIN_COMMIT"
if [[ ! -f "$private/gbrain-$GBRAIN_COMMIT.arm64.digest" ]] || ! container image inspect "$image" >/dev/null 2>&1; then
    "$memory" build
fi
running=$(container ls --quiet)
if ! grep -Fxq hiveyard-gbrain <<< "$running"; then "$memory" provision; fi
"$memory" start
checks/worker-reachability.sh
observability/jaeger.sh start
trace_id=$(checks/trace-smoke.py)
printf 'Synthetic Jaeger trace %s. Keep this ID for the storage restart check.\n' "$trace_id"

host=$(sed -n 's/^HIVEYARD_RELAY_HOST=//p' "$state/relay.env")
origin="https://$host:8443"
trust_probe() {
    /usr/bin/curl --disable --noproxy '*' --fail --silent --max-time 8 "$origin/_readiness" -o /dev/null
}
trust_status=0
trust_probe || trust_status=$?
if [[ "$trust_status" -eq 60 ]]; then
    openssl x509 -in "$state/root.crt" -noout -fingerprint -sha256
    printf 'Trust this relay certificate for %s in your login keychain? [y/N] ' "$host"
    IFS= read -r trust
    case "$trust" in
        [yY]|[yY][eE][sS])
            security add-trusted-cert -r trustRoot -p ssl -s "$host" \
                -k "$HOME/Library/Keychains/login.keychain-db" "$state/root.crt"
            trust_probe || { echo "The Mac still cannot verify $origin." >&2; exit 1; } ;;
        *) echo 'Services are running. Complete certificate trust in the relay runbook before joining Buzz.'; exit 1 ;;
    esac
elif [[ "$trust_status" -ne 0 ]]; then
    echo "The Mac could not reach $origin (curl exit $trust_status). Check its hostname and relay readiness." >&2
    exit 1
fi
if [[ ! -d .local/Buzz.app ]]; then config/buzz/fetch-desktop.sh; fi
codesign --verify --deep --strict .local/Buzz.app
[[ $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' .local/Buzz.app/Contents/Info.plist) == "$BUZZ_VERSION" ]] || {
    echo "The staged Buzz release differs from $BUZZ_VERSION." >&2; exit 1
}
printf 'In Buzz choose Other options, enter %s, then select Use an existing key.\n' "$origin"
if [[ -f "$state/owner-key.txt" ]]; then printf 'Choose the owner file %s/owner-key.txt\n' "$state"; fi
printf 'Run checks/memory.py for the grant and promotion check. Grants are under %s/gbrain.\n' "$private"
open .local/Buzz.app
