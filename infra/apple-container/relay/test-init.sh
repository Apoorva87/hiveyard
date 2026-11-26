#!/bin/bash
# Regression check for the private draft left behind by an explicit exit.
set -euo pipefail
umask 077
here=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export HIVEYARD_RELAY_STATE="$scratch/state"
mkdir -p "$scratch/bin"
export PATH="$scratch/bin:$PATH"
pubkey=$(printf '%064d' 1)

cat > "$scratch/bin/openssl" <<'MOCK'
#!/bin/sh
printf '%064d\n' 2
MOCK
cat > "$scratch/bin/ln" <<'MOCK'
#!/bin/sh
# Simulate a concurrent successful install before this initializer publishes.
printf '%s\n' 'winning configuration' > "$2"
exit 1
MOCK
chmod +x "$scratch/bin/"*
if "$here/relay.sh" init "$pubkey" >/dev/null 2>&1; then echo 'Expected an install failure.' >&2; exit 1; fi
[[ $(cat "$HIVEYARD_RELAY_STATE/relay.env") == 'winning configuration' ]]
shopt -s nullglob
drafts=("$HIVEYARD_RELAY_STATE"/.relay.env.*)
[[ ${#drafts[@]} == 0 ]] || { echo 'Private draft survived failed installation.' >&2; exit 1; }

rm "$scratch/bin/ln" "$HIVEYARD_RELAY_STATE/relay.env"
"$here/relay.sh" init "$pubkey" >/dev/null
[[ "$(stat -f '%Lp' "$HIVEYARD_RELAY_STATE/relay.env")" == 600 ]]
drafts=("$HIVEYARD_RELAY_STATE"/.relay.env.*)
[[ ${#drafts[@]} == 0 ]] || { echo 'Private draft survived successful installation.' >&2; exit 1; }
echo 'pass  relay     private draft cleanup and existing configuration preservation'
