#!/bin/bash
# One synthetic turn on one official subscription. Print only classified diagnostics.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
. "$root/config/buzz/runtime.sh"
. "$root/checks/output.sh"
fail() { report fail agents "$*"; exit 1; }
usage() { echo 'Usage: checks/subscription.sh [--managed] claude|codex' >&2; exit 2; }
source_label=PATH
if [[ ${1:-} == --managed ]]; then source_label=Buzz-managed; shift; fi
[[ $# == 1 ]] || usage
case "$1" in claude|codex) runtime=$1 ;; *) usage ;; esac

if [[ $runtime == claude ]]; then
    # Enumerate exported variable names only. Never echo values, even on errors.
    variables=()
    override=false
    while IFS= read -r name; do
        case "$name" in ANTHROPIC_*|CLAUDE_CODE_OAUTH_TOKEN|CLAUDE_CONFIG_DIR|CLAUDE_CODE_USE_*|CLAUDE_CODE_API_BASE_URL)
            variables+=("$name") ;; esac
        case "$name" in
            ANTHROPIC_API_KEY|ANTHROPIC_AUTH_TOKEN|ANTHROPIC_BASE_URL|ANTHROPIC_CUSTOM_HEADERS|ANTHROPIC_UNIX_SOCKET|CLAUDE_CODE_OAUTH_TOKEN|CLAUDE_CODE_API_BASE_URL)
                [[ -z ${!name} ]] || override=true ;;
            CLAUDE_CODE_USE_BEDROCK|CLAUDE_CODE_USE_VERTEX|CLAUDE_CODE_USE_FOUNDRY|CLAUDE_CODE_USE_GATEWAY|CLAUDE_CODE_USE_MANTLE|CLAUDE_CODE_USE_ANTHROPIC_AWS|CLAUDE_CODE_USE_ANTHROPIC_GOOGLE_CLOUD)
                case "${!name}" in ''|0|[Ff][Aa][Ll][Ss][Ee]) ;; *) override=true ;; esac ;;
        esac
    done < <(compgen -e | LC_ALL=C sort)
    report info agents "Claude environment names set: ${variables[*]:-none}"
    [[ $override == false ]] || fail 'Credential or provider override present. Use a shell with only the intended Claude subscription login.'
fi

if [[ $source_label == Buzz-managed ]]; then
    binary=$(managed_binary "$runtime") || fail "Buzz-managed $runtime release missing or invalid. Install in Settings → Agent setup."
    if [[ $runtime == codex ]]; then
        [[ -d "$buzz_data/codex-home" ]] || fail 'Buzz-managed Codex home missing. Open its setup in Buzz.'
        export CODEX_HOME="$buzz_data/codex-home"
    fi
else
    binary=$(command -v "$runtime") || fail "No $runtime executable on PATH."
fi
report info agents "$source_label executable $binary"
request='Sort the integers 4, 1 and 3 in ascending order and calculate their sum. Use no tools. Output exactly the comma-separated sorted integers, one space, and their sum.'
case "$runtime" in
    codex)
        codex_plan "$binary" || fail 'Sign in to Codex with ChatGPT in this runtime first.'
        args=(exec --ignore-user-config --ephemeral --sandbox read-only --disable apps
              -c 'forced_login_method="chatgpt"' -c 'model_provider="openai"' --skip-git-repo-check)
        ;;
    claude)
        claude_plan "$binary" || fail 'Claude subscription login unavailable to this executable. Check it from Terminal.app in the owner’s macOS login.'
        args=(-p --output-format text --tools '' --setting-sources '' --strict-mcp-config
              --mcp-config '{"mcpServers":{}}' --no-session-persistence)
        ;;
esac

# Keep model output, errors, account data, and incidental stderr out of shared logs.
umask 077
trial=$(mktemp -d "${TMPDIR:-/tmp}/hiveyard-subscription.XXXXXX")
trap 'rm -rf "$trial"' EXIT
if ! (cd "$trial" && "$binary" "${args[@]}" "$request" </dev/null) >"$trial/out" 2>"$trial/err"; then
    if grep -Eiq 'not logged in|not authenticated|authentication[_ ]error|unauthorized|please run /login|not signed in' "$trial/out" "$trial/err"; then
        fail "$source_label $runtime reported an authentication error during the turn. Retry from the owner’s logged-in Terminal.app."
    elif grep -Eiq 'rate.limit|usage limit|quota' "$trial/out" "$trial/err"; then
        fail "$source_label $runtime reported a usage limit."
    elif grep -Eiq 'connection|cannot connect|network|certificate|timed out' "$trial/out" "$trial/err"; then
        fail "$source_label $runtime reported a connection error."
    else fail "$source_label $runtime failed during the turn. Inspect the official runtime locally."; fi
fi
[[ $(cat "$trial/out") == '1,3,4 8' ]] || fail "$source_label $runtime returned an unexpected answer."
report pass agents "$source_label $runtime returned the expected sorted list and sum."
