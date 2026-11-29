#!/bin/bash
# Exercise agents/openclaw/genkey.mjs and generate.sh with no containers, network or
# credentials. HOME, HIVEYARD_PRIVATE_DIR and HIVEYARD_RELAY_STATE point into a temp
# dir; the real ~/.hiveyard and ~/.local/state are never read or written.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
fail() { echo "FAIL: $*" >&2; exit 1; }
for tool in node jq openssl; do
    command -v "$tool" >/dev/null 2>&1 || fail "$tool is required to run this test; install it and rerun"
done
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"
export HIVEYARD_PRIVATE_DIR="$tmp/private"
export HIVEYARD_RELAY_STATE="$tmp/relay"
unset XDG_STATE_HOME
mkdir -p "$HOME" "$HIVEYARD_RELAY_STATE"
genkey=$root/agents/openclaw/genkey.mjs
generate=$root/agents/openclaw/generate.sh
mode_of() { stat -f %Lp "$1" 2>/dev/null || stat -c %a "$1"; }
want_mode() { [[ $(mode_of "$1") == "$2" ]] || fail "$1 has mode $(mode_of "$1"), wanted $2"; }
# run CMD...: capture rc in $rc, output in $tmp/out and $tmp/err.
run() { rc=0; "$@" >"$tmp/out" 2>"$tmp/err" || rc=$?; }
no_stderr() { [[ ! -s $tmp/err ]] || { cat "$tmp/err" >&2; fail "stderr not empty"; }; }

