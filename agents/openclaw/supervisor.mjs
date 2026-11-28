// Container entrypoint for the contained OpenClaw agent (runs as node /config/supervisor.mjs).
//
// 1. Forwards 127.0.0.1:8443 (and ::1:8443 when available) to CADDY_IP:8443, the relay's
//    TLS front end on the hiveyard-buzz network, so the Buzz channel can use
//    wss://localhost:8443 and match the relay certificate for `localhost`.
// 2. Starts the OpenClaw Gateway and exits with its exit code.
//
// Node built-ins only. The SUPERVISOR_* variables exist for tests; the defaults are the
// real container values.
import net from 'node:net';
import { existsSync } from 'node:fs';
import { spawn, spawnSync } from 'node:child_process';

const env = process.env;
const die = (code, msg) => { console.error(`supervisor: ${msg}`); process.exit(code); };

const target = env.CADDY_IP ?? '';
if (!net.isIPv4(target)) die(64, 'CADDY_IP must be an IPv4 address');

const port = (name, dflt) => {
  const raw = env[name];
  if (raw === undefined) return dflt;
  const n = Number(raw);
  if (!/^[0-9]{1,5}$/.test(raw) || n < 1 || n > 65535) die(64, `${name} must be a port number`);
  return n;
};
const listenPort = port('SUPERVISOR_LISTEN_PORT', 8443);
const targetPort = port('SUPERVISOR_TARGET_PORT', 8443);

let childCmd = ['node', '/app/docker-entrypoint.mjs', 'node', '/app/openclaw.mjs', 'gateway'];
if (env.SUPERVISOR_CHILD_CMD !== undefined) {
  try { childCmd = JSON.parse(env.SUPERVISOR_CHILD_CMD); } catch { childCmd = null; }
  if (!Array.isArray(childCmd) || childCmd.length === 0 || !childCmd.every((a) => typeof a === 'string')) {
    die(64, 'SUPERVISOR_CHILD_CMD must be a JSON array of strings');
  }
}
const childCwd = env.SUPERVISOR_CHILD_CWD ?? '/app';

// One client connection piped to the target; either side failing or closing ends both.
const forward = (client) => {
  const upstream = net.connect(targetPort, target);
  const done = () => { client.destroy(); upstream.destroy(); };
  client.on('error', done);
  upstream.on('error', done); // refused or reset: drop this client, stay up
  client.on('close', done);
  upstream.on('close', done);
  client.pipe(upstream);
  upstream.pipe(client);
};

const v4 = net.createServer(forward);
v4.on('error', (e) => { child.kill('SIGTERM'); die(1, `cannot listen on 127.0.0.1:${listenPort}: ${e.code ?? e.message}`); });
v4.listen(listenPort, '127.0.0.1', () => {
  console.log(`supervisor: forwarding 127.0.0.1:${listenPort} -> ${target}:${targetPort}`);
});

// IPv6 loopback is best effort: a missing ::1 must not stop the agent.
const v6 = net.createServer(forward);
v6.on('error', () => {});
v6.listen(listenPort, '::1');

if (existsSync('/config/start-desktop.sh')) {
  env.XDG_RUNTIME_DIR = '/tmp/hiveyard-desktop';
  env.XAUTHORITY = env.XDG_RUNTIME_DIR + '/Xauthority';
  env.DISPLAY = ':1';
  const desktop = spawnSync('/bin/sh', ['/config/start-desktop.sh'], { stdio: 'inherit', timeout: 20000 });
  if (desktop.status !== 0) console.error('supervisor: TigerVNC startup failed; continuing with the gateway');
}

const child = spawn(childCmd[0], childCmd.slice(1), { cwd: childCwd, stdio: 'inherit' });
child.on('error', (e) => die(127, `cannot start ${childCmd[0]} in ${childCwd}: ${e.code ?? e.message}`));
for (const sig of ['SIGTERM', 'SIGINT']) process.on(sig, () => child.kill(sig));
child.on('exit', (code, sig) => process.exit(code ?? (sig ? 143 : 1)));
