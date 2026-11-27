#!/bin/bash
# Exercise agents/openclaw/supervisor.mjs with the host `node`: no containers, network
# beyond loopback, or credentials. The supervisor's child command and ports are
# overridden through SUPERVISOR_* environment variables; its defaults are the real ones.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
sup=$root/agents/openclaw/supervisor.mjs
fail() { echo "FAIL: $*" >&2; exit 1; }
command -v node >/dev/null 2>&1 || fail "node is required to run this test (the supervisor is a Node script); install Node and rerun"
tmp=$(mktemp -d)
cleanup() {
    local p
    for p in ${pids[@]+"${pids[@]}"}; do kill "$p" 2>/dev/null || true; done
    for p in ${pids[@]+"${pids[@]}"}; do wait "$p" 2>/dev/null || true; done
    rm -rf "$tmp"
}
trap cleanup EXIT

# --- helpers written into the temp dir ----------------------------------------
cat > "$tmp/freeport.mjs" <<'JS'
import net from 'node:net';
const s = net.createServer().listen(0, '127.0.0.1', () => { console.log(s.address().port); s.close(); });
JS
# Echo server: records each connection's close in a file; the line "bye" makes it hang up.
cat > "$tmp/echo.mjs" <<'JS'
import net from 'node:net'; import fs from 'node:fs';
const [port, log] = [Number(process.argv[2]), process.argv[3]];
net.createServer(c => {
  c.on('data', d => { if (d.toString().trim() === 'bye') c.destroy(); else c.write(d); });
  c.on('close', () => fs.appendFileSync(log, 'closed\n'));
  c.on('error', () => {});
}).listen(port, '127.0.0.1', () => fs.writeFileSync(log + '.ready', 'ok'));
JS
# Client: node client.mjs PORT ACTION. Prints one word describing what it saw.
cat > "$tmp/client.mjs" <<'JS'
import net from 'node:net';
const [port, action] = [Number(process.argv[2]), process.argv[3]];
const c = net.connect(port, '127.0.0.1'); let got = '';
const timer = setTimeout(() => { console.log('timeout'); process.exit(2); }, 5000);
c.on('error', () => {});
c.on('connect', () => { if (action !== 'idle') c.write(action === 'bye' ? 'bye\n' : 'ping\n'); });
c.on('data', d => { got += d; if (action === 'echo' && got === 'ping\n') { console.log('echoed'); c.end(); } });
c.on('close', () => { clearTimeout(timer); if (action !== 'echo') console.log(got === '' ? 'closed-empty' : 'closed-data'); process.exit(0); });
JS

freeport() { node "$tmp/freeport.mjs"; }
wait_for() { # wait_for DESCRIPTION CONDITION...: poll up to 10 s
    local what=$1 i; shift
    for i in $(seq 1 100); do if "$@" 2>/dev/null; then return 0; fi; sleep 0.1; done
    fail "timed out waiting for $what"
}
listening() { node -e "const c=require('net').connect($1,'127.0.0.1');c.on('connect',()=>process.exit(0));c.on('error',()=>process.exit(1))"; }
alive() { kill -0 "$1" 2>/dev/null; }

# A child that traps TERM, records it and exits 7; it must be reached by forwarding.
cat > "$tmp/child.mjs" <<'JS'
import fs from 'node:fs';
process.on('SIGTERM', () => { fs.writeFileSync(process.argv[2], 'term'); process.exit(7); });
fs.writeFileSync(process.argv[2] + '.up', 'up');
setInterval(() => {}, 1000);
JS

# --- 1: bad CADDY_IP exits 64 and starts nothing --------------------------------
for bad in '1.2.3.4;rm' '' 'not-an-ip' '999.1.1.1' '::1' '1.2.3.4 '; do
    rm -f "$tmp/spawned"
    rc=0
    CADDY_IP=$bad SUPERVISOR_CHILD_CMD="[\"sh\",\"-c\",\"touch $tmp/spawned\"]" SUPERVISOR_CHILD_CWD=/ \
        SUPERVISOR_LISTEN_PORT=1 node "$sup" >"$tmp/out" 2>"$tmp/err" || rc=$?
    [[ $rc == 64 ]] || fail "CADDY_IP='$bad' exited $rc, wanted 64"
    [[ -s $tmp/err ]] || fail "CADDY_IP='$bad': no message on stderr"
    [[ ! -e $tmp/spawned ]] || fail "CADDY_IP='$bad': the child was started"
done
rc=0; env -u CADDY_IP SUPERVISOR_CHILD_CMD='["true"]' node "$sup" >/dev/null 2>&1 || rc=$?
[[ $rc == 64 ]] || fail "unset CADDY_IP exited $rc, wanted 64"

