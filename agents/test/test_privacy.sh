#!/bin/bash
# Privacy guard for a public repo: no tracked file may reveal the home folder or user name of
# whoever runs this, or keep a fingerprint of a Mac path. It scans every tracked file
# (git ls-files) under the public parts of the checkout (code, docs, the site, roles, CI, LICENSE, versions.lock, .gitignore) and fails on:
#   (a) the home folder path of the user running this ($HOME), unless it is / or /root
#   (b) /Users/<name> or /home/<name> where <name> is that user (`id -un`), as a whole path segment,
#       in any letter case
#   (c) /Users/<name> or /home/<name> for any <name> not on PRIVACY_ALLOW
#   (d) a mountinfo line whose root is one 32-40 hex-character segment: Apple Container names a
#       virtiofs share by a hash of its Mac path, which can be matched against guessed home
#       folders. Placeholders that start with 24 zeros (/000...0001) are allowed.
#   (e) a unique-local IPv6 address (one that starts with fc or fd): Apple Container gives each Mac's container
#       networks a random fdXX:XXXX:XXXX:XXXX::/64 prefix, which identifies that Mac. The
#       documentation placeholders fd00:0:0:N::... are allowed.
# Findings name the file, the line and the rule, never the matched text. A self-test first
# plants each kind of leak in a temporary repo, proves each one fails and a clean tree passes.
#   test_privacy.sh   self-test, then this checkout
# Needs only git, grep and sed: no containers, network or credentials.
set -euo pipefail
export LC_ALL=C
root=$(cd "$(dirname "$0")/../.." && pwd)
fail() { echo "FAIL: $*" >&2; exit 1; }
command -v git >/dev/null 2>&1 || fail "git is required to run this test"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

PRIVACY_PATHS=(.agents/skills .claude/skills agents checks docs config infra observability examples site roles .github README.md LICENSE versions.lock .gitignore hiveyard start.command stop.command)
# Generic names that identify nobody. node is the OpenClaw image's own Linux user (uid 1000),
# seen in its recorded `container inspect` (/home/node/...), not a person.
PRIVACY_ALLOW=" example someone you USER user name node "
NAME_CHARS='A-Za-z0-9._-'

allowed() { [[ $PRIVACY_ALLOW == *" $1 "* ]]; }
lower() { printf '%s' "$1" | tr 'A-Z' 'a-z'; }
ere_escape() { printf '%s' "$1" | sed 's/[][\.*^$(){}?+|]/\\&/g'; }