# =============================== genkey.mjs ====================================
state=$tmp/state
mkdir "$state"
run node "$genkey" "$state"
[[ $rc == 0 ]] || { cat "$tmp/err" >&2; fail "genkey failed: $rc"; }
no_stderr
pub=$(cat "$tmp/out")
[[ $pub =~ ^[0-9a-f]{64}$ ]] || fail "genkey stdout is not exactly a 64-hex public key: '$pub'"
[[ $(wc -l < "$tmp/out" | tr -d ' ') == 1 ]] || fail "genkey printed more than one line"
key=$state/secrets/buzz.key
want_mode "$state/secrets" 700
want_mode "$key" 600
[[ $(cat "$key") =~ ^[0-9a-f]{64}$ ]] || fail "key file is not 64 lowercase hex"
[[ $(wc -c < "$key" | tr -d ' ') == 65 ]] || fail "key file is not 64 hex plus a newline"
priv=$(cat "$key")
grep -qF "$priv" "$tmp/out" "$tmp/err" && fail "genkey printed the private key"
# The printed value is really the x-only public key of the stored private key.
derived=$(node -e '
const c=require("crypto"),e=c.createECDH("secp256k1");
e.setPrivateKey(Buffer.from(require("fs").readFileSync(process.argv[1],"utf8").trim(),"hex"));
console.log(e.getPublicKey(null,"compressed").subarray(1).toString("hex"));' "$key")
[[ $derived == "$pub" ]] || fail "printed key $pub is not the public key of the stored private key"

# Rerun: same public key, file untouched (content, inode, mtime).
before=$(cat "$key"; stat -f '%i %m' "$key" 2>/dev/null || stat -c '%i %Y' "$key")
sleep 1
run node "$genkey" "$state"
[[ $rc == 0 ]] || { cat "$tmp/err" >&2; fail "genkey rerun failed: $rc"; }
no_stderr
[[ $(cat "$tmp/out") == "$pub" ]] || fail "rerun printed a different public key"
after=$(cat "$key"; stat -f '%i %m' "$key" 2>/dev/null || stat -c '%i %Y' "$key")
[[ $before == "$after" ]] || fail "rerun modified the key file"

# Refusals: each exits 1, names the problem, never prints the key content, never alters the file.
refuse() { # refuse LABEL STATE_DIR
    run node "$genkey" "$2"
    [[ $rc == 1 ]] || fail "$1: exit $rc, wanted 1"
    [[ ! -s $tmp/out ]] || fail "$1: printed to stdout on refusal"
    [[ -s $tmp/err ]] || fail "$1: no refusal message"
    ! grep -qiE '[0-9a-f]{32}' "$tmp/err" || fail "$1: the message contains key-like content"
}
mkkey() { rm -rf "$tmp/s"; mkdir -p "$tmp/s/secrets"; chmod 700 "$tmp/s/secrets"; }
secretish=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
mkkey; printf '%s\n' "$secretish" > "$tmp/s/secrets/buzz.key"; chmod 600 "$tmp/s/secrets/buzz.key"
refuse "uppercase hex" "$tmp/s"
! grep -qF "$secretish" "$tmp/err" || fail "uppercase hex: the message echoes the file content"
mkkey; printf '%s\n' abcd > "$tmp/s/secrets/buzz.key"; refuse "short key" "$tmp/s"
mkkey; printf '%s%s\n' "$priv" 00 > "$tmp/s/secrets/buzz.key"; refuse "long key" "$tmp/s"
mkkey; : > "$tmp/s/secrets/buzz.key"; refuse "empty key" "$tmp/s"
mkkey; printf '%s\n' "$priv" > "$tmp/target"; ln -s "$tmp/target" "$tmp/s/secrets/buzz.key"; refuse "symlink" "$tmp/s"
[[ -L $tmp/s/secrets/buzz.key ]] || fail "symlink: the link was replaced"
mkkey; printf '%s\n' "$priv" > "$tmp/s/secrets/buzz.key"; ln "$tmp/s/secrets/buzz.key" "$tmp/s/secrets/extra"; refuse "hard link" "$tmp/s"
mkkey; mkdir "$tmp/s/secrets/buzz.key"; refuse "directory" "$tmp/s"
rm -rf "$tmp/s"; mkdir -p "$tmp/s"; ln -s "$tmp/target" "$tmp/s/secrets"; refuse "secrets dir is a symlink" "$tmp/s"
run node "$genkey"; [[ $rc != 0 ]] || fail "genkey without STATE_DIR succeeded"
rm -rf "$tmp/s" "$tmp/target"

# ================================ generate.sh ==================================
owner=a91e95569ae3966e8f5b51cb99bc02abece8426a505fcdb3c3c7791df20fc589
room=bda159bb-4caf-4261-abf6-afded6aa0324
fakesecret=deadbeefcafef00d0123456789abcdef0123456789abcdef0123456789abcdef
relay=$HIVEYARD_RELAY_STATE
write_relay_env() { # write_relay_env HOST OWNER
    {
        echo "HIVEYARD_RELAY_HOST=$1"
        echo "RELAY_OWNER_PUBKEY=$2"
        echo "BUZZ_RELAY_PRIVATE_KEY=$fakesecret"
        echo "POSTGRES_PASSWORD=hunter2-$fakesecret"
        echo "RELAY_OWNER_PUBKEY_OLD=0000000000000000000000000000000000000000000000000000000000000000"
        echo "COMMENT=\$(touch $tmp/sourced)"
        echo "touch $tmp/sourced2"
    } > "$relay/relay.env"
    chmod 600 "$relay/relay.env"
}
write_relay_env localhost "$owner"
printf -- '-----BEGIN CERTIFICATE-----\nFAKEPUBLICCA\n-----END CERTIFICATE-----\n' > "$relay/root.crt"
name=testbot
dir=$HIVEYARD_PRIVATE_DIR/agents/$name

# Bad input is refused before anything is written.
run /bin/bash "$generate"; [[ $rc == 2 ]] || fail "no arguments: exit $rc, wanted 2"
run /bin/bash "$generate" "Bad_Name" "$room"; [[ $rc == 2 ]] || fail "bad name: exit $rc, wanted 2"
for badroom in "" "not-a-uuid" "BDA159BB-4CAF-4261-ABF6-AFDED6AA0324" "${room}x" "${room};rm"; do
    run /bin/bash "$generate" "$name" "$badroom"
    [[ $rc == 2 ]] || fail "room '$badroom': exit $rc, wanted 2"
done
[[ ! -e $dir ]] || fail "refused input still created $dir"

# A relay host other than localhost is refused with an explanation, and nothing is written.
write_relay_env relay.example.com "$owner"
run /bin/bash "$generate" "$name" "$room"
[[ $rc == 1 ]] || fail "non-localhost host: exit $rc, wanted 1"
grep -qF 'localhost' "$tmp/err" && grep -qiF 'stage 1' "$tmp/err" || { cat "$tmp/err" >&2; fail "refusal does not explain that stage 1 supports only a localhost relay"; }
[[ ! -e $dir ]] || fail "refused host still created $dir"
# A near miss is also refused.
write_relay_env 'localhost.' "$owner"; run /bin/bash "$generate" "$name" "$room"; [[ $rc == 1 ]] || fail "'localhost.' accepted"
write_relay_env 'LOCALHOST' "$owner"; run /bin/bash "$generate" "$name" "$room"; [[ $rc == 1 ]] || fail "'LOCALHOST' accepted"
# Owner key must be 64 lowercase hex.
for badowner in "" "${owner%?}" "${owner}0" "$(printf %s "$owner" | tr a-f A-F)" "zz${owner#??}"; do
    write_relay_env localhost "$badowner"
    run /bin/bash "$generate" "$name" "$room"
    [[ $rc == 1 ]] || fail "owner '$badowner': exit $rc, wanted 1"
done
[[ ! -e $dir ]] || fail "refused owner key still created $dir"
# Missing relay.env or root.crt.
mv "$relay/relay.env" "$relay/relay.env.off"
run /bin/bash "$generate" "$name" "$room"; [[ $rc == 1 ]] || fail "missing relay.env: exit $rc"
mv "$relay/relay.env.off" "$relay/relay.env"
write_relay_env localhost "$owner"
mv "$relay/root.crt" "$relay/root.crt.off"
run /bin/bash "$generate" "$name" "$room"; [[ $rc == 1 ]] || fail "missing root.crt: exit $rc"
mv "$relay/root.crt.off" "$relay/root.crt"
[[ ! -e $dir/config/openclaw.json ]] || fail "a refused run left an openclaw.json"

# The real thing. A workspace that already exists must be left alone.
mkdir -p "$dir/workspace"; chmod 755 "$dir/workspace"
printf 'mine\n' > "$dir/workspace/notes.txt"
run /bin/bash "$generate" "$name" "$room"
[[ $rc == 0 ]] || { cat "$tmp/err" >&2; fail "generate failed: $rc"; }
[[ ! -e $tmp/sourced && ! -e $tmp/sourced2 ]] || fail "relay.env was sourced or executed"
cfg=$dir/config/openclaw.json
for f in "$cfg" "$dir/config/supervisor.mjs" "$dir/config/probe.mjs" "$dir/ca/root.crt"; do [[ -f $f ]] || fail "missing $f"; want_mode "$f" 600; done
want_mode "$dir/config" 700
want_mode "$dir/ca" 700
[[ $(mode_of "$dir/workspace") == 755 ]] || fail "the existing workspace mode was changed"
[[ $(cat "$dir/workspace/notes.txt") == mine ]] || fail "the existing workspace content was changed"
[[ $(ls -A "$dir/workspace") == notes.txt ]] || fail "files were added to the existing workspace"
cmp -s "$relay/root.crt" "$dir/ca/root.crt" || fail "root.crt is not a copy of the relay CA"
cmp -s "$root/agents/openclaw/supervisor.mjs" "$dir/config/supervisor.mjs" || fail "supervisor.mjs is not copied"
cmp -s "$root/agents/openclaw/probe.mjs" "$dir/config/probe.mjs" || fail "probe.mjs (the containment check's probe) is not copied"

# Rendered configuration: exact structure.
jq -e . "$cfg" >/dev/null || fail "openclaw.json does not parse"
token=$(jq -r .gateway.auth.token "$cfg")
[[ $token =~ ^[0-9a-f]{48}$ ]] || fail "gateway token is not 48 hex characters: '$token'"
expected=$(jq -n --arg owner "$owner" --arg room "$room" --arg token "$token" '{
  gateway: {mode: "local", bind: "loopback", auth: {mode: "token", token: $token}},
  secrets: {providers: {buzzkey: {source: "file", path: "/state/secrets/buzz.key", mode: "singleValue"}}},
  channels: {buzz: {
    name: "OpenClaw",
    relayUrl: "wss://localhost:8443",
    privateKey: {source: "file", provider: "buzzkey", id: "value"},
    groupPolicy: "allowlist",
    groupAllowFrom: [$owner],
    groups: {($room): {requireMention: false}},
    defaultTo: $room}},
  plugins: {entries: {buzz: {enabled: true}}},
  browser: {enabled: true, headless: true, noSandbox: true, ssrfPolicy: {}}}')
[[ $(jq -S . "$cfg") == "$(printf '%s' "$expected" | jq -S .)" ]] || { jq -S . "$cfg" >&2; fail "openclaw.json differs from the expected structure"; }
jq -e '.channels.buzz.privateKey == {source:"file", provider:"buzzkey", id:"value"}' "$cfg" >/dev/null || fail "SecretRef shape is wrong"
jq -e '(.channels.buzz.privateKey | type) == "object"' "$cfg" >/dev/null || fail "privateKey is not an object"
jq -e '.gateway.bind == "loopback" and .channels.buzz.relayUrl == "wss://localhost:8443" and (.channels.buzz.groups | has("'"$room"'"))' "$cfg" >/dev/null || fail "loopback, relay URL or room missing"
# The only 64-hex string anywhere is the owner's public key; no private key value.
[[ $(jq -c '[.. | strings | select(test("^[0-9a-f]{64}$"))]' "$cfg") == "[\"$owner\"]" ]] || fail "unexpected key-like string in openclaw.json"

# Nothing from relay.env except the two public values reaches any generated file or output.
leaks=$(grep -rlF -e "$fakesecret" -e hunter2 -e BUZZ_RELAY_PRIVATE_KEY "$dir" "$tmp/out" "$tmp/err" 2>/dev/null || true)
[[ -z $leaks ]] || fail "relay.env secrets leaked into: $leaks"
! grep -rqF "relay.env" "$dir/config" "$dir/ca" || fail "generated files mention relay.env"
unexpected=$(find "$dir" -mindepth 1 -not -path "$dir/workspace*" -not -path "$dir/config" -not -path "$dir/config/*" -not -path "$dir/ca" -not -path "$dir/ca/*")
[[ -z $unexpected ]] || fail "unexpected files in the agent directory: $unexpected"
[[ -z $(find "$dir/config" "$dir/ca" -name '.*') ]] || fail "temporary files were left behind"

# Idempotent: a rerun rewrites identical files and keeps the gateway token.
snap() { (cd "$dir" && find config ca -type f | LC_ALL=C sort | while IFS= read -r f; do printf '%s %s %s\n' "$f" "$(mode_of "$f")" "$(cksum < "$f")"; done); }
first=$(snap)
run /bin/bash "$generate" "$name" "$room"
[[ $rc == 0 ]] || { cat "$tmp/err" >&2; fail "generate rerun failed: $rc"; }
[[ $(snap) == "$first" ]] || fail "rerun changed the generated files"
want_mode "$dir/config" 700; want_mode "$dir/ca" 700
[[ $(cat "$dir/workspace/notes.txt") == mine ]] || fail "rerun changed the workspace"

# A different room rewrites the room but keeps the token; a damaged token is replaced.
room2=11111111-2222-3333-4444-555555555555
run /bin/bash "$generate" "$name" "$room2"; [[ $rc == 0 ]] || fail "generate with a new room failed: $rc"
[[ $(jq -r .gateway.auth.token "$cfg") == "$token" ]] || fail "the gateway token changed on rerun"
jq -e --arg r "$room2" '.channels.buzz.defaultTo == $r and (.channels.buzz.groups | keys) == [$r]' "$cfg" >/dev/null || fail "room not updated"
echo '{"gateway":{"auth":{"token":"short"}}}' > "$cfg"
run /bin/bash "$generate" "$name" "$room"; [[ $rc == 0 ]] || fail "generate over a damaged config failed: $rc"
[[ $(jq -r .gateway.auth.token "$cfg") =~ ^[0-9a-f]{48}$ ]] || fail "damaged token was not replaced"
echo 'not json' > "$cfg"
run /bin/bash "$generate" "$name" "$room"; [[ $rc == 0 ]] || fail "generate over an unparsable config failed: $rc"
jq -e . "$cfg" >/dev/null || fail "unparsable config was not replaced"

# Loose modes left by an earlier run or by hand are tightened again.
chmod 755 "$dir/config" "$dir/ca"; chmod 644 "$dir/config/openclaw.json" "$dir/ca/root.crt"
run /bin/bash "$generate" "$name" "$room"; [[ $rc == 0 ]] || fail "generate over loose modes failed: $rc"
want_mode "$dir/config" 700; want_mode "$dir/ca" 700
want_mode "$dir/config/openclaw.json" 600; want_mode "$dir/ca/root.crt" 600
chmod 644 "$dir/config/probe.mjs"; printf 'stale\n' >> "$dir/config/probe.mjs"
run /bin/bash "$generate" "$name" "$room"; [[ $rc == 0 ]] || fail "generate over a stale probe failed: $rc"
want_mode "$dir/config/probe.mjs" 600
cmp -s "$root/agents/openclaw/probe.mjs" "$dir/config/probe.mjs" || fail "a stale probe.mjs was not replaced"

# A fresh agent gets its own workspace (0700), and a symlinked config directory is refused.
run /bin/bash "$generate" second "$room"; [[ $rc == 0 ]] || fail "second agent failed: $rc"
want_mode "$HIVEYARD_PRIVATE_DIR/agents/second/workspace" 700
[[ $(jq -r .gateway.auth.token "$HIVEYARD_PRIVATE_DIR/agents/second/config/openclaw.json") != "$(jq -r .gateway.auth.token "$cfg")" ]] || fail "two agents share a gateway token"
mkdir -p "$HIVEYARD_PRIVATE_DIR/agents/third" "$tmp/elsewhere"; ln -s "$tmp/elsewhere" "$HIVEYARD_PRIVATE_DIR/agents/third/config"
run /bin/bash "$generate" third "$room"; [[ $rc == 1 ]] || fail "symlinked config dir: exit $rc, wanted 1"
[[ -z $(ls -A "$tmp/elsewhere") ]] || fail "wrote through a symlinked config directory"

# Relay state falls back to XDG_STATE_HOME, then $HOME/.local/state, when HIVEYARD_RELAY_STATE is unset.
unset HIVEYARD_RELAY_STATE
mkdir -p "$HOME/.local/state/hiveyard/relay"
cp "$relay/relay.env" "$relay/root.crt" "$HOME/.local/state/hiveyard/relay/"
run /bin/bash "$generate" fourth "$room"; [[ $rc == 0 ]] || { cat "$tmp/err" >&2; fail "HOME fallback failed: $rc"; }
mkdir -p "$tmp/xdg/hiveyard/relay"; cp "$HOME/.local/state/hiveyard/relay/root.crt" "$tmp/xdg/hiveyard/relay/"
sed "s/^RELAY_OWNER_PUBKEY=.*/RELAY_OWNER_PUBKEY=$(printf '%064d' 7)/" "$HOME/.local/state/hiveyard/relay/relay.env" > "$tmp/xdg/hiveyard/relay/relay.env"
XDG_STATE_HOME=$tmp/xdg run /bin/bash "$generate" fifth "$room"; [[ $rc == 0 ]] || fail "XDG fallback failed: $rc"
[[ $(jq -r '.channels.buzz.groupAllowFrom[0]' "$HIVEYARD_PRIVATE_DIR/agents/fifth/config/openclaw.json") == $(printf '%064d' 7) ]] || fail "XDG_STATE_HOME was not used"

# --- siblings=yes attaches the owner's proof and admits the listed agents, and only then -----
. "$root/agents/lib/conf.sh"
sib=$HIVEYARD_PRIVATE_DIR/agents/sib
k1=$(printf 'c%.0s' {1..64}); k2=$(printf 'd%.0s' {1..64})
sig=$(printf 'e%.0s' {1..128})
run /bin/bash "$generate" sib "$room"; [[ $rc == 0 ]] || fail "plain sib agent failed: $rc"
scfg=$sib/config/openclaw.json
[[ $(jq -r '.channels.buzz | has("authTag")' "$scfg") == false ]] || fail "a default agent has an authTag"
[[ ! -e $sib/config/buzz-auth-tag.json ]] || fail "a default agent has a proof copy"
conf_write sib siblings=yes "allow_from=$k1,$k2,$owner"
run /bin/bash "$generate" sib "$room"
[[ $rc == 1 ]] || fail "siblings=yes without a proof: exit $rc, wanted 1"
grep -qF 'owner-proof.json' "$tmp/err" || fail "the missing-proof refusal does not name the file"
# Bad proofs are refused without showing their content.
for bad in 'not json' '{}' '["auth"]' "[\"auth\",\"$k1\",\"\",\"$sig\"]" "[\"nope\",\"$owner\",\"\",\"$sig\"]" \
        "[\"auth\",\"$owner\",\"\",\"${sig%?}\"]" "[\"auth\",\"$owner\",\"\",\"$sig\",\"x\"]" "[\"auth\",\"$owner\",1,\"$sig\"]"; do
    printf '%s' "$bad" > "$sib/owner-proof.json"
    run /bin/bash "$generate" sib "$room"
    [[ $rc == 1 ]] || fail "bad proof '$bad': exit $rc, wanted 1"
    ! grep -qF "$sig" "$tmp/out" "$tmp/err" || fail "a refusal showed the proof's signature"
done
rm -f "$sib/owner-proof.json"; ln -s "$tmp/elsewhere" "$sib/owner-proof.json"
run /bin/bash "$generate" sib "$room"; [[ $rc == 1 ]] || fail "a symlinked proof was accepted"
rm -f "$sib/owner-proof.json"
printf '["auth","%s","","%s"]\n' "$owner" "$sig" > "$sib/owner-proof.json"; chmod 600 "$sib/owner-proof.json"
run /bin/bash "$generate" sib "$room"
[[ $rc == 0 ]] || { cat "$tmp/err" >&2; fail "siblings=yes with a valid proof failed: $rc"; }
! grep -qF "$sig" "$tmp/out" "$tmp/err" || fail "generate showed the proof's signature"
grep -qF 'owner proof attached' "$tmp/out" "$tmp/err" || fail "generate does not say the proof is attached"
want_mode "$sib/config/buzz-auth-tag.json" 600
[[ $(jq -c . "$sib/config/buzz-auth-tag.json") == "$(jq -c . "$sib/owner-proof.json")" ]] || fail "the proof copy differs from the proof"
jq -e '.channels.buzz.authTag == {source:"file", provider:"buzzauth", id:"value"}' "$scfg" >/dev/null || fail "authTag SecretRef is wrong"
jq -e '.secrets.providers.buzzauth == {source:"file", path:"/config/buzz-auth-tag.json", mode:"singleValue"}' "$scfg" >/dev/null || fail "buzzauth provider is wrong"
jq -e '.secrets.providers.buzzkey == {source:"file", path:"/state/secrets/buzz.key", mode:"singleValue"}' "$scfg" >/dev/null || fail "siblings changed the bot key provider"
[[ $(jq -c .channels.buzz.groupAllowFrom "$scfg") == "[\"$owner\",\"$k1\",\"$k2\"]" ]] || fail "groupAllowFrom is not owner + the two keys, deduplicated, in order"
! grep -qF "$sig" "$scfg" || fail "the proof's signature is inline in openclaw.json"
# Idempotent, and siblings=no removes the proof copy and the authTag again.
first=$(cksum < "$scfg"; cksum < "$sib/config/buzz-auth-tag.json")
run /bin/bash "$generate" sib "$room"; [[ $rc == 0 ]] || fail "siblings rerun failed: $rc"
[[ $(cksum < "$scfg"; cksum < "$sib/config/buzz-auth-tag.json") == "$first" ]] || fail "a siblings rerun changed the files"
conf_write sib siblings=no
run /bin/bash "$generate" sib "$room"; [[ $rc == 0 ]] || fail "siblings=no failed: $rc"
[[ ! -e $sib/config/buzz-auth-tag.json ]] || fail "siblings=no left the proof copy"
[[ $(jq -r '.channels.buzz | has("authTag")' "$scfg") == false && $(jq -r '.secrets.providers | has("buzzauth")' "$scfg") == false ]] || fail "siblings=no left the authTag"
[[ $(jq -c .channels.buzz.groupAllowFrom "$scfg") == "[\"$owner\"]" ]] || fail "siblings=no kept extra senders"
[[ -f $sib/owner-proof.json ]] || fail "siblings=no deleted the owner's proof file"

# --- dm_channel adds the owner's DM as one more channel, and only then ---------------------
dmid=99999999-8888-7777-6666-555555555555
conf_write sib dm_channel=$dmid
run /bin/bash "$generate" sib "$room"; [[ $rc == 0 ]] || { cat "$tmp/err" >&2; fail "generate with a DM failed: $rc"; }
[[ $(jq -c --arg r "$room" --arg d "$dmid" '[(.channels.buzz.groups | keys) == ([$r, $d] | sort), .channels.buzz.groups[$d] == {requireMention: false}, .channels.buzz.defaultTo == $r]' "$scfg") == '[true,true,true]' ]] || fail "the DM is not a second channel next to the room"
conf_write sib "dm_channel=$room"
run /bin/bash "$generate" sib "$room"; [[ $rc == 1 ]] || fail "a DM equal to the room was accepted"
conf_write sib dm_channel=none
run /bin/bash "$generate" sib "$room"; [[ $rc == 0 ]] || fail "dm_channel=none failed: $rc"
[[ $(jq -c --arg r "$room" '.channels.buzz.groups | keys == [$r]' "$scfg") == true ]] || fail "dm_channel=none kept the DM"

# --- the desktop setting adds OpenClaw's managed Desktop, and only then ----------------------
[[ $(jq -r 'has("desktop")' "$HIVEYARD_PRIVATE_DIR/agents/fifth/config/openclaw.json") == false ]] || fail "a default agent has a desktop block"
. "$(cd "$(dirname "$0")/../.." && pwd)/agents/lib/conf.sh"
conf_write desk runtime=openclaw desktop=yes
run /bin/bash "$generate" desk "$room"; [[ $rc == 0 ]] || { cat "$tmp/err" >&2; fail "generate with the desktop failed: $rc"; }
[[ $(jq -c '.desktop' "$HIVEYARD_PRIVATE_DIR/agents/desk/config/openclaw.json") == '{"host":{"enabled":true,"managed":false,"port":5900,"passwordFile":"/config/desktop-password"}}' ]] || fail "the desktop block is wrong"
[[ $(jq -r '.gateway.bind' "$HIVEYARD_PRIVATE_DIR/agents/desk/config/openclaw.json") == loopback ]] || fail "the desktop changed the gateway bind"
tok=$(jq -r .gateway.auth.token "$HIVEYARD_PRIVATE_DIR/agents/desk/config/openclaw.json")
conf_write desk desktop=no
run /bin/bash "$generate" desk "$room"; [[ $rc == 0 ]] || fail "generate after disabling the desktop failed: $rc"
[[ $(jq -r 'has("desktop")' "$HIVEYARD_PRIVATE_DIR/agents/desk/config/openclaw.json") == false ]] || fail "desktop=no left the desktop block"
[[ $(jq -r .gateway.auth.token "$HIVEYARD_PRIVATE_DIR/agents/desk/config/openclaw.json") == "$tok" ]] || fail "toggling the desktop changed the gateway token"

echo "test_generate: ok"
