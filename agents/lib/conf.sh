#!/bin/bash
# Per-agent configuration. An agent lives in ${HIVEYARD_PRIVATE_DIR:-$HOME/.hiveyard}/agents/NAME/.
# agent.conf is plain KEY=VALUE text that is parsed against a fixed key list and
# never sourced. It holds no secrets.
#
#   validate_name VALUE        exit 2 unless VALUE matches ^[a-z][a-z0-9-]{1,30}$
#   agents_root                print ${HIVEYARD_PRIVATE_DIR:-$HOME/.hiveyard}/agents; status 2
#                              (after a fail line) unless conf_safe_dir accepts it
#   agent_dir NAME             print the agent's directory; exit 2 unless NAME is valid and
#                              conf_safe_dir accepts agents_root and the directory itself
#   conf_safe_dir DIR          refuse a directory that is relative, has a . or .. part, a comma,
#                              an = or a control character, lies in this checkout or contains it
#   conf_within DIR TOP        DIR is TOP or inside it, by file identity (-ef), not by spelling
#   conf_write NAME KEY=VAL... merge keys into agent.conf (0600), refuse bad input
#   conf_read NAME KEY         print one value; status 1 when unset
#   workspace_path NAME        print agent_dir/workspace
#   ensure_workspace NAME      create the workspace (0700) if missing, then validate it
#   validate_workspace NAME    refuse unless it is a real, owned directory at that exact path
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/agents/lib/narrate.sh"

CONF_REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
CONF_NAME_PATTERN='^[a-z][a-z0-9-]{1,30}$'
CONF_KEYS="runtime auth container room_uuid desired desktop siblings allow_from dm_channel bot_pubkey"

validate_name() {
    local value=${1-}
    local LC_ALL=C
    if [[ $value =~ $CONF_NAME_PATTERN ]]; then return 0; fi
    report fail agent "invalid agent name '$(narrate_clean "$value")': names must match $CONF_NAME_PATTERN" >&2
    exit 2
}