# privacy_scan DIR USER HOME: one line per finding on stdout; status 1 if any, or if nothing
# is tracked there. A USER on the allowlist identifies nobody, so (a) and (b) skip it.
privacy_scan() {
    local dir=$1 user=$2 home=$3 f out
    local -a files=()
    while IFS= read -r -d '' f; do files+=("$f"); done < <(git -C "$dir" ls-files -z -- "${PRIVACY_PATHS[@]}")
    if (( ${#files[@]} == 0 )); then echo "no tracked files to scan in $dir"; return 1; fi
    out=$(
        cd "$dir"
        if [[ -n $home && $home != / && $home != /root ]] && ! allowed "$user"; then
            { grep -aHnF -- "$home" "${files[@]}" || true; } | cut -d: -f1,2 | sed 's/$/: (a) the home folder path of the user running this/'
        fi
        if [[ -n $user ]] && ! allowed "$user"; then
            { grep -aHniE -- "/(Users|home)/$(ere_escape "$user")([^$NAME_CHARS]|\$)" "${files[@]}" || true; } |
                cut -d: -f1,2 | sed 's/$/: (b) a path in the home folder of the user running this/'
        fi
        { grep -aHnoE -- "/(Users|home)/[$NAME_CHARS]+" "${files[@]}" || true; } | while IFS= read -r line; do
            name=${line##*/}
            [[ $(lower "$name") != "$(lower "$user")" ]] || continue   # that is (b), which ignores case
            allowed "$name" || printf '%s: (c) a home folder of someone not on the allowlist\n' "${line%%:/*}"
        done
        { grep -aHnE -- '^[0-9]+ [0-9]+ [0-9]+:[0-9]+ /[0-9a-f]{32,40} ' "${files[@]}" || true; } | while IFS= read -r line; do
            [[ $line =~ :[0-9]+\ [0-9]+\ [0-9]+:[0-9]+\ /0{24} ]] && continue   # a placeholder
            printf '%s: (d) a mountinfo root that looks like a hash of a Mac path\n' "$(printf '%s' "$line" | cut -d: -f1,2)"
        done
        { grep -aHnoiE -- '(^|[^0-9a-z:])f[cd][0-9a-f]{2}(:[0-9a-f]{0,4}){2,7}' "${files[@]}" || true; } | while IFS= read -r line; do
            addr=${line#*:*:}
            addr=$(lower "${addr#[^0-9A-Fa-f]}")
            [[ $addr == fd00:0:0:* ]] && continue   # a documentation placeholder
            printf '%s: (e) a unique-local IPv6 address (it identifies a Mac'"'"'s container network)\n' "$(printf '%s' "$line" | cut -d: -f1,2)"
        done
    )
    [[ -n $out ]] || return 0
    printf '%s\n' "$out"
    return 1
}

# ---- self-test: every rule fails on a planted leak; a clean tree passes ---------------------
# A fake identity, and paths built at run time so that no leak-shaped text is in this file.
FAKE_USER=runner
FAKE_HOME=/opt/ci/runner-home
U=Users H=home
hex36=$(printf 'mac path' | shasum -a 256 2>/dev/null | cut -c 1-36 || printf 'mac path' | sha256sum | cut -c 1-36)
zeros=000000000000000000000000000000000001
ula=$(printf 'f%s:%s:%s:%s::5/64' d12 3456 789a 1)   # a unique-local address that is no placeholder

newrepo() {
    R=$tmp/repo$((++nrepo))
    mkdir -p "$R/agents/test/fixtures" "$R/docs" "$R/checks" "$R/private"
    git -C "$R" init -q
    {
        echo "https://github.com/apoorva87/hiveyard"
        echo "/$U/example/notes /$H/node/.cache /$U/USER/x /$U/someone/x /$H/user /$U/you"
        echo "a runner runs; runners; path/to/runner; /srv/runner; /opt/ci/other"
        echo "IPv6 (the agent has address fd00:0:0:1::2/64); caddy fd00:0:0:2::8/64; ::1; [::]:18789; fe80::1"
    } > "$R/README.md"
    printf '47 34 0:29 /%s /workspace rw,relatime - virtiofs virtiofs rw\n21 1 254:0 / / ro,relatime - ext4 /dev/vda ro\n' "$zeros" \
        > "$R/agents/test/fixtures/mountinfo.txt"
    git -C "$R" add -A
}
plant() { # FILE TEXT: add a tracked file
    mkdir -p "$(dirname "$R/$1")"
    printf '%s\n' "$2" > "$R/$1"
    git -C "$R" add -- "$1"
}
expect_scan() { # LABEL pass|RULE...: the scan passes, or fails with each RULE (and no other)
    local label=$1 rc=0 r
    shift
    privacy_scan "$R" "$FAKE_USER" "$FAKE_HOME" > "$tmp/found" || rc=$?
    if [[ $1 == pass ]]; then
        [[ $rc == 0 ]] || { cat "$tmp/found" >&2; fail "self-test '$label': a clean tree failed"; }
        return 0
    fi
    [[ $rc == 1 ]] || fail "self-test '$label': the leak was not found"
    for r in "$@"; do grep -qF "($r)" "$tmp/found" || { cat "$tmp/found" >&2; fail "self-test '$label': rule ($r) did not fire"; }; done
    for r in a b c d e; do
        case " $* " in *" $r "*) ;; *) ! grep -qF "($r)" "$tmp/found" || { cat "$tmp/found" >&2; fail "self-test '$label': rule ($r) fired too"; } ;; esac
    done
    ! grep -qiF -e "$FAKE_HOME" -e "/$H/$FAKE_USER" -e "/$U/alice" -e "$hex36" -e "${ula%%::*}" "$tmp/found" || fail "self-test '$label': a finding repeats the leak"
}
nrepo=0
newrepo; expect_scan "clean tree" pass
newrepo; plant agents/x.sh "cd $FAKE_HOME/work"; expect_scan "the home path" a
newrepo; plant docs/y.md "see /$H/$FAKE_USER/projects"; expect_scan "the user's home folder" b
newrepo; plant docs/y.md "see /$U/RUNNER/projects and /$H/Runner"; expect_scan "the user's home folder in another letter case" b
newrepo; plant docs/y.md "ends with /$U/$FAKE_USER"; expect_scan "the user's home folder at the end of a line" b
newrepo; plant docs/y.md "/$H/${FAKE_USER}x/y"; expect_scan "a longer name is not the user (segment-anchored)" c
newrepo; plant checks/z.sh "open /$U/alice/notes"; expect_scan "someone else's home folder" c
newrepo; plant hiveyard "/$H/alice"; expect_scan "a root-level file" c
newrepo; plant agents/test/fixtures/m.txt "47 34 0:29 /$hex36 /workspace rw,relatime - virtiofs virtiofs rw"; expect_scan "a hashed mount root" d
newrepo; plant site/agents.html "<code>/$U/alice/x</code>"; expect_scan "a site page" c
newrepo; plant LICENSE "/$U/alice"; expect_scan "the license file" c
newrepo; plant .github/workflows/a.yml "/$H/alice"; expect_scan "a workflow file" c
newrepo; plant roles/r.md "/$H/alice"; expect_scan "a role file" c
newrepo; plant versions.lock "/$H/alice"; expect_scan "the version lock" c
newrepo; plant .gitignore "/$H/alice"; expect_scan "the gitignore" c
newrepo; plant docs/y.md "IPv6 (the agent has address $ula)"; expect_scan "a unique-local IPv6 address" e
newrepo; plant agents/test/fixtures/i.json "{\"ipv6Address\": \"$ula\"}"; expect_scan "a unique-local IPv6 address in a fixture" e
newrepo; plant site/agents.html "<code>$(lower "${ula%%::*}" | tr a-f A-F)::9</code>"; expect_scan "an upper-case unique-local IPv6 address" e
newrepo; plant docs/y.md "fc$(printf 01):2:3::4"; expect_scan "a unique-local address that starts with fc" e
newrepo; plant private/notes.txt "/$U/alice/notes"; expect_scan "a file outside the scanned paths" pass
newrepo; printf '/%s/alice\n' "$U" > "$R/agents/untracked.txt"; expect_scan "an untracked file" pass
newrepo; git -C "$R" rm -q --cached -r -- . ; rc=0; privacy_scan "$R" "$FAKE_USER" "$FAKE_HOME" > /dev/null || rc=$?
[[ $rc == 1 ]] || fail "self-test 'nothing tracked': passed"

# ---- this checkout ------------------------------------------------------------------------
rc=0
privacy_scan "$root" "$(id -un)" "${HOME-}" > "$tmp/found" || rc=$?
if [[ $rc != 0 ]]; then
    sed 's/^/privacy: /' "$tmp/found" >&2
    fail "tracked files reveal a home folder, a user name or a hashed Mac path (see above)"
fi
echo "test_privacy.sh: no home folder, user name or hashed Mac path in $(git -C "$root" ls-files -- "${PRIVACY_PATHS[@]}" | wc -l | tr -d ' ') tracked files"
