#!/bin/bash
# Check GBrain from the Mac and a disposable ARM64 client with no mounted data.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
. "$root/versions.lock"
healthy() {
  jq -e --arg version "$GBRAIN_VERSION" \
    '.status == "ok" and .deep == true and .engine == "pglite" and .version == $version' >/dev/null
}
curl --noproxy '*' -fsS --max-time 10 --retry 12 --retry-delay 2 --retry-connrefused \
  'http://127.0.0.1:3131/health?deep=1' | healthy
address=$(container inspect hiveyard-gbrain | jq -er '.[0].status.networks[0].ipv4Address | split("/")[0]')
container run --rm --platform linux/arm64 --network default --user 1000:1000 --entrypoint bun \
  "$BUN_IMAGE" -e '
    const res = await fetch(process.argv[1], {signal: AbortSignal.timeout(10000)});
    if (!res.ok) throw Error("GBrain returned HTTP " + res.status);
    console.log(await res.text());
  ' "http://$address:3131/health?deep=1" | healthy
echo 'PASS  Mac and Linux guest each reached the pinned GBrain PGLite service.'
