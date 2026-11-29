#!/bin/bash
# Exercise agent configuration and the model-access modules with no containers,
# network or credentials. HIVEYARD_PRIVATE_DIR and HOME point into a temp dir.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"
export HIVEYARD_PRIVATE_DIR="$tmp/private"
mkdir -p "$HOME"
. "$root/agents/lib/conf.sh"
. "$root/agents/lib/auth.sh"
fail() { echo "FAIL: $*" >&2; exit 1; }
expect_in() { grep -qF -- "$1" "$2" || { cat "$2" >&2; fail "missing '$1' in $2"; }; }
expect_not_in() { ! grep -qF -- "$1" "$2" || { cat "$2" >&2; fail "unexpected '$1' in $2"; }; }
mode() { stat -f %Lp "$1" 2>/dev/null || stat -c %a "$1"; }
# run CMD...: run in a subshell, capture rc in $rc, output in $tmp/out and $tmp/err.
run() { rc=0; ( "$@" ) >"$tmp/out" 2>"$tmp/err" || rc=$?; }

# --- agent_dir and names -------------------------------------------------
[[ $(agent_dir openclaw) == "$HIVEYARD_PRIVATE_DIR/agents/openclaw" ]] || fail "agent_dir path: $(agent_dir openclaw)"
real_default=$(unset HIVEYARD_PRIVATE_DIR; agent_dir openclaw)
[[ $real_default == "$HOME/.hiveyard/agents/openclaw" ]] || fail "default dir: $real_default"

for good in openclaw ab a1 a-b "a$(printf 'b%.0s' $(seq 30))"; do
    run validate_name "$good"; [[ $rc == 0 ]] || fail "valid name refused: $good"
done
long="a$(printf 'b%.0s' $(seq 31))"
for bad in "" a A Agent "a b" "a/b" "../x" "-ab" "1ab" "ab_c" "abc.d" "caf$(printf '\303\251')" "ab"$'\n'"cd" "ab"$'\n' "$long"; do
    run validate_name "$bad"
    [[ $rc == 2 ]] || fail "name '$bad': want exit 2, got $rc"
    expect_in '^[a-z][a-z0-9-]{1,30}$' "$tmp/err"
done
[[ ! -e $HIVEYARD_PRIVATE_DIR ]] || fail "validation created $HIVEYARD_PRIVATE_DIR"
run agent_dir "Bad Name"; [[ $rc == 2 ]] || fail "agent_dir accepted a bad name"
run conf_write "Bad Name" runtime=openclaw; [[ $rc == 2 ]] || fail "conf_write accepted a bad name"
run conf_read "../x" runtime; [[ $rc == 2 ]] || fail "conf_read accepted a bad name"
run workspace_path "a/b"; [[ $rc == 2 ]] || fail "workspace_path accepted a bad name"
[[ ! -e $HIVEYARD_PRIVATE_DIR ]] || fail "a refused name created $HIVEYARD_PRIVATE_DIR"

