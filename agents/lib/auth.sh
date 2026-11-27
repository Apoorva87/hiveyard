#!/bin/bash
# Model-access ("auth") modules. A mode is one file in agents/auth/ that defines:
#   auth_prepare NAME    nothing to put in the container, or set up what login needs
#   auth_login NAME      obtain model access inside the agent's container
#   auth_login_hosts     the only hosts a web address in auth_login's output may be on
#                        (agent login withholds any other); none for a mode without one
#   auth_egress_hosts    hosts a later stage must allow so this mode can work
# Credentials never go through agent.conf, arguments or the environment.
#
#   auth_load MODE       exit 2 for an unknown mode (listing the modes); return 3
#                        for a mode not implemented in stage 1
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/agents/lib/conf.sh"

AUTH_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/../auth" && pwd)
AUTH_MODES="subscription apikey local"

auth_load() {
    local mode=${1-} m known=0
    for m in $AUTH_MODES; do [[ $m == "$mode" ]] && known=1; done
    if [[ $known == 0 ]]; then
        report fail auth "unknown model-access mode '$(narrate_clean "$mode")'; modes: $AUTH_MODES"
        exit 2
    fi
    AUTH_IMPLEMENTED=1
    . "$AUTH_DIR/$mode.sh"
    if [[ $AUTH_IMPLEMENTED != 1 ]]; then
        report fail auth "model-access mode '$mode' is not implemented in stage 1"
        return 3
    fi
}
