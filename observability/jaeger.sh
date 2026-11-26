#!/bin/sh
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
name=hiveyard-jaeger
volume=hiveyard-jaeger-badger
network=hiveyard-traces

case "${1:-}" in
  start)
    . "$here/../versions.lock"
    container system status >/dev/null
    if details=$(container inspect "$name" 2>/dev/null); then
      if [ "$(printf '%s' "$details" | jq -er '.[0].status.state')" = running ]; then exit 0; fi
      exec container start "$name"
    fi
    if ! container network inspect "$network" >/dev/null 2>&1; then
      container network create --internal "$network"
    fi
    # A named ext4 volume starts root-owned. Prepare it before Badger takes its lock.
    container run --rm --platform linux/arm64 --user 0:0 \
      -v "$volume:/data" --entrypoint /bin/sh "$BUN_IMAGE" \
      -ec 'chown 10001:10001 /data && chmod 0700 /data'
    exec container run --detach --name "$name" --network "$network" --platform linux/arm64 \
      -p 127.0.0.1:4317:4317 -p 127.0.0.1:4318:4318 -p 127.0.0.1:16686:16686 \
      -v "$volume:/var/lib/jaeger" --mount "type=bind,source=$here,target=/etc/hiveyard,readonly" \
      "$JAEGER_IMAGE" --config=/etc/hiveyard/jaeger.yaml
    ;;
  stop|logs|inspect) exec container "$1" "$name" ;;
  *) echo "Usage: $0 {start|stop|logs|inspect}" >&2; exit 2 ;;
esac