# --- the agent directory itself ---------------------------------------------------
# It is created by add and deleted by remove --purge, and it goes into --mount values: it must
# be absolute, without ',' '=' or a control character, and not this checkout or inside it,
# however it is reached (symlinks of the parts that exist are followed).
mkdir -p "$tmp/links"
ln -s "$root" "$tmp/links/repo"                       # a symlink to the checkout
ln -s "$(dirname "$root")" "$tmp/links/repo-parent"   # a symlink to the folder holding it
mkdir -p "$tmp/links/base"; ln -s "$root/agents" "$tmp/links/base/agents"   # agents/ itself leads into it
# refused_dir LABEL BASE REASON: agent_dir refuses HIVEYARD_PRIVATE_DIR=BASE (status 2, nothing
# printed), run from $tmp
mkdir -p "$tmp/rel/agents/openclaw"
refused_dir() {
    run env HIVEYARD_PRIVATE_DIR="$2" /bin/bash -c "cd '$tmp'; set -euo pipefail; . '$root/agents/lib/conf.sh'; agent_dir openclaw"
    [[ $rc == 2 ]] || fail "agent_dir with $1: want exit 2, got $rc ($(cat "$tmp/out"))"
    [[ ! -s $tmp/out ]] || fail "agent_dir with $1 printed a path"
    expect_in "$3" "$tmp/err"
    expect_in "HIVEYARD_PRIVATE_DIR" "$tmp/err"
}
refused_dir "a relative base" "relative/dir" "is not an absolute path"
refused_dir "a relative base that exists" "rel" "is not an absolute path"
refused_dir "the checkout" "$root" "inside this checkout"
refused_dir "a folder in the checkout" "$root/docs" "inside this checkout"
refused_dir "a folder not yet made in the checkout" "$root/no/such/dir" "inside this checkout"
refused_dir "agents/ of the checkout" "$root/agents" "inside this checkout"
refused_dir "a symlink to the checkout" "$tmp/links/repo" "inside this checkout"
refused_dir "a symlink to a folder in the checkout" "$tmp/links/repo/docs/new" "inside this checkout"
refused_dir "the checkout through a symlinked parent" "$tmp/links/repo-parent/$(basename "$root")" "inside this checkout"
refused_dir "an agents/ symlink into the checkout" "$tmp/links/base" "inside this checkout"
mkdir -p "$tmp/links/base2/agents"; ln -s "$root/agents/openclaw" "$tmp/links/base2/agents/openclaw"
refused_dir "an agent directory that is a symlink into the checkout" "$tmp/links/base2" "inside this checkout"
refused_dir "a comma" "$tmp/a,b" "a comma or an '='"
refused_dir "an equals sign" "$tmp/a=b" "a comma or an '='"
refused_dir "a newline" "$tmp/a"$'\n'"b" "control character"
refused_dir "a tab" "$tmp/a"$'\t'"b" "control character"
refused_dir "a .. part" "$tmp/x/../y" "'.' or '..'"
refused_dir "a . part" "$tmp/./y" "'.' or '..'"
ln -s "$tmp/nowhere" "$tmp/links/dangling"
refused_dir "a dangling symlink" "$tmp/links/dangling" "symlink"
# Other spellings of the checkout: `pwd -P` (bash 3.2) keeps a leading // and, on a
# case-insensitive file system (APFS default), the letter case it was given, so only file
# identity (-ef) recognises them.
refused_dir "the checkout spelled with a leading //" "/$root" "inside this checkout"
refused_dir "a folder of the checkout spelled with a leading //" "/$root/docs" "inside this checkout"
upper=$(printf '%s' "$root" | tr a-z A-Z)
if [[ -d $upper && $upper -ef $root ]]; then
    refused_dir "the checkout spelled in upper case" "$upper" "inside this checkout"
    refused_dir "a folder of the checkout spelled in upper case" "$upper/DOCS" "inside this checkout"
else
    echo "note: case-sensitive file system here: the upper-case spelling of the checkout is another (absent) path, so it is not tested"
fi
# A base that contains the checkout (its parent, a folder two levels above, /) is refused too.
refused_dir "the checkout's parent" "$(dirname "$root")" "contains this checkout"
refused_dir "a folder two levels above the checkout" "$(dirname "$(dirname "$root")")" "contains this checkout"
refused_dir "the root folder" "/" "contains this checkout"
refused_dir "the checkout's parent spelled with //" "/$(dirname "$root")" "contains this checkout"
ln -s "$(dirname "$root")" "$tmp/links/parent"
refused_dir "a symlink to the checkout's parent" "$tmp/links/parent" "contains this checkout"
run env -u HIVEYARD_PRIVATE_DIR -u HOME /bin/bash -c ". '$root/agents/lib/conf.sh'; agent_dir openclaw"
[[ $rc == 2 && ! -s $tmp/out ]] || fail "agent_dir with neither HIVEYARD_PRIVATE_DIR nor HOME: rc $rc"
# accepted: an absolute folder outside the checkout, reached directly, through a symlink, or with a space
mkdir -p "$tmp/elsewhere-base"; ln -s "$tmp/elsewhere-base" "$tmp/links/fine"
for good in "$tmp/private" "$tmp/links/fine" "$tmp/with space" "$tmp/not/made/yet" "/$tmp/private"; do
    run env HIVEYARD_PRIVATE_DIR="$good" /bin/bash -c "set -euo pipefail; . '$root/agents/lib/conf.sh'; agent_dir openclaw"
    [[ $rc == 0 && $(cat "$tmp/out") == "$good/agents/openclaw" ]] || { cat "$tmp/err" >&2; fail "agent_dir refused '$good'"; }
