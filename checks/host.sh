#!/bin/bash
# Read-only. Report subscription state without account identifiers.
set -uo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
. "$root/versions.lock"
. "$root/config/buzz/runtime.sh"
. "$root/checks/output.sh"
failed=0
check() {
    local label=$1
    shift
    if "$@" >/dev/null 2>&1; then report pass host "$label"
    else report fail host "$label"; failed=1; fi
}
check 'Apple Silicon Mac' test "$(uname -sm)" = 'Darwin arm64'
container_version() { [[ $(container --version) == *"version $APPLE_CONTAINER_VERSION ("* ]]; }
check "Apple Container $APPLE_CONTAINER_VERSION" container_version
check 'Apple Container API ready' container ls --all

path_version() {
    local name=$1 expected=$2 actual
    if ! actual=$("$name" --version 2>/dev/null); then
        report warn host "PATH $name unavailable"
    elif [[ "$actual" != "$expected" ]]; then
        if [[ $actual =~ [0-9]+\.[0-9]+\.[0-9]+ ]]; then
            report warn host "PATH $name reports ${BASH_REMATCH[0]} (recorded $expected)"
        else report warn host "PATH $name version output differs from $expected"; fi
    else report pass host "PATH $expected"; fi
}
path_version claude "$HOST_CLAUDE_VERSION (Claude Code)"
path_version codex "codex-cli $HOST_CODEX_VERSION"
if command -v claude >/dev/null; then check 'PATH Claude subscription login' claude_plan claude; fi
if command -v codex >/dev/null; then check 'PATH Codex ChatGPT login' codex_plan codex; fi

app=${BUZZ_APP:-"$root/.local/Buzz.app"}
if [[ -d $app ]]; then
    version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist" 2>/dev/null)
    if [[ $version == "$BUZZ_VERSION" ]]; then report pass host "Buzz desktop $version"
    else report warn host "Buzz app version differs from $BUZZ_VERSION at $app"; fi
    check 'Buzz signature, publisher and bundle identity' codesign --verify --deep --strict \
        -R='identifier "xyz.block.buzz.desktop" and anchor apple generic and certificate leaf[subject.OU] = "EYF346PHUG"' "$app"
else
    report fail host "Buzz app missing at $app"; failed=1
fi
for runtime in claude codex; do
    if ! binary=$(managed_binary "$runtime"); then
        report fail host "Buzz-managed $runtime release missing or invalid. Install it in Buzz Agent setup."
        failed=1
        continue
    fi
    report pass host "Buzz-managed $runtime executable $binary"
    if [[ $runtime == claude ]]; then check 'Managed Claude subscription login' claude_plan "$binary"
    elif [[ -d "$buzz_data/codex-home" ]]; then
        CODEX_HOME="$buzz_data/codex-home" check 'Managed Codex ChatGPT login' codex_plan "$binary"
    else report fail host 'Buzz-managed Codex home missing'; failed=1; fi
done
exit "$failed"
