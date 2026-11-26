#!/bin/bash
# Start the native Buzz pair first. Full startup adds memory and tracing.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
root=$PWD
. ./versions.lock
. checks/output.sh
. config/buzz/relay-trust.sh
case "$#:${1:-}" in
    0:|1:--full) mode=full; total=6 ;;
    1:--core) mode=core; total=3 ;;
    *) echo "Usage: $0 [--core|--full]" >&2; exit 2 ;;
esac
if ! command -v container >/dev/null; then export PATH="/opt/homebrew/bin:$PATH"; fi
relay=infra/apple-container/relay/relay.sh
state=${HIVEYARD_RELAY_STATE:-${XDG_STATE_HOME:-"$HOME/.local/state"}/hiveyard/relay}
private=${HIVEYARD_PRIVATE_DIR:-"$HOME/.hiveyard"}
app=${BUZZ_APP:-"$root/.local/Buzz.app"}
passed=0
stage=relay
begin() { stage=$1; began=$SECONDS; report step "$stage" "[$((passed+1))/$total] $2"; }
done_step() { passed=$((passed+1)); report pass "$stage" "$1  ($((SECONDS-began))s)"; }
finish() {
    local result=$?
    if (( result != 0 )); then report fail "$stage" "Startup stopped with exit $result after $passed of $total steps."; fi
}
trap finish EXIT

begin relay 'Start the private community and check TLS from the Mac and a Linux client'
if ! container system status >/dev/null 2>&1; then container system start; fi
container ls --all >/dev/null
if [[ ! -f "$state/relay.env" ]]; then
    report ask relay 'Type NEW for a fresh owner, or enter an existing owner’s lowercase hex PUBLIC key.'
    IFS= read -r owner
    if [[ "$owner" == NEW ]]; then "$relay" init-new; else "$relay" init "$owner"; fi
fi
"$relay" up
done_step 'TLS readiness from the Mac and the Linux client'

begin trust 'Verify the community certificate using macOS trust'
host=$(sed -n 's/^HIVEYARD_RELAY_HOST=//p' "$state/relay.env")
origin="https://$host:8443"
trust_status=0
relay_trust_probe "$origin" || trust_status=$?
if [[ $trust_status == 60 ]]; then
    keychain="$HOME/Library/Keychains/login.keychain-db"
    relay_trust_install_needed "$origin" "$state/root.crt" "$keychain" || exit 1
    /usr/bin/openssl x509 -in "$state/root.crt" -noout -fingerprint -sha256
    report ask trust "Trust this certificate for $host in your login keychain? [y/N]"
    IFS= read -r trust
    case "$trust" in
        [yY]|[yY][eE][sS])
            /usr/bin/security add-trusted-cert -r trustRoot -p ssl -s "$host" -k "$keychain" "$state/root.crt"
            relay_trust_probe "$origin" || { report fail trust 'macOS still cannot verify relay readiness. Inspect the hostname and login-keychain trust.'; exit 1; } ;;
        *) report skip trust 'Relay is running. Complete certificate trust before joining Buzz.'; exit 1 ;;
    esac
elif [[ $trust_status != 0 ]]; then
    report fail trust 'Inspect the reported network or HTTP error before changing certificate trust.'
    exit 1
fi
done_step "macOS verified $origin"

begin buzz 'Open the signed desktop app'
if [[ ! -d "$app" && "$app" == "$root/.local/Buzz.app" ]]; then config/buzz/fetch-desktop.sh; fi
codesign --verify --deep --strict -R='identifier "xyz.block.buzz.desktop" and anchor apple generic and certificate leaf[subject.OU] = "EYF346PHUG"' "$app"
release=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
if [[ "$release" != "$BUZZ_VERSION" ]]; then report warn buzz "Installed $release, tested $BUZZ_VERSION. Record the installed version."; fi
if pgrep -u "$(id -u)" -x Buzz >/dev/null; then
    open "$app"
    report warn buzz 'Buzz is already open with its existing environment. For native Claude traces, quit when idle and rerun --core.'
else
    . observability/claude-traces.env
    # LaunchServices needs explicit values on the first launch of this app.
    launch=()
    for key in CLAUDE_CODE_ENABLE_TELEMETRY CLAUDE_CODE_ENHANCED_TELEMETRY_BETA \
        OTEL_TRACES_EXPORTER OTEL_METRICS_EXPORTER OTEL_LOGS_EXPORTER \
        OTEL_EXPORTER_OTLP_TRACES_PROTOCOL OTEL_EXPORTER_OTLP_TRACES_ENDPOINT \
        OTEL_EXPORTER_OTLP_PROTOCOL OTEL_EXPORTER_OTLP_ENDPOINT; do
        launch+=(--env "$key=${!key}")
    done
    for key in OTEL_LOG_USER_PROMPTS OTEL_LOG_TOOL_DETAILS OTEL_LOG_TOOL_CONTENT OTEL_LOG_RAW_API_BODIES; do
        launch+=(--env "$key=")
    done
    open "${launch[@]}" "$app"
fi
done_step "Opened Buzz $release. Verify discovery in the desktop app."
printf '\n1. In Buzz choose Other options and enter %s.\n' "$origin"
printf '2. Use the matching owner identity. Create a private project-smoke room and add coordinator and builder.\n'
if [[ -f "$state/owner-key.txt" ]]; then printf '   The owner import file is %s/owner-key.txt\n' "$state"; fi
printf '3. Mention the coordinator in a thread and send the test assignment in docs/acceptance.md.\n\n'

if [[ "$mode" == full ]]; then
    memory=infra/apple-container/memory/service
    begin memory 'Check or build the pinned ARM64 image'
    if [[ ! -f "$private/gbrain-$GBRAIN_COMMIT.arm64.digest" ]] || ! container image inspect "hiveyard-gbrain:$GBRAIN_COMMIT" >/dev/null 2>&1; then
        "$memory" build
    fi
    done_step 'Image available; service startup checks the recorded digest'
    begin memory 'Start GBrain and check its endpoints'
    running=$(container ls --quiet)
    if ! grep -Fxq hiveyard-gbrain <<< "$running"; then "$memory" provision; fi
    "$memory" start
    checks/worker-reachability.sh
    done_step 'GBrain reached from the Mac and Linux client'
    begin jaeger 'Start Jaeger and deliver a synthetic span'
    observability/jaeger.sh start
    trace_id=$(checks/trace-smoke.py)
    done_step 'Synthetic span found in Jaeger'
fi
stage=inventory
checks/status.sh
printf '\n%d of %d startup steps passed.\n' "$passed" "$total"
if [[ "$mode" == full ]]; then
    printf 'Keep this synthetic trace ID for the restart check: %s\n' "$trace_id"
    printf 'Run checks/memory.py and keep its run ID and committed receipts.\n'
else
    report skip services 'Core mode. Run ./start.command --full for GBrain and Jaeger.'
fi