done
[[ ! -e "$tmp/with space" && ! -e $tmp/not ]] || fail "agent_dir created a directory"
# every caller is protected: in a copy of the checkout (so a regression writes only there),
# conf_write, ensure_workspace and workspace_path create nothing when the base is in it
fake=$tmp/fakerepo
mkdir -p "$fake/agents/lib" "$fake/checks" "$fake/agents/openclaw"
cp "$root/agents/lib/conf.sh" "$root/agents/lib/narrate.sh" "$fake/agents/lib/"
cp "$root/checks/output.sh" "$fake/checks/"
printf 'source\n' > "$fake/agents/openclaw/generate.sh"
ln -s "$fake" "$tmp/links/fake"
fake_bases=("$fake|inside" "$fake/agents|inside" "$tmp/links/fake|inside" "/$fake|inside" "$tmp|contains" "/$tmp|contains")
fake_upper=$(printf '%s' "$fake" | tr a-z A-Z)
if [[ -d $fake_upper && $fake_upper -ef $fake ]]; then fake_bases+=("$fake_upper|inside"); fi
for entry in "${fake_bases[@]}"; do
    base=${entry%|*}
    for call in "conf_write openclaw runtime=openclaw desired=running" "ensure_workspace openclaw" "workspace_path openclaw" \
        "conf_read openclaw runtime" "validate_workspace openclaw"; do
        run env HIVEYARD_PRIVATE_DIR="$base" /bin/bash -c "set -euo pipefail; . '$fake/agents/lib/conf.sh'; $call"
        [[ $rc != 0 && ! -s $tmp/out ]] || fail "$call with HIVEYARD_PRIVATE_DIR=$base: rc $rc"
        expect_in "${entry##*|} this checkout" "$tmp/err"
    done
done
[[ $(cd "$fake" && find . | LC_ALL=C sort | tr '\n' ' ') == ". ./agents ./agents/lib ./agents/lib/conf.sh ./agents/lib/narrate.sh ./agents/openclaw ./agents/openclaw/generate.sh ./checks ./checks/output.sh " ]] ||
    fail "a refused base changed the checkout copy: $(cd "$fake" && find . | tr '\n' ' ')"
[[ ! -e $tmp/agents ]] || fail "a refused base above the checkout copy got an agents folder"
# positive control: a sibling folder of the checkout copy works and leaves the copy alone
run env HIVEYARD_PRIVATE_DIR="$tmp/fake-sibling" /bin/bash -c "set -euo pipefail; . '$fake/agents/lib/conf.sh'; conf_write openclaw runtime=openclaw; ensure_workspace openclaw"
[[ $rc == 0 && -f $tmp/fake-sibling/agents/openclaw/agent.conf && -d $tmp/fake-sibling/agents/openclaw/workspace ]] ||
    { cat "$tmp/err" >&2; fail "a sibling of the checkout copy was refused"; }
[[ $(cd "$fake" && find . | wc -l | tr -d ' ') == 9 ]] || fail "the sibling base changed the checkout copy"

# --- conf round trip and modes ----------------------------------------------
conf_write openclaw runtime=openclaw auth=subscription container=hiveyard-agent-openclaw room_uuid=0123-abcd desired=running
f=$(agent_dir openclaw)/agent.conf
[[ $(mode "$f") == 600 ]] || fail "agent.conf mode $(mode "$f")"
[[ $(mode "$(agent_dir openclaw)") == 700 ]] || fail "agent dir mode $(mode "$(agent_dir openclaw)")"
for kv in runtime=openclaw auth=subscription container=hiveyard-agent-openclaw room_uuid=0123-abcd desired=running; do
    [[ $(conf_read openclaw "${kv%%=*}") == "${kv#*=}" ]] || fail "round trip ${kv%%=*}"
done
conf_write openclaw desired=stopped
[[ $(conf_read openclaw desired) == stopped ]] || fail "update desired"
[[ $(conf_read openclaw room_uuid) == 0123-abcd ]] || fail "update dropped another key"
[[ $(mode "$f") == 600 ]] || fail "agent.conf mode after update $(mode "$f")"
conf_write openclaw container=a=b
[[ $(conf_read openclaw container) == a=b ]] || fail "value containing ="
conf_write openclaw container=
[[ -z $(conf_read openclaw container) ]] || fail "empty value"
run conf_read openclaw room_uuid; [[ $rc == 0 ]] || fail "conf_read of a set key failed"
rm "$f"; run conf_read openclaw runtime; [[ $rc != 0 && -z $(cat "$tmp/out") ]] || fail "conf_read with no file"