# conf_within DIR TOP: DIR (an existing folder) is TOP or inside it. Compared by file identity
# (-ef: same device and inode) for DIR's physical path and each folder above it up to /, never
# by string: bash 3.2's `pwd -P` keeps a leading // and, on a case-insensitive file system
# (the APFS default), the letter case it was given, so a string comparison misses those
# spellings of the same folder. Status 1 when not, or when DIR cannot be entered.
conf_within() {
    local q
    q=$(cd "$1" 2>/dev/null && pwd -P) || return 1
    while :; do
        if [[ $q -ef $2 ]]; then return 0; fi
        [[ $q != / && -n $q ]] || return 1
        q=${q%/*}
        [[ -n $q ]] || q=/
    done
}

# An agent directory is created by `agent add`, deleted whole by `agent remove --purge`, and
# interpolated into comma-separated --mount values. So it must be an absolute path with no `.`
# or `..` part, no `,` or `=` and no control character; it must not be this checkout or inside
# it, judged on the deepest part of it that exists (the rest is still to be created) with
# conf_within; and, when it exists, it must not contain the checkout (conf_within the other way
# round), so that a purge can never delete a tree holding the checkout. A part that is a symlink
# to nothing is refused. Status 1, after one fail line, when DIR is refused.
conf_safe_dir() {
    local dir=${1-} p why="" LC_ALL=C
    if [[ $dir != /* ]]; then why="is not an absolute path"
    elif [[ $dir == *[[:cntrl:]]* ]]; then why="contains a control character"
    elif [[ $dir == *[,=]* ]]; then why="contains a comma or an '=' (agent directories go into --mount values)"
    elif [[ $dir/ == */./* || $dir/ == */../* ]]; then why="has a '.' or '..' part"
    else
        p=$dir
        while [[ ! -d $p ]]; do
            if [[ -L $p ]]; then why="goes through a symlink to nothing or to a file ($p)"; break; fi
            if [[ $p != */* ]]; then why="is not an absolute path"; break; fi
            p=${p%/*}
            [[ -n $p ]] || p=/
        done
        if [[ -n $why ]]; then :
        elif [[ ! -x $p ]]; then why="cannot be resolved ($p cannot be entered)"
        elif conf_within "$p" "$CONF_REPO_ROOT"; then why="is inside this checkout ($CONF_REPO_ROOT)"
        elif [[ -d $dir ]] && conf_within "$CONF_REPO_ROOT" "$dir"; then why="contains this checkout ($CONF_REPO_ROOT)"
        fi
    fi
    [[ -n $why ]] || return 0
    report fail agent "agent directory '$(narrate_clean "$dir")' $why; refused, nothing was created or deleted. Set HIVEYARD_PRIVATE_DIR (default ~/.hiveyard) to an absolute folder that is neither in this checkout nor above it." >&2
    return 1
}

# The base itself is checked too, so that it cannot be a folder above the checkout.
agents_root() {
    local base=${HIVEYARD_PRIVATE_DIR:-${HOME:+$HOME/.hiveyard}}
    if [[ -z $base ]]; then
        report fail agent "neither HIVEYARD_PRIVATE_DIR nor HOME is set, so there is no agent directory; refused, nothing was created or deleted" >&2
        return 2
    fi
    conf_safe_dir "$base" && conf_safe_dir "$base/agents" || return 2
    printf '%s\n' "$base/agents"
}

agent_dir() {
    local root
    validate_name "${1-}" || exit $?
    root=$(agents_root) || exit 2
    conf_safe_dir "$root/$1" || exit 2
    printf '%s\n' "$root/$1"
}

conf_key_ok() {
    local k
    for k in $CONF_KEYS; do [[ $k == "$1" ]] && return 0; done
    return 1
}

# Value rules per key; every value must also be a single line without control characters.
conf_value_ok() {
    local key=$1 value=$2
    if [[ $value == *[[:cntrl:]]* ]]; then
        report fail agent "agent.conf value for '$key' contains a control character or newline; refused"
        return 1
    fi
    if [[ $key == desired && $value != running && $value != stopped ]]; then
        report fail agent "agent.conf desired must be 'running' or 'stopped'"
        return 1
    fi
    if [[ $key == desktop && $value != yes && $value != no ]]; then
        report fail agent "agent.conf desktop must be 'yes' or 'no'"
        return 1
    fi
    if [[ $key == bot_pubkey && ! $value =~ ^[0-9a-f]{64}$ ]]; then
        report fail agent "expected a 64-hex bot public key"
        return 1
    fi
    if [[ $key == siblings && $value != yes && $value != no ]]; then
        report fail agent "agent.conf siblings must be 'yes' or 'no'"
        return 1
    fi
    # allow_from: one or more comma-separated public keys, each 64 lowercase hex characters.
    if [[ $key == allow_from ]] && ! (LC_ALL=C; [[ $value =~ ^[0-9a-f]{64}(,[0-9a-f]{64})*$ ]]); then
        report fail agent "agent.conf allow_from must be comma-separated public keys of 64 lowercase hex characters"
        return 1
    fi
    # dm_channel: the owner's DM with the bot, a lowercase UUID, or none.
    if [[ $key == dm_channel && $value != none ]] &&
        ! (LC_ALL=C; [[ $value =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]); then
        report fail agent "agent.conf dm_channel must be a lowercase channel UUID or 'none'"
        return 1
    fi
}

conf_read() {
    local dir file key=${2-} line k v found=1 result=""
    dir=$(agent_dir "${1-}") || return $?
    if ! conf_key_ok "$key"; then
        report fail agent "unknown agent.conf key '$(narrate_clean "$key")'; keys: $CONF_KEYS"
        return 2
    fi
    file=$dir/agent.conf
    [[ -f $file ]] || return 1
    while IFS= read -r line || [[ -n $line ]]; do
        k=${line%%=*}
        [[ $line == *=* && $k == "$key" ]] || continue
        v=${line#*=}
        result=$v
        found=0
    done < "$file"
    [[ $found == 0 ]] || return 1
    printf '%s\n' "$result"
}

conf_write() {
    local name=${1-} dir file tmp arg k v key line
    dir=$(agent_dir "$name") || return $?
    shift || true
    local -a setkeys=() setvals=()
    for arg in "$@"; do
        if [[ $arg != *=* ]]; then
            report fail agent "conf_write expects KEY=VALUE, got '$(narrate_clean "$arg")'"
            return 2
        fi
        k=${arg%%=*}
        v=${arg#*=}
        if ! conf_key_ok "$k"; then
            report fail agent "unknown agent.conf key '$(narrate_clean "$k")'; keys: $CONF_KEYS"
            return 2
        fi
        conf_value_ok "$k" "$v" || return 2
        setkeys+=("$k"); setvals+=("$v")
    done
    file=$dir/agent.conf
    (umask 077; mkdir -p "$dir")
    chmod 700 "$dir"
    tmp=$(umask 077; mktemp "$dir/.agent.conf.XXXXXX")
    for key in $CONF_KEYS; do
        local i value="" have=0
        # existing value first, a new one overrides it
        if value=$(conf_read "$name" "$key" 2>/dev/null); then have=1; else value=""; fi
        for i in "${!setkeys[@]}"; do
            if [[ ${setkeys[$i]} == "$key" ]]; then value=${setvals[$i]}; have=1; fi
        done
        if [[ $have == 1 ]]; then printf '%s=%s\n' "$key" "$value" >> "$tmp"; fi
    done
    chmod 600 "$tmp"
    mv -f "$tmp" "$file"
}

workspace_path() {
    local dir
    dir=$(agent_dir "${1-}") || return $?
    printf '%s\n' "$dir/workspace"
}

conf_owner_uid() { stat -f %u "$1" 2>/dev/null || stat -c %u "$1"; }

# The workspace is exactly agent_dir/workspace: a real directory (not a symlink,
# and not reached through one), owned by this user, and neither $HOME nor the
# repo checkout. No mode is asserted here.
validate_workspace() {
    local name=${1-} dir ws real realdir
    dir=$(agent_dir "$name") || return $?
    ws=$dir/workspace
    if [[ -L $ws ]]; then
        report fail workspace "$ws is a symlink; refused"; return 1
    fi
    if [[ ! -e $ws ]]; then
        report fail workspace "$ws does not exist"; return 1
    fi
    if [[ ! -d $ws ]]; then
        report fail workspace "$ws is not a directory"; return 1
    fi
    if [[ -L $dir ]] || [[ -L $(dirname "$dir") ]]; then
        report fail workspace "$dir is reached through a symlink; refused"; return 1
    fi
    real=$(cd "$ws" && pwd -P)
    realdir=$(cd "$dir" && pwd -P)
    if [[ $real != "$realdir/workspace" ]]; then
        report fail workspace "$ws does not resolve to $realdir/workspace; refused"; return 1
    fi
    if [[ $(conf_owner_uid "$ws") != "$(id -u)" ]]; then
        report fail workspace "$ws is not owned by the current user; refused"; return 1
    fi
    # by file identity, not spelling (see conf_within)
    if [[ -n ${HOME-} && $ws -ef $HOME ]]; then
        report fail workspace "workspace is the home directory; refused"; return 1
    fi
    if conf_within "$ws" "$CONF_REPO_ROOT"; then
        report fail workspace "workspace is the repo checkout or inside it; refused"; return 1
    fi
}

ensure_workspace() {
    local ws dir
    ws=$(workspace_path "${1-}") || return $?
    dir=$(dirname "$ws")
    if [[ ! -e $ws && ! -L $ws ]]; then
        (umask 077; mkdir -p "$dir")
        (umask 077; mkdir "$ws")
        chmod 700 "$dir" "$ws"
    fi
    validate_workspace "$1"
}
