# Sourced by the Mac checks. These paths follow the packaged v1.0.6 harness launchers.
buzz_data="$HOME/Library/Application Support/Buzz"
managed_binary() {
    local runtime=$1 dir release suffix
    case "$runtime" in
        claude) dir="$buzz_data/claude-code"; suffix=claude ;;
        codex)  dir="$buzz_data/codex"; suffix=bin/codex ;;
        *) return 1 ;;
    esac
    [[ -f "$dir/current" ]] || return 1
    release=$(cat "$dir/current") || return 1
    [[ $release =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && -x "$dir/$release/$suffix" ]] || return 1
    printf '%s\n' "$dir/$release/$suffix"
}

claude_plan() {
    "$1" auth status --json 2>/dev/null | jq -e '
        .loggedIn == true and .authMethod == "claude.ai" and .apiProvider == "firstParty"
        and (.subscriptionType == "max" or .subscriptionType == "pro"
             or .subscriptionType == "team" or .subscriptionType == "enterprise")
    ' >/dev/null
}

codex_plan() {
    local status
    status=$("$1" login status 2>&1) && [[ $status == *"Logged in using ChatGPT"* ]]
}