# --- refusals leave the file untouched ---------------------------------------
conf_write openclaw runtime=openclaw desired=running
before=$(cat "$f")
run conf_write openclaw "runtime=a"$'\n'"auth=evil"; [[ $rc == 2 ]] || fail "newline value: want 2, got $rc"
run conf_write openclaw "runtime=a"$'\r'"b"; [[ $rc == 2 ]] || fail "carriage return value: want 2, got $rc"
run conf_write openclaw runtime=ok password=hunter2; [[ $rc == 2 ]] || fail "unknown key accepted"
expect_not_in hunter2 "$tmp/out"; expect_not_in hunter2 "$tmp/err"
run conf_write openclaw desired=maybe; [[ $rc == 2 ]] || fail "bad desired accepted"
run conf_write openclaw noequals; [[ $rc == 2 ]] || fail "KEY without = accepted"
run conf_read openclaw password; [[ $rc == 2 ]] || fail "unknown key read accepted"
[[ $(cat "$f") == "$before" ]] || fail "a refused write changed agent.conf"
[[ $(conf_read openclaw desired) == running ]] || fail "desired changed by refused write"
leftover=$(find "$(agent_dir openclaw)" -name '*.tmp*' -o -name '.agent.conf*' | wc -l | tr -d ' ')
[[ $leftover == 0 ]] || fail "temp files left behind"

# the desktop setting accepts only yes and no
run conf_write openclaw desktop=maybe; [[ $rc == 2 ]] || fail "bad desktop accepted"
run conf_write openclaw desktop=YES; [[ $rc == 2 ]] || fail "desktop=YES accepted"
run conf_write openclaw desktop=; [[ $rc == 2 ]] || fail "empty desktop accepted"
conf_write openclaw desktop=yes; [[ $(conf_read openclaw desktop) == yes ]] || fail "desktop=yes not stored"
conf_write openclaw desktop=no; [[ $(conf_read openclaw desktop) == no ]] || fail "desktop=no not stored"
# the siblings setting accepts only yes and no; allow_from only comma-separated 64-hex keys
run conf_write openclaw siblings=maybe; [[ $rc == 2 ]] || fail "bad siblings accepted"
run conf_write openclaw siblings=; [[ $rc == 2 ]] || fail "empty siblings accepted"
conf_write openclaw siblings=yes; [[ $(conf_read openclaw siblings) == yes ]] || fail "siblings=yes not stored"
k1=$(printf 'a%.0s' {1..64}); k2=$(printf 'b%.0s' {1..64})
for bad in "" "${k1%?}" "${k1}0" "$(printf %s "$k1" | tr a-f A-F)" "$k1," ",$k1" "$k1,,$k2" "$k1 $k2" "$k1;$k2"; do
    run conf_write openclaw "allow_from=$bad"; [[ $rc == 2 ]] || fail "allow_from '$bad' accepted"
done
conf_write openclaw "allow_from=$k1,$k2"; [[ $(conf_read openclaw allow_from) == "$k1,$k2" ]] || fail "allow_from not stored"
conf_write openclaw siblings=no; [[ $(conf_read openclaw siblings) == no ]] || fail "siblings=no not stored"
# dm_channel: a lowercase UUID or none
for bad in "" "not-a-uuid" "BDA159BB-4CAF-4261-ABF6-AFDED6AA0324" "bda159bb-4caf-4261-abf6-afded6aa0324x" "off"; do
    run conf_write openclaw "dm_channel=$bad"; [[ $rc == 2 ]] || fail "dm_channel '$bad' accepted"
done
conf_write openclaw dm_channel=bda159bb-4caf-4261-abf6-afded6aa0324; [[ $(conf_read openclaw dm_channel) == bda159bb-4caf-4261-abf6-afded6aa0324 ]] || fail "dm_channel not stored"
conf_write openclaw dm_channel=none; [[ $(conf_read openclaw dm_channel) == none ]] || fail "dm_channel=none not stored"

