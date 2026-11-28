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

# --- limits: a silent connection costs no process; the cap holds -------------------------------
spawns=$tmp/spawns
port=$(free_port)
start "$port" sh -c 'echo x >> "$1"; exec cat' _ "$spawns"
python3 - "$port" 40 <<'EOF'
import socket, sys, time
port, n = int(sys.argv[1]), int(sys.argv[2])
conns = [socket.create_connection(("127.0.0.1", port), timeout=5) for _ in range(n)]
time.sleep(1.5)          # 40 silent connections for a moment: nothing may be started for them
EOF
[[ ! -s $spawns ]] || fail "silent connections started $(wc -l < "$spawns") commands, wanted 0"
# 40 connections that each send a byte and hold: at most MAX_CONNECTIONS (32) are served
python3 - "$port" 40 <<'EOF' || fail "the connection cap did not hold"
import socket, sys, time
port, n = int(sys.argv[1]), int(sys.argv[2])
conns = [socket.create_connection(("127.0.0.1", port), timeout=5) for _ in range(n)]
for c in conns:
    c.sendall(b"x")
time.sleep(2.5)
closed = 0
for c in conns:
    c.settimeout(0.05)
    try:
        d = c.recv(10)
        if d == b"":
            closed += 1
    except socket.timeout:
        pass
    except ConnectionError:
        closed += 1
assert 6 <= closed <= 8, "closed by the viewer: %d, wanted 8 (40 - 32)" % closed
EOF
n=$(wc -l < "$spawns" | tr -d ' ')
[[ $n == 32 ]] || fail "$n commands were started for 40 connections, wanted exactly 32"
stop; [[ $stop_rc == 0 ]] || fail "interrupt after the cap test (status $stop_rc)"

# --- no command outlives the viewer, whichever signal ends it ---------------------------------
# The command ignores stdin EOF (it sleeps), so only the viewer's own cleanup can end it.
for sig in INT TERM HUP; do
    port=$(free_port)
    pidfile=$tmp/child.pid; rm -f "$pidfile"
    start "$port" sh -c 'echo $$ > "$1"; exec sleep 1000' _ "$pidfile"
    python3 - "$port" <<'EOF' &
import socket, sys, time
s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=5)
s.sendall(b"x")
time.sleep(8)
EOF
    client=$!
    for i in $(seq 1 50); do [[ -s $pidfile ]] && break; sleep 0.1; done
    [[ -s $pidfile ]] || fail "SIG$sig: the command was not started"
    child=$(cat "$pidfile")
    kill -0 "$child" 2>/dev/null || fail "SIG$sig: the command is not running before the signal"
    kill -"$sig" "$pid"
    stop_rc=0; wait "$pid" || stop_rc=$?; pid=""
    [[ $stop_rc == 0 ]] || fail "SIG$sig: the viewer exited with $stop_rc, wanted 0"
    ! grep -q Traceback "$tmp/err" || { cat "$tmp/err" >&2; fail "SIG$sig: a traceback"; }
    kill -0 "$child" 2>/dev/null && { kill "$child" 2>/dev/null; fail "SIG$sig: the command (pid $child) outlived the viewer"; }
    kill "$client" 2>/dev/null || true; wait "$client" 2>/dev/null || true
done

# --- a signal right after "listening" is a clean stop, not a traceback -------------------------
for i in 1 2 3 4 5; do
    port=$(free_port)
    start "$port" cat
    kill -INT "$pid"
    stop_rc=0; wait "$pid" || stop_rc=$?; pid=""
    [[ $stop_rc == 0 ]] || { cat "$tmp/err" >&2; fail "an immediate SIGINT ended with status $stop_rc"; }
    ! grep -q Traceback "$tmp/err" || { cat "$tmp/err" >&2; fail "an immediate SIGINT printed a traceback"; }
done

# --- a command that fails by itself is said once ---------------------------------------------
port=$(free_port)
start "$port" sh -c 'exit 3'
for i in 1 2; do
    python3 - "$port" <<'EOF'
import socket, sys
s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=5)
s.sendall(b"x")
try:
    s.recv(10)
except ConnectionError:
    pass
EOF
done
sleep 0.3
[[ $(grep -c 'exited with status 3 before replying' "$tmp/err") == 1 ]] || { cat "$tmp/err" >&2; fail "the failing command was not reported exactly once"; }
stop; [[ $stop_rc == 0 ]] || fail "interrupt after a failing command"

# --- static: loopback only, no wildcard bind, standard library only ---------------------------
grep -qE '^HOST = "127\.0\.0\.1"$' "$viewer" || fail "the viewer does not pin its host to 127.0.0.1"
! grep -qE '0\.0\.0\.0|"::"|"" *,' "$viewer" || fail "the viewer mentions a wildcard address"
! grep -E '^(import|from) ' "$viewer" | grep -vE '^import (asyncio|signal|sys)$' | grep -q . || fail "the viewer imports something outside asyncio, signal and sys"

# RFB servers speak first. Verify the default HTTP gate still has its own tests above.
port=$(free_port)
python3 -I "$viewer" "$port" --server-first -- bash -c 'printf "RFB 003.008\n"; exec cat' > "$tmp/out" 2> "$tmp/err" &
pid=$!
python3 - "$port" <<'PYTHON'
import socket, sys, time
for _ in range(50):
    try:
        conn = socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=2)
        break
    except ConnectionRefusedError:
        time.sleep(.1)
else:
    raise SystemExit("VNC forwarder did not start")
with conn, conn.makefile("rb") as stream:
    assert stream.read(12) == b"RFB 003.008\n"
    conn.sendall(b"client reply\x00")
    assert stream.read(13) == b"client reply\x00"
PYTHON
stop
echo "test_viewer.sh: all passed"
