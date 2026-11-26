#!/bin/bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
name=hiveyard-jaeger
volume=hiveyard-jaeger-badger
network=hiveyard-traces
config_arg=--config=/etc/hiveyard/jaeger.yaml
. "$here/../infra/apple-container/service-state.sh"

case ${1:-} in
  start|stop)
    read_service '(^|/)jaegertracing/jaeger@sha256:[0-9a-f]{64}$' "$config_arg" /var/lib/jaeger
    ;;
  logs|inspect) exec container "$1" "$name" ;;
  *) echo "Usage: $0 {start|stop|logs|inspect}" >&2; exit 2 ;;
esac
if [[ $1 == stop ]]; then
    if [[ $service_state == running ]]; then container stop "$name"; fi
    exit 0
fi
. "$here/../versions.lock"
config_hash=$(shasum -a 256 < "$here/jaeger.yaml" | awk '{print $1}')
# Resolve the canonical registry spelling and index descriptor for the locked ARM64 image.
if ! image_info=$(container image inspect "$JAEGER_IMAGE" 2>/dev/null); then
    container image pull --platform linux/arm64 "$JAEGER_IMAGE" >&2
    image_info=$(container image inspect "$JAEGER_IMAGE")
fi
descriptor=$(jq -er '.[0].configuration.descriptor.digest | select(test("^sha256:[0-9a-f]{64}$"))' <<< "$image_info")
reference=$(jq -er '.[0].configuration.name | select(type == "string" and length > 0)' <<< "$image_info")
if [[ $service_state != absent ]]; then
    if jq -e --arg digest "$descriptor" --arg ref "$reference" --arg hash "$config_hash" --arg dir "$here" '
        .configuration as $c | $c.image.descriptor.digest == $digest and $c.image.reference == $ref
        and $c.labels["io.hiveyard.config-sha256"] == $hash
        and any($c.mounts[]; .destination == "/etc/hiveyard" and .source == $dir)' <<< "$service" >/dev/null; then
        if [[ $service_state == running ]]; then exit 0; fi
        exec container start "$name"
    fi
fi

networks=$(container network ls --quiet)
if ! grep -Fxq "$network" <<< "$networks"; then container network create --internal "$network" >&2; fi
volumes=$(container volume ls --quiet)
if ! grep -Fxq "$volume" <<< "$volumes"; then container volume create "$volume" >&2; fi
if [[ $service_state != absent ]]; then replace_service; fi
# Prepare the named ext4 volume while the Badger process is stopped.
container run --rm --platform linux/arm64 --user 0:0 \
    -v "$volume:/data" --entrypoint /bin/sh "$BUN_IMAGE" \
    -ec 'chown 10001:10001 /data && chmod 0700 /data'
exec container run --detach --name "$name" --network "$network" --platform linux/arm64 \
    --label "io.hiveyard.service=$name" --label "io.hiveyard.config-sha256=$config_hash" \
    -p 127.0.0.1:4317:4317 -p 127.0.0.1:4318:4318 -p 127.0.0.1:16686:16686 \
    -v "$volume:/var/lib/jaeger" --mount "type=bind,source=$here,target=/etc/hiveyard,readonly" \
    "$JAEGER_IMAGE" "$config_arg"