# --- a hostile agent.conf is parsed, never sourced -----------------------------
pwn="$tmp/pwned"
cat > "$f" <<CONF
runtime=\$(touch $pwn)
auth=subscription; touch $pwn
container=\`touch $pwn\`
\$(touch $pwn)=x
room_uuid=ok
desired=running
password=secret-should-be-ignored
CONF
chmod 600 "$f"
[[ $(conf_read openclaw runtime) == "\$(touch $pwn)" ]] || fail "injected value not returned literally"
[[ $(conf_read openclaw auth) == "subscription; touch $pwn" ]] || fail "auth value not literal"
[[ $(conf_read openclaw container) == "\`touch $pwn\`" ]] || fail "backtick value not literal"
[[ $(conf_read openclaw room_uuid) == ok ]] || fail "good key after hostile lines"
[[ ! -e $pwn ]] || fail "agent.conf content was executed"
conf_write openclaw desired=stopped
[[ ! -e $pwn ]] || fail "rewriting executed agent.conf content"
grep -q password "$f" && fail "unknown key survived a rewrite" || true

# --- workspace -------------------------------------------------------------
ws=$(workspace_path openclaw)
[[ $ws == "$(agent_dir openclaw)/workspace" ]] || fail "workspace_path: $ws"
run validate_workspace openclaw; [[ $rc != 0 ]] || fail "missing workspace accepted"
ensure_workspace openclaw
[[ $(mode "$ws") == 700 ]] || fail "created workspace mode $(mode "$ws")"
run validate_workspace openclaw; [[ $rc == 0 ]] || { cat "$tmp/err" >&2; fail "good workspace refused"; }
chmod 755 "$ws"
run validate_workspace openclaw; [[ $rc == 0 ]] || fail "validate_workspace must not assert a mode"
chmod 700 "$ws"
# symlink workspace
mkdir "$tmp/elsewhere"; rmdir "$ws"; ln -s "$tmp/elsewhere" "$ws"
run validate_workspace openclaw; [[ $rc != 0 ]] || fail "symlink workspace accepted"
expect_in symlink "$tmp/err"
run ensure_workspace openclaw; [[ $rc != 0 ]] || fail "ensure_workspace accepted a symlink"
rm "$ws"
# a regular file
: > "$ws"
run validate_workspace openclaw; [[ $rc != 0 ]] || fail "file workspace accepted"
rm "$ws"
# $HOME, and the repo checkout
mkdir "$ws"
run env HOME="$ws" bash -c ". '$root/agents/lib/conf.sh'; validate_workspace openclaw"
[[ $rc != 0 ]] || fail "workspace equal to HOME accepted"
# the same folder spelled differently (a leading //; upper case where the file system ignores case)
home_variants=("/$ws")
ws_upper=$(printf '%s' "$ws" | tr a-z A-Z)
if [[ -d $ws_upper && $ws_upper -ef $ws ]]; then home_variants+=("$ws_upper"); fi
for h in "${home_variants[@]}"; do
    run env HOME="$h" bash -c ". '$root/agents/lib/conf.sh'; validate_workspace openclaw"
    [[ $rc != 0 ]] || fail "workspace equal to HOME spelled as '$h' accepted"
    expect_in "workspace is the home directory" "$tmp/err"
done
physws=$(cd "$ws" && pwd -P)
run bash -c ". '$root/agents/lib/conf.sh'; CONF_REPO_ROOT='$physws'; validate_workspace openclaw"
[[ $rc != 0 ]] || fail "workspace equal to the repo accepted"
# agent_dir itself is a symlink to somewhere else: workspace is not where agent_dir says
mv "$(agent_dir openclaw)" "$tmp/moved"; ln -s "$tmp/moved" "$(agent_dir openclaw)"
run validate_workspace openclaw; [[ $rc != 0 ]] || fail "workspace under a symlinked agent dir accepted"
rm "$(agent_dir openclaw)"; mv "$tmp/moved" "$(agent_dir openclaw)"
run validate_workspace openclaw; [[ $rc == 0 ]] || fail "restored workspace refused"

# --- auth modules ----------------------------------------------------------------
run auth_load bogus; [[ $rc == 2 ]] || fail "unknown mode: want 2, got $rc"
for m in subscription apikey local; do expect_in "$m" "$tmp/err"; done
run auth_load "../x"; [[ $rc == 2 ]] || fail "path-like mode: want 2, got $rc"
run auth_load ""; [[ $rc == 2 ]] || fail "empty mode: want 2, got $rc"
for m in apikey local; do
    run auth_load "$m"; [[ $rc == 3 ]] || fail "$m: want 3, got $rc"
    expect_in "not implemented in stage 1" "$tmp/err"
    run bash -c ". '$root/agents/lib/auth.sh'; auth_load $m || true; auth_prepare x; "
    [[ $rc == 3 ]] || fail "$m auth_prepare: want 3, got $rc"
done

run auth_load subscription; [[ $rc == 0 ]] || fail "subscription load: $rc"
auth_load subscription
for fn in auth_prepare auth_login auth_login_hosts auth_egress_hosts; do declare -F "$fn" >/dev/null || fail "$fn not defined"; done
# the login output may name only the sign-in host verified live; the later egress list is separate
[[ $(auth_login_hosts) == "auth.openai.com" ]] || fail "login hosts: $(auth_login_hosts)"
[[ $(auth_egress_hosts) == "auth.openai.com chatgpt.com api.openai.com" ]] || fail "egress hosts: $(auth_egress_hosts)"
for m in apikey local; do
    run bash -c ". '$root/agents/lib/auth.sh'; auth_load $m || true; auth_login_hosts"
    [[ $rc == 3 && ! -s $tmp/out ]] || fail "$m auth_login_hosts: want 3 and no hosts, got $rc"
done

# honesty text, and no secret in any output; container is a stub on PATH
mkdir "$tmp/bin"
cat > "$tmp/bin/container" <<STUB
#!/bin/bash
printf '%s\0' "\$@" > "$tmp/container.argv"
echo "Open https://auth.example/device and enter code ABCD-1234"
STUB
chmod +x "$tmp/bin/container"
conf_write openclaw auth=subscription container=hiveyard-agent-openclaw
fake_tok='tok-FAKE-0123456789'
run env PATH="$tmp/bin:$PATH" OPENAI_API_KEY="$fake_tok" bash -c ". '$root/agents/lib/auth.sh'; auth_load subscription; auth_prepare openclaw; auth_login openclaw"
[[ $rc == 0 ]] || { cat "$tmp/err" >&2; fail "subscription prepare/login failed: $rc"; }
for needle in "state volume" "readable by any process" "Time Machine" "dedicated ChatGPT account" "egress"; do
    expect_in "$needle" "$tmp/err"
done
expect_in "grant:" "$tmp/err"
expect_in "ABCD-1234" "$tmp/out"
for o in out err; do expect_not_in "$fake_tok" "$tmp/$o"; done
tr '\0' ' ' < "$tmp/container.argv" | grep -q 'exec .*hiveyard-agent-openclaw openclaw models auth login --provider openai --device-code' || fail "login argv: $(tr '\0' ' ' < "$tmp/container.argv")"
tr '\0' ' ' < "$tmp/container.argv" | grep -qF -- "$fake_tok" && fail "token in container argv" || true

# Under set -u (the CLI's mode) an empty optional-argument array must not abort,
# with and without a container user; and conf_write with no keys must not either.
conf_write openclaw container=hiveyard-agent-openclaw
run env -u AGENT_RUN_USER PATH="$tmp/bin:$PATH" /bin/bash -c "set -euo pipefail; . '$root/agents/lib/auth.sh'; auth_load subscription; auth_login openclaw"
[[ $rc == 0 ]] || { cat "$tmp/err" >&2; fail "auth_login under set -u without AGENT_RUN_USER: $rc"; }
# the exact argv: no -i or -t (the device-code flow needs no terminal)
[[ $(tr '\0' ' ' < "$tmp/container.argv") == "exec hiveyard-agent-openclaw openclaw models auth login --provider openai --device-code " ]] ||
    fail "argv without user: $(tr '\0' ' ' < "$tmp/container.argv")"
run env AGENT_RUN_USER=1000:1000 PATH="$tmp/bin:$PATH" /bin/bash -c "set -euo pipefail; . '$root/agents/lib/auth.sh'; auth_load subscription; auth_login openclaw"
[[ $rc == 0 ]] || fail "auth_login under set -u with AGENT_RUN_USER: $rc"
[[ $(tr '\0' ' ' < "$tmp/container.argv") == "exec --user 1000:1000 hiveyard-agent-openclaw openclaw models auth login --provider openai --device-code " ]] ||
    fail "argv with user: $(tr '\0' ' ' < "$tmp/container.argv")"
run /bin/bash -c "set -euo pipefail; . '$root/agents/lib/conf.sh'; conf_write openclaw"
[[ $rc == 0 ]] || { cat "$tmp/err" >&2; fail "conf_write with no keys under set -u: $rc"; }

# login with no recorded container refuses
conf_write openclaw container=
run env PATH="$tmp/bin:$PATH" bash -c ". '$root/agents/lib/auth.sh'; auth_load subscription; auth_login openclaw"
[[ $rc != 0 ]] || fail "login with no container accepted"

[[ -z $(ls "$HOME") ]] || fail "test touched HOME"
echo "PASS: test_conf.sh"