# --- 2: round trip, close propagation, refused target, SIGTERM forwarding --------
lport=$(freeport); tport=$(freeport)
CADDY_IP=127.0.0.1 SUPERVISOR_LISTEN_PORT=$lport SUPERVISOR_TARGET_PORT=$tport SUPERVISOR_CHILD_CWD=/ \
    SUPERVISOR_CHILD_CMD="[\"node\",\"$tmp/child.mjs\",\"$tmp/term\"]" \
    node "$sup" >"$tmp/sup.out" 2>"$tmp/sup.err" &
supid=$!; pids+=("$supid")
wait_for "the forwarder to listen" listening "$lport"
wait_for "the child to start" test -e "$tmp/term.up"

# 2a: target refuses (nothing listens on tport yet): the client is dropped, supervisor stays up.
for i in 1 2 3; do
    [[ $(node "$tmp/client.mjs" "$lport" echo-wait 2>/dev/null || true) == closed-empty ]] || fail "refused target: client was not closed cleanly (attempt $i)"
done
alive "$supid" || fail "the supervisor exited when the target refused"

# 2b: the target comes up: the next connection is served (echo round trip).
node "$tmp/echo.mjs" "$tport" "$tmp/echo.log" & pids+=("$!")
wait_for "the echo server" test -e "$tmp/echo.log.ready"
[[ $(node "$tmp/client.mjs" "$lport" echo) == echoed ]] || fail "echo round trip through the forwarder failed"

# 2c: client close closes the target-side socket.
wait_for "the target side to close after the client closed" grep -q closed "$tmp/echo.log"

# 2d: target close closes the client.
: > "$tmp/echo.log"
[[ $(node "$tmp/client.mjs" "$lport" bye) == closed-empty ]] || fail "client was not closed when the target hung up"
wait_for "the target side close record" grep -q closed "$tmp/echo.log"
alive "$supid" || fail "the supervisor exited after a connection closed"

# 2e: SIGTERM reaches the child, and the supervisor exits with the child's code.
kill -TERM "$supid"
rc=0; wait "$supid" || rc=$?
[[ $rc == 7 ]] || fail "supervisor exited $rc after SIGTERM, wanted the child's 7"
[[ $(cat "$tmp/term" 2>/dev/null) == term ]] || fail "the child never received SIGTERM"

# --- 3: exit-code propagation without a signal; killed child gives 143; SIGINT forwarded
run_sup() { # run_sup CHILD_JSON: run to completion, rc in $rc
    rc=0
    CADDY_IP=127.0.0.1 SUPERVISOR_LISTEN_PORT=$(freeport) SUPERVISOR_TARGET_PORT=1 SUPERVISOR_CHILD_CWD=/ \
        SUPERVISOR_CHILD_CMD=$1 node "$sup" >/dev/null 2>"$tmp/err" || rc=$?
}
run_sup '["sh","-c","exit 3"]'
[[ $rc == 3 ]] || fail "child exit 3 became $rc"
run_sup '["sh","-c","exit 0"]'
[[ $rc == 0 ]] || fail "child exit 0 became $rc"
run_sup '["sh","-c","kill -KILL $$"]'
[[ $rc == 143 ]] || fail "a child killed by a signal became $rc, wanted 143"
rm -f "$tmp/int"
cat > "$tmp/intchild.mjs" <<'JS'
import fs from 'node:fs';
process.on('SIGINT', () => { fs.writeFileSync(process.argv[2], 'int'); process.exit(9); });
fs.writeFileSync(process.argv[2] + '.up', 'up');
setInterval(() => {}, 1000);
JS
CADDY_IP=127.0.0.1 SUPERVISOR_LISTEN_PORT=$(freeport) SUPERVISOR_TARGET_PORT=1 SUPERVISOR_CHILD_CWD=/ \
    SUPERVISOR_CHILD_CMD="[\"node\",\"$tmp/intchild.mjs\",\"$tmp/int\"]" node "$sup" >/dev/null 2>&1 &
supid=$!; pids+=("$supid")
wait_for "the SIGINT child to start" test -e "$tmp/int.up"
kill -INT "$supid"
rc=0; wait "$supid" || rc=$?
[[ $rc == 9 ]] || fail "supervisor exited $rc after SIGINT, wanted the child's 9"
[[ $(cat "$tmp/int") == int ]] || fail "the child never received SIGINT"

# --- 4: the real defaults, observed behaviourally --------------------------------
realnode=$(command -v node)

