#!/bin/bash
# ChatGPT-subscription model access, by OpenClaw's own device-code login run
# inside the agent's container. Sourced by auth_load; needs narrate.sh and conf.sh.
AUTH_IMPLEMENTED=1

# Say plainly where the login tokens end up and what that means.
subscription_honesty() {
    narrate_result warn "model login tokens will live in the container's state volume, a file on this Mac readable by any process of your macOS user"
    narrate_result warn "that volume file is included in Time Machine backups unless you exclude it"
    narrate_result warn "use a dedicated ChatGPT account for this agent until a later stage restricts its network egress"
}

# Nothing is placed in the container ahead of login; the tokens come from the login itself.
auth_prepare() {
    narrate_result pass "model access: subscription login runs after the agent starts (./hiveyard agent login ${1-})"
}

# Run OpenClaw's device-code login in the running container. The container prints
# the device URL and code on stdout for the owner to approve in a browser. The flow
# needs no terminal (verified live), so no -i or -t: a pseudo-terminal could mangle the
# output when stdin is not one. The sign-in is owned by the agent's Gateway, so ending
# this exec does not cancel it. AGENT_RUN_USER, when set, is the container user (the run
# spec sets it).
auth_login() {
    local name=${1-} cname
    cname=$(conf_read "$name" container) || cname=""
    if [[ -z $cname ]]; then
        report fail auth "no container recorded for agent '$name'; run: ./hiveyard agent start $name"
        return 1
    fi
    narrate_step 1 "Log in to OpenAI with your ChatGPT subscription inside container $cname" \
        "the agent needs model access to reply" \
        "grant: model access through your ChatGPT login; tokens are stored in the container state volume"
    subscription_honesty
    local -a userflag=()
    [[ -z ${AGENT_RUN_USER:-} ]] || userflag=(--user "$AGENT_RUN_USER")
    container exec ${userflag[@]+"${userflag[@]}"} "$cname" openclaw models auth login --provider openai --device-code
}

# The only host a web address in the login output may be on (anything else is withheld):
# auth.openai.com, where the device-code sign-in page was verified live on 2026-11-26
# (https://auth.openai.com/codex/device).
auth_login_hosts() {
    printf '%s\n' "auth.openai.com"
}

# The hosts a later stage's egress allow-list would have to permit for this mode; unused in
# stage 1. auth.openai.com (the sign-in) is verified live. chatgpt.com and api.openai.com are
# the model-call hosts as taken from OpenClaw's documentation and are NOT verified here.
# (OpenClaw's own Buzz plugin download, registry.npmjs.org, is not mode-specific.)
auth_egress_hosts() {
    printf '%s\n' "auth.openai.com chatgpt.com api.openai.com"
}
