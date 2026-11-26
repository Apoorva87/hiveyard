#!/bin/bash
# One small model turn on the selected subscription. Run each separately.
set -euo pipefail
request='Sort the integers 4, 1 and 3 in ascending order and calculate their sum. Use no tools. Output exactly the comma-separated sorted integers, one space, and their sum.'
case "${1:-}" in
  codex)
    codex login status 2>&1 | grep -Fq 'Logged in using ChatGPT' || {
      echo 'Sign in with ChatGPT using codex login first.' >&2; exit 1;
    }
    answer=$(codex exec --ignore-user-config --ephemeral --sandbox read-only \
      --disable apps -c 'forced_login_method="chatgpt"' --skip-git-repo-check "$request" </dev/null)
    ;;
  claude)
    claude auth status --json | jq -e '.loggedIn and .authMethod == "claude.ai" and .apiProvider == "firstParty"' >/dev/null || {
      echo 'Sign in to the Claude plan using claude auth login --claudeai first.' >&2; exit 1;
    }
    if ! answer=$(claude -p --output-format text --tools '' --strict-mcp-config \
      --mcp-config '{"mcpServers":{}}' --no-session-persistence "$request" </dev/null); then
      case "$answer" in
        *'Not logged in'*) echo 'Claude reports an active plan login, but this noninteractive process could not use it.' >&2 ;;
        *) echo 'The signed-in Claude CLI failed to complete the test turn.' >&2 ;;
      esac
      exit 1
    fi
    ;;
  *) echo 'Usage: checks/subscription.sh claude|codex' >&2; exit 2 ;;
esac
[[ "$answer" == '1,3,4 8' ]] || { echo 'The model returned an unexpected answer.' >&2; exit 1; }
printf 'PASS  %s returned the expected sorted list and sum using its official CLI.\n' "$1"
