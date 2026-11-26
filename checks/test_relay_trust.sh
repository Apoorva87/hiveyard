#!/bin/bash
# Exercise native TLS, transport and HTTP outcomes without touching a keychain.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
. "$root/config/buzz/relay-trust.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# This test substitutes the request only. nscurl can return 0 for a failed request.
native_request() {
    printf '%s' "$fixture_headers" > "$2"
    printf '%s\n' "$diagnostic" >&2
    return "$command_exit"
}
case_result() {
    local expected=$1 fixture_headers=$2 diagnostic=$3 command_exit=${4:-0} got=0
    relay_trust_probe https://localhost:8443 >"$tmp/report" 2>&1 || got=$?
    if [[ $got != "$expected" ]]; then
        cat "$tmp/report" >&2
        echo "Expected $expected, got $got" >&2
        exit 1
    fi
}
case_result 0 $'HTTP/1.1 200 OK\r\n' ''
case_result 0 $'h2 200 OK\n' ''
case_result 0 $'HTTP/2 200\r\n' ''
if relay_trust_probe http://localhost:8443 2>/dev/null; then exit 1; fi
case_result 1 $'HTTP/2 404 Not Found\r\n' ''
case_result 1 $'HTTP/1.1 302 Found\r\n' ''
case_result 1 '' 'Load failed with error: Error Domain=NSURLErrorDomain Code=-1003 "DNS error"'
case_result 1 '' 'Load failed with error: Error Domain=NSPOSIXErrorDomain Code=1 "Operation not permitted"'
case_result 1 '' 'Load failed with error: Error Domain=NSURLErrorDomain Code=-1201 "Certificate expired"'
case_result 60 '' 'Load failed with error: Error Domain=NSURLErrorDomain Code=-1202 "Untrusted certificate"'
case_result 60 '' 'Load failed with error: Error Domain=NSURLErrorDomain Code=-1203 "Unknown authority"'
case_result 1 $'HTTP/1.1 200 OK\r\n' 'Load failed with error: Error Domain=NSURLErrorDomain Code=-1005 "Connection lost"'
case_result 1 $'HTTP/1.1 200 OK\r\n' '' 1
case_result 1 '' ''
# Only a reachable, matching issuer absent from an accessible keychain merits an offer.
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=fixture \
    -keyout "$tmp/key.pem" -out "$tmp/ca.pem" 2>/dev/null
fingerprint=$(/usr/bin/openssl x509 -in "$tmp/ca.pem" -noout -fingerprint -sha256)
fingerprint=${fingerprint#*=}
pinned_readiness_code() { echo "$pinned_code"; }
login_certificate_hashes() { echo "$fixture_hash"; return "$keychain_exit"; }
offer() { relay_trust_install_needed https://localhost:8443 "$tmp/ca.pem" test-keychain; }
pinned_code=200; keychain_exit=0; fixture_hash=
offer
fixture_hash=${fingerprint//:/}
if offer 2>/dev/null; then echo 'Would re-prompt for an existing CA' >&2; exit 1; fi
fixture_hash=; keychain_exit=1
if offer 2>/dev/null; then echo 'Would prompt without keychain access' >&2; exit 1; fi
keychain_exit=44; offer
pinned_code=400
if offer 2>/dev/null; then echo 'Would prompt for an unhealthy endpoint' >&2; exit 1; fi
echo 'Native relay trust result and prompt checks passed.'
