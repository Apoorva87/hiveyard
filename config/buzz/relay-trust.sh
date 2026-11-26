# Apple URLSession reads hostname-specific trust from the user's macOS keychain.
native_request() {
    /usr/bin/nscurl --ignore-location --max-time 8 --header 'Cache-Control: no-cache' \
        --dump-header "$2" --output /dev/null "$1/_readiness"
}

# 0 = HTTP 200 with native trust; 60 = untrusted issuer; 1 = other failure.
relay_trust_probe() (
    local headers detail problem code
    [[ $1 == https://* ]] || { echo 'Supply an HTTPS relay origin.' >&2; return 1; }
    headers=$(mktemp) || return 1
    trap 'rm -f "$headers"' EXIT
    if ! detail=$(native_request "$1" "$headers" 2>&1); then
        echo "Apple's network request failed to run. Check the owner's Terminal session." >&2
        return 1
    fi
    # nscurl may exit zero for URLSession errors. Keep unfiltered diagnostics private.
    if [[ $detail == *'Load failed with error:'* ]]; then
        problem=$(sed -nE 's/^Load failed with error: Error Domain=([[:alnum:]_.]+) Code=(-?[0-9]+).*/\1 \2/p' <<<"$detail")
        echo "Apple's network request to $1 failed (${problem:-unknown error})." >&2
        case "$problem" in 'NSURLErrorDomain -1202'|'NSURLErrorDomain -1203') return 60 ;; esac
        return 1
    fi
    code=$(awk '{ sub(/\r$/, "") } NR == 1 && (tolower($1) ~ /^http\/[0-9.]+$/ || $1 ~ /^h[23]$/) {print $2}' "$headers")
    [[ $code == 200 ]] && return 0
    echo "Apple's network request to $1/_readiness returned ${code:-no HTTP status}. Check relay readiness and the macOS networking context." >&2
    return 1
)

pinned_readiness_code() {
    /usr/bin/curl --disable --noproxy '*' --cacert "$2" --silent --show-error \
        --max-time 8 --output /dev/null --write-out '%{http_code}' "$1/_readiness"
}

login_certificate_hashes() (
    set -o pipefail
    /usr/bin/security find-certificate -a -Z "$1" 2>/dev/null | awk '/^SHA-256 hash:/ { print toupper($NF) }'
)

# Only offer trust for the configured CA if it verifies this host and is absent
# from an accessible login keychain. Keep existing trust decisions intact.
relay_trust_install_needed() {
    local origin=$1 cert=$2 keychain=$3 code hash hashes result=0
    code=$(pinned_readiness_code "$origin" "$cert") || return 1
    [[ $code == 200 ]] || { echo "The configured CA probe returned HTTP $code." >&2; return 1; }
    hash=$(/usr/bin/openssl x509 -in "$cert" -noout -fingerprint -sha256) || return 1
    hash=${hash#*=}
    hash=${hash//:/}
    [[ $hash =~ ^[[:xdigit:]]{64}$ ]] || return 1
    hashes=$(login_certificate_hashes "$keychain") || result=$?
    # errSecItemNotFound (-25300) in an empty login keychain.
    if [[ $result != 0 && $result != 44 ]]; then
        echo "Cannot inspect the login keychain. Retry in Terminal.app in the owner's unlocked macOS session." >&2
        return 1
    fi
    if grep -Fxiq "$hash" <<< "$hashes"; then
        echo "The configured CA is already in the login keychain. Inspect its SSL trust for the relay hostname in Keychain Access." >&2
        return 1
    fi
}
