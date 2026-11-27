#!/bin/bash
# API-key model access: not implemented in stage 1.
AUTH_IMPLEMENTED=0
auth_not_implemented() { report fail auth "model-access mode 'apikey' is not implemented in stage 1"; return 3; }
auth_prepare() { auth_not_implemented; }
auth_login() { auth_not_implemented; }
auth_login_hosts() { auth_not_implemented; }
auth_egress_hosts() { auth_not_implemented; }