# 4a: the default child command and stdio. A stub `node` first on PATH records its argv
# and working directory, prints a marker (stdio is inherited) and exits 5.
mkdir "$tmp/stubbin" "$tmp/fakeapp"
cat > "$tmp/stubbin/node" <<STUB
#!/bin/sh
{ for a in "\$@"; do printf 'arg:%s\n' "\$a"; done; printf 'cwd:%s\n' "\$(pwd -P)"; } > "$tmp/stub.log"
echo stub-child-stdout
exit 5
STUB
chmod +x "$tmp/stubbin/node"
want_argv=$(printf 'arg:%s\n' /app/docker-entrypoint.mjs node /app/openclaw.mjs gateway)
run_default() { # run_default [ENV=VALUE...]: supervisor with no command override, stub node on PATH
    rc=0; rm -f "$tmp/stub.log"
    env CADDY_IP=127.0.0.1 SUPERVISOR_LISTEN_PORT=$(freeport) SUPERVISOR_TARGET_PORT=1 PATH="$tmp/stubbin:$PATH" "$@" \
        "$realnode" "$sup" >"$tmp/out" 2>"$tmp/err" || rc=$?
}
# The working directory can be redirected only to prove the option reaches spawn ...
run_default SUPERVISOR_CHILD_CWD="$tmp/fakeapp"
[[ $rc == 5 ]] || { cat "$tmp/err" >&2; fail "default child run exited $rc, wanted the stub's 5"; }
[[ $(grep -v '^cwd:' "$tmp/stub.log") == "$want_argv" ]] || { cat "$tmp/stub.log" >&2; fail "default child argv is not exactly: node /app/docker-entrypoint.mjs node /app/openclaw.mjs gateway"; }
[[ $(grep '^cwd:' "$tmp/stub.log") == "cwd:$(cd "$tmp/fakeapp" && pwd -P)" ]] || fail "child did not run in the configured directory"
grep -qx stub-child-stdout "$tmp/out" || fail "child stdout is not inherited"
# ... and the default is /app: where /app does not exist (a developer Mac) the spawn must fail
# naming it; where it exists the child must run there.
if [[ -d /app ]]; then
    run_default
    [[ $(grep '^cwd:' "$tmp/stub.log") == "cwd:$(cd /app && pwd -P)" ]] || fail "default child cwd is not /app"
else
    run_default
    [[ $rc == 127 ]] || fail "without /app the default cwd should fail the spawn (exit 127), got $rc"
    grep -qF ' /app' "$tmp/err" || { cat "$tmp/err" >&2; fail "the failure does not name the default cwd /app"; }
fi

# 4b: the listener is bound to loopback only. Run with the default host, connect to the
# port through every non-loopback IPv4 address of this machine: it must be refused.
cat > "$tmp/probe.mjs" <<'JS'
import net from 'node:net';
const [host, port] = [process.argv[2], Number(process.argv[3])];
const c = net.connect({ host, port, timeout: 3000 });
c.on('connect', () => { console.log('connected'); c.destroy(); });
c.on('timeout', () => { console.log('timeout'); c.destroy(); });
c.on('error', (e) => console.log(e.code === 'ECONNREFUSED' ? 'refused' : `error-${e.code}`));
JS
extra_ips=$(node -e 'const os=require("os");for(const l of Object.values(os.networkInterfaces()))for(const a of l)if(a.family==="IPv4"&&!a.internal)console.log(a.address)')
bind_port=$(freeport)
CADDY_IP=127.0.0.1 SUPERVISOR_LISTEN_PORT=$bind_port SUPERVISOR_TARGET_PORT=1 SUPERVISOR_CHILD_CWD=/ \
    SUPERVISOR_CHILD_CMD="[\"node\",\"$tmp/child.mjs\",\"$tmp/bind\"]" node "$sup" >/dev/null 2>&1 &
supid=$!; pids+=("$supid")
wait_for "the forwarder to listen" listening "$bind_port"
if [[ -z $extra_ips ]]; then
    echo "skip: no non-loopback IPv4 interface on this machine; the loopback-only bind is not checked" >&2
else
    for ip in $extra_ips; do
        [[ $(node "$tmp/probe.mjs" "$ip" "$bind_port") == refused ]] || fail "the forwarder accepts connections on $ip (it must listen on loopback only)"
    done
fi
kill -TERM "$supid"; wait "$supid" 2>/dev/null || true

# 4c: the default port is 8443. Only checkable when the port is free here.
if ! listening 8443 && [[ $(node "$tmp/probe.mjs" ::1 8443) != connected ]]; then
    CADDY_IP=127.0.0.1 SUPERVISOR_TARGET_PORT=1 SUPERVISOR_CHILD_CWD=/ \
        SUPERVISOR_CHILD_CMD="[\"node\",\"$tmp/child.mjs\",\"$tmp/bind8443\"]" node "$sup" >/dev/null 2>&1 &
    supid=$!; pids+=("$supid")
    wait_for "the forwarder to listen on its default port 8443" listening 8443
    for ip in $extra_ips; do
        [[ $(node "$tmp/probe.mjs" "$ip" 8443) == refused ]] || fail "the default listener accepts connections on $ip"
    done
    kill -TERM "$supid"; wait "$supid" 2>/dev/null || true
else
    echo "skip: port 8443 is in use on this machine; the default listen port is not checked" >&2
fi

echo "test_supervisor: ok"
