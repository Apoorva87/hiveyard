#!/bin/bash
# Exercise agents/openclaw/viewer.py, the loopback forwarder behind `./hiveyard agent view`,
# with `cat` standing in for the `container exec` command: no container, network beyond
# 127.0.0.1, credential or ~/.hiveyard is touched.
#   test_viewer.sh
set -euo pipefail
export LC_ALL=C
root=$(cd "$(dirname "$0")/../.." && pwd)
viewer=$root/agents/openclaw/viewer.py
tmp=$(mktemp -d)
pid=""
cleanup() { [[ -z $pid ]] || kill "$pid" 2>/dev/null || true; rm -rf "$tmp"; }
trap cleanup EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
command -v python3 >/dev/null || fail "python3 is required"

free_port() { python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }

# start PORT COMMAND...: run the viewer in the background and wait until it is listening.
start() {
    local port=$1; shift
    python3 -I "$viewer" "$port" -- "$@" > "$tmp/out" 2> "$tmp/err" &
    pid=$!
    local i
    for i in $(seq 1 50); do
        grep -q "listening on 127.0.0.1:$port" "$tmp/out" 2>/dev/null && return 0
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.1
    done
    cat "$tmp/err" >&2 || true
    fail "the viewer did not start listening on $port"
}
# stop: interrupt the viewer and leave its exit status in stop_rc (not a command substitution: wait needs the job).
stop_rc=""
stop() { kill -INT "$pid"; stop_rc=0; wait "$pid" || stop_rc=$?; pid=""; }

# round_trip PORT: send every byte value (with a half-close) and print whether it came back intact.
round_trip() {
    python3 - "$1" <<'EOF'
import socket, sys
s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=10)
payload = bytes(range(256)) * 300      # 76,800 bytes: binary, larger than one chunk
s.sendall(payload)
s.shutdown(socket.SHUT_WR)             # a half-close must still deliver the reply and an EOF
got = b""
while True:
    d = s.recv(65536)
    if not d:
        break
    got += d
print("intact" if got == payload else "MISMATCH %d bytes" % len(got))
EOF
}

# --- bad arguments: status 2, nothing listens -----------------------------------------------
for args in "" "8000" "8000 cat" "8000 -- " "0 -- cat" "70000 -- cat" "abc -- cat" "-1 -- cat" "８０００ -- cat"; do
    rc=0
    # shellcheck disable=SC2086
    python3 -I "$viewer" $args > "$tmp/o" 2> "$tmp/e" || rc=$?
    [[ $rc == 2 ]] || fail "arguments '$args': exit $rc, wanted 2"
    grep -q '^usage:' "$tmp/e" || fail "arguments '$args': no usage message"
done

# --- a binary-safe round trip, with a half-close ---------------------------------------------
port=$(free_port)
start "$port" cat
[[ $(round_trip "$port") == intact ]] || fail "the round trip through cat was not intact"
[[ $(round_trip "$port") == intact ]] || fail "a second connection was not intact"

# --- it listens on 127.0.0.1 only -------------------------------------------------------------
if command -v lsof >/dev/null 2>&1; then
    listeners=$(lsof -nP -a -p "$pid" -iTCP -sTCP:LISTEN 2>/dev/null | awk 'NR > 1 {print $9}' | sort -u | tr '\n' ' ')
    [[ $listeners == "127.0.0.1:$port " ]] || fail "listening on '$listeners', wanted only 127.0.0.1:$port"
fi

# --- a second viewer on the same port fails, status 1, with a message ---------------------------
rc=0
python3 -I "$viewer" "$port" -- cat > "$tmp/o2" 2> "$tmp/e2" || rc=$?
[[ $rc == 1 ]] || fail "a busy port: exit $rc, wanted 1"
grep -q 'cannot listen on 127.0.0.1' "$tmp/e2" || fail "a busy port: no message"

# --- Ctrl-C ends it with status 0 -------------------------------------------------------------
stop; [[ $stop_rc == 0 ]] || fail "an interrupt did not end the viewer with status 0 (status $stop_rc)"
python3 -c 'import socket,sys; socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=2)' "$port" 2>/dev/null &&
    fail "the port still accepts connections after the viewer stopped"

# --- a command that cannot run drops the connection but keeps the listener --------------------
port=$(free_port)
start "$port" /nonexistent/command
python3 - "$port" <<'EOF' || fail "a connection to a viewer with a missing command was not closed"
import socket, sys
s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=5)
s.sendall(b"hello")
try:
    assert s.recv(10) == b""      # closed: an end of stream ...
except ConnectionResetError:
    pass                          # ... or a reset, since "hello" was never read
EOF
kill -0 "$pid" 2>/dev/null || fail "the viewer exited when its command could not run"
grep -q 'cannot run /nonexistent/command' "$tmp/err" || fail "no message for a command that cannot run"
stop; [[ $stop_rc == 0 ]] || fail "interrupt after a failed command (status $stop_rc)"

# --- a command that exits early closes just that connection ----------------------------------
port=$(free_port)
start "$port" sh -c 'head -c 5'
python3 - "$port" <<'EOF' || fail "a short-lived command left its connection open"
import socket, sys
s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=5)
s.sendall(b"abcdefgh")
got = b""
try:
    while True:
        d = s.recv(100)
        if not d:
            break
        got += d
except ConnectionResetError:
    pass
assert got == b"abcde", got   # head -c 5 echoes five bytes, exits, and the stream ends
EOF
stop; [[ $stop_rc == 0 ]] || fail "interrupt after a short-lived command (status $stop_rc)"

# --- static: loopback only, no wildcard bind, standard library only ---------------------------
grep -qE '^HOST = "127\.0\.0\.1"$' "$viewer" || fail "the viewer does not pin its host to 127.0.0.1"
! grep -qE '0\.0\.0\.0|"::"|"" *,' "$viewer" || fail "the viewer mentions a wildcard address"
! grep -E '^(import|from) ' "$viewer" | grep -vE '^import (asyncio|signal|sys)$' | grep -q . || fail "the viewer imports something outside asyncio, signal and sys"

echo "test_viewer.sh: all passed"
