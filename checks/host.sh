#!/bin/bash
# Read-only. Authentication status is filtered before printing.
set -uo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
. "$root/versions.lock"
failed=0
check() {
  local label=$1
  shift
  if "$@" >/dev/null 2>&1; then
    printf 'ok       %s\n' "$label"
  else
    printf 'failed   %s\n' "$label"
    failed=1
  fi
}
check 'Apple Silicon Mac' test "$(uname -sm)" = 'Darwin arm64'
container_version() { container --version | grep -Fq "version $APPLE_CONTAINER_VERSION ("; }
claude_plan() { claude auth status --json | jq -e '.loggedIn and .authMethod == "claude.ai" and .apiProvider == "firstParty"'; }
codex_plan() { codex login status 2>&1 | grep -Fq 'Logged in using ChatGPT'; }
check "Apple Container $APPLE_CONTAINER_VERSION" container_version
check 'Apple Container API ready' container ls --all
check "PATH Claude Code $HOST_CLAUDE_VERSION" test "$(claude --version 2>/dev/null)" = "$HOST_CLAUDE_VERSION (Claude Code)"
check "PATH Codex $HOST_CODEX_VERSION" test "$(codex --version 2>/dev/null)" = "codex-cli $HOST_CODEX_VERSION"
check 'Claude plan login' claude_plan
check 'Codex ChatGPT login' codex_plan
app=${BUZZ_APP:-/Applications/Buzz.app}
if [ -z "${BUZZ_APP:-}" ] && [ ! -d "$app" ]; then app="$root/.local/Buzz.app"; fi
check "Buzz desktop $BUZZ_VERSION" test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist" 2>/dev/null)" = "$BUZZ_VERSION"
check 'Buzz code signature' codesign --verify --deep --strict "$app"
for harness in claude-code codex; do
  current="$HOME/Library/Application Support/Buzz/$harness/current"
  if [ -f "$current" ] && grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' "$current"; then
    printf 'managed  %s %s\n' "$harness" "$(cat "$current")"
  else
    printf 'missing  Buzz-managed %s release\n' "$harness"
    failed=1
  fi
done
exit "$failed"
