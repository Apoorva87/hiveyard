# Shared by the GBrain and Jaeger launch scripts (Bash).
# Read the full listing before checking membership. A failed or truncated listing
# must never authorize a second PGLite owner, nor removal of a named container.
read_service() {
    local legacy_image=$1 legacy_arg=$2 destination=$3 inventory
    inventory=$(container ls --all --format json) || return 1
    service=$(jq -ce --arg id "$name" --arg volume "$volume" --arg dst "$destination" \
        --arg image "$legacy_image" --arg arg "$legacy_arg" '
        if type != "array" or any(.[]; (.id | type) != "string" or .id != .configuration.id)
        then error("unexpected Apple Container inventory")
        elif any(.[]; .id != $id and .status.state != "stopped"
                      and any(.configuration.mounts[]?; .type.volume.name == $volume))
        then error("another container is using volume " + $volume) else . end
        | map(select(.id == $id)) | if length == 0 then {} elif length == 1 then .[0]
          else error("duplicate container ID") end
        | if . == {} then .
          else .configuration as $c
          | if (.status.state != "running" and .status.state != "stopped")
            then error("container " + $id + " is " + (.status.state // "unknown"))
            elif (any($c.mounts[]?; .destination == $dst and .type.volume.name == $volume)
                  and ($c.labels["io.hiveyard.service"] == $id
                       or ($c.labels["io.hiveyard.service"] == null
                           and ($c.image.reference | test($image))
                           and any($c.initProcess.arguments[]?; . == $arg))))
            then . else error("container " + $id + " has a different owner or data mount") end
          end' <<< "$inventory") || return 1
    service_state=$(jq -r '.status.state // "absent"' <<< "$service")
}

replace_service() {
    printf 'Replacing %s and retaining volume %s.\n' "$name" "$volume" >&2
    if [[ $service_state == running ]]; then container stop "$name" >&2 || return 1; fi
    container delete "$name" >&2
}
