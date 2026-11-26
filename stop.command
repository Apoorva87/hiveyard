#!/bin/bash
# Shut down Hiveyard's Linux services. Buzz owns local agent sessions.
set -eu
[[ $# == 0 ]] || { echo "Usage: $0" >&2; exit 2; }
export PATH="$PATH:/opt/homebrew/bin"
cd "$(dirname "$0")"
if ! container ls --all --quiet >/dev/null; then
    echo 'Could not list Apple Containers. Shutdown was not attempted.' >&2
    exit 1
fi

failed=0
# Each component checks ownership and tolerates an absent or stopped service.
infra/apple-container/relay/relay.sh down || failed=1
infra/apple-container/memory/service stop || failed=1
observability/jaeger.sh stop || failed=1
if [[ $failed == 0 ]]; then
    echo 'pass  services  Hiveyard services stopped. Persistent data and owner keys retained.'
else
    echo 'fail  services  Some services could not be stopped. Run checks/status.sh.' >&2
fi
exit "$failed"
