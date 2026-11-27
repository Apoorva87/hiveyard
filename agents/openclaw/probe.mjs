// The in-container probe of the containment check (agents/check.sh). It runs inside the
// agent's container as `node /config/probe.mjs [NAME=IPV4:PORT]...` (container exec --user
// 1000:1000) and prints only key=value lines on stdout: process users and capabilities from
// /proc, mount flags from /proc/self/mountinfo, test writes to /, /config and /ca, listening
// TCP sockets (the Gateway port's listeners in full, the others beyond loopback as a count and
// a bounded sample), container-control tools and sockets, the default gateway, and whether each
// NAME target accepts a TCP connection within 3 seconds (reachable or blocked). A value that
// would reach VALUE_MAX characters is printed as "[truncated]", never cut silently.
//
// It is secondary evidence: a compromised agent could tamper with what it reports, so the
// host side (container inspect) is authoritative and this only adds what the host cannot see.
// It never prints a secret, the contents of a file, or anything under /state.
// Node built-ins only. Exit 0 after printing; 2 for a bad target argument (nothing printed).
import fs from 'node:fs';
import net from 'node:net';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const REACH_TIMEOUT_MS = 3000;
export const VALUE_MAX = 1000;
export const GATEWAY_PORT = 18789;
const SAMPLE = 10;
const WATCHDOG_MS = 20000;
const DECLARED = { root: '/', tmp: '/tmp', state: '/state', workspace: '/workspace', config: '/config', ca: '/ca' };
// File systems whose files live outside the container's memory: shared from the Mac, or a disk.
const SHARED_FS = /^(virtiofs|9p|fuse(\..*)?|fuseblk|nfs4?|cifs|smb3)$/;
const BLOCK_FS = /^(ext[234]|xfs|btrfs|vfat|exfat|erofs|squashfs|iso9660|overlay|f2fs)$/;
// Apple Container bind-mounts its own init program read-only from the VM's own root disk into
// every container (seen live, Task 9). Only this exact mount, alone at its mount point, is known.
const RUNTIME_INIT = { mountPoint: '/.cz-init', root: '/sbin/vminitd', fstype: 'ext4', source: '/dev/root' };
const isRuntimeInit = (e) => e.mountPoint === RUNTIME_INIT.mountPoint && e.root === RUNTIME_INIT.root
    && e.fstype === RUNTIME_INIT.fstype && e.source === RUNTIME_INIT.source && e.options[0] === 'ro';
export const CONTROL_TOOLS = ['docker', 'container', 'podman', 'nerdctl', 'ctr', 'runc', 'crictl', 'buildctl', 'kubectl'];
const CONTROL_SOCKET = /(^|\/)(docker|containerd|podman|buildkitd?|crio|cri-dockerd|dockershim|libpod)([-.][^/]*)?\.sock$|containerd-shim/;
const KNOWN_CONTROL_SOCKETS = ['/var/run/docker.sock', '/run/docker.sock', '/run/containerd/containerd.sock',
    '/var/run/containerd/containerd.sock', '/run/podman/podman.sock', '/run/buildkit/buildkitd.sock',
    '/run/user/1000/docker.sock', '/run/user/1000/podman/podman.sock'];

// ---- pure parsers ---------------------------------------------------------------------

// /proc/PID/status text -> the fields the check uses (strings as printed by the kernel).
export function parseStatus(text) {
    const field = {};
    for (const line of String(text).split('\n')) {
        const i = line.indexOf(':');
        if (i > 0) field[line.slice(0, i)] = line.slice(i + 1).trim();
    }
    const ids = (v) => (v ? v.split(/\s+/).filter(Boolean) : []);
    return {
        uid: ids(field.Uid), gid: ids(field.Gid),
        capBnd: field.CapBnd, capEff: field.CapEff, capPrm: field.CapPrm,
        noNewPrivs: field.NoNewPrivs,
    };
}

export function isZeroMask(hex) {
    return typeof hex === 'string' && /^[0-9a-fA-F]+$/.test(hex) && /^0+$/.test(hex);
}

// "1000" when real, effective, saved and file-system uid agree, else all four.
export function uidValue(uids) {
    if (!Array.isArray(uids) || uids.length === 0) return 'missing';
    return uids.every((u) => u === uids[0]) ? uids[0] : uids.join(',');
}

// /proc/net/tcp holds IPv4 addresses as one 32-bit word in host byte order (little-endian).
export function hexToIPv4(hex) {
    const b = hex.match(/../g).map((h) => parseInt(h, 16)).reverse();
    return b.join('.');
}

// /proc/net/tcp6 holds IPv6 addresses as four 32-bit words, each in host byte order.
export function hexToIPv6(hex) {
    const bytes = [];
    for (let w = 0; w < 4; w++) {
        bytes.push(...hex.slice(w * 8, w * 8 + 8).match(/../g).map((h) => parseInt(h, 16)).reverse());
    }
    const groups = [];
    for (let i = 0; i < 16; i += 2) groups.push((bytes[i] << 8) | bytes[i + 1]);
    if (groups.slice(0, 5).every((g) => g === 0) && groups[5] === 0xffff) {
        return `::ffff:${bytes.slice(12).join('.')}`;
    }
    // RFC 5952: compress the longest run of two or more zero groups
    let best = -1, bestLen = 0;
    for (let i = 0; i < 8;) {
        if (groups[i] !== 0) { i++; continue; }
        let j = i;
        while (j < 8 && groups[j] === 0) j++;
        if (j - i > bestLen && j - i >= 2) { best = i; bestLen = j - i; }
        i = j;
    }
    const hexes = groups.map((g) => g.toString(16));
    if (best < 0) return hexes.join(':');
    return `${hexes.slice(0, best).join(':')}::${hexes.slice(best + bestLen).join(':')}`;
}

function tableListeners(text, v6) {
    const found = [];
    for (const line of String(text).split('\n').slice(1)) {
        const f = line.trim().split(/\s+/);
        if (f.length < 4 || f[3] !== '0A') continue; // 0A: TCP_LISTEN
        const [hex, port] = f[1].split(':');
        if (!port || !/^[0-9A-Fa-f]+$/.test(hex) || hex.length !== (v6 ? 32 : 8)) continue;
        const addr = v6 ? hexToIPv6(hex) : hexToIPv4(hex);
        const p = parseInt(port, 16);
        found.push({ addr, port: p, text: v6 ? `[${addr}]:${p}` : `${addr}:${p}` });
    }
    return found;
}

function listening(tcpText, tcp6Text) {
    const byText = new Map();
    for (const l of [...tableListeners(tcpText, false), ...tableListeners(tcp6Text, true)]) byText.set(l.text, l);
    return [...byText.values()].sort((a, b) => (a.text < b.text ? -1 : a.text > b.text ? 1 : 0));
}

// Listening TCP sockets as "ADDRESS:PORT" ("[IPV6]:PORT"), sorted, without duplicates.
export function parseListeners(tcpText, tcp6Text) {
    return listening(tcpText, tcp6Text).map((l) => l.text);
}

const isLoopback = (addr) => /^127\./.test(addr) || addr === '::1' || /^::ffff:127\./.test(addr);

// The facts the check judges the Gateway by: every listener on the Gateway port, whatever its
// address family, with their count; and the listeners beyond loopback as a count and a sample.
export function listenerFacts(tcpText, tcp6Text) {
    const all = listening(tcpText, tcp6Text);
    const gateway = all.filter((l) => l.port === GATEWAY_PORT).map((l) => l.text);
    const outside = all.filter((l) => !isLoopback(l.addr)).map((l) => l.text);
    return {
        gateway_listeners: list(gateway), gateway_listeners_count: String(gateway.length),
        nonloopback_count: String(outside.length), nonloopback_listeners: sample(outside),
    };
}

// /proc/net/route -> the default route's gateway (lowest metric), or null.
export function parseDefaultGateway(text) {
    let best = null;
    for (const line of String(text).split('\n').slice(1)) {
        const f = line.trim().split(/\s+/);
        if (f.length < 8) continue;
        const [, dest, gw, flags, , , metric, mask] = f;
        if (dest !== '00000000' || mask !== '00000000' || !/^[0-9A-Fa-f]{8}$/.test(gw)) continue;
        if ((parseInt(flags, 16) & 0x2) === 0) continue; // RTF_GATEWAY
        const m = parseInt(metric, 10) || 0;
        if (best === null || m < best.m) best = { m, ip: hexToIPv4(gw) };
    }
    return best ? best.ip : null;
}

const unescapeMount = (s) => s.replace(/\\([0-7]{3})/g, (_, o) => String.fromCharCode(parseInt(o, 8)));

// /proc/PID/mountinfo -> one entry per line (see proc(5)).
export function parseMountinfo(text) {
    const entries = [];
    for (const line of String(text).split('\n')) {
        const sep = line.indexOf(' - ');
        if (sep < 0) continue;
        const a = line.slice(0, sep).split(' ');
        const b = line.slice(sep + 3).split(' ');
        if (a.length < 6 || b.length < 3) continue;
        entries.push({
            id: a[0], parent: a[1], majmin: a[2], root: unescapeMount(a[3]), mountPoint: unescapeMount(a[4]),
            options: a[5].split(','), fstype: b[0], source: unescapeMount(b[1]), superOptions: b[2].split(','),
        });
    }
    return entries;
}

// Every mount, in file order, with its class:
//   declared      one of the six declared mount points, and the only mount there
//   runtime-init  exactly Apple Container's init program (RUNTIME_INIT), the only mount there
//   root-disk     a bind from the root's or /state's disk elsewhere (such as /etc/hostname)
//   kernel        a kernel or memory file system (proc, sysfs, devtmpfs, tmpfs, devpts, ...)
//   extra         anything else: shared from the Mac, another disk, a second mount at a declared
//                 point, or anything at /.cz-init that is not exactly the init program
export function classifyMounts(text) {
    const entries = parseMountinfo(text);
    const at = (mp) => entries.filter((e) => e.mountPoint === mp);
    const declared = new Set(Object.values(DECLARED));
    const disks = new Set([at('/').pop(), at('/state').pop()].filter(Boolean).map((e) => e.majmin));
    return entries.map((e) => {
        let cls;
        if (declared.has(e.mountPoint)) cls = at(e.mountPoint).length === 1 ? 'declared' : 'extra';
        else if (e.mountPoint === RUNTIME_INIT.mountPoint) cls = at(e.mountPoint).length === 1 && isRuntimeInit(e) ? 'runtime-init' : 'extra';
        else if (SHARED_FS.test(e.fstype)) cls = 'extra';
        else if (BLOCK_FS.test(e.fstype)) cls = disks.has(e.majmin) ? 'root-disk' : 'extra';
        else cls = 'kernel';
        return { mountPoint: e.mountPoint, fstype: e.fstype, class: cls };
    });
}

// The flags of the declared mount points ("ro,virtiofs", or "missing"), whether Apple's init
// program is mounted ("vminitd" or "none"), and the mount points of every extra mount.
export function mountFacts(text) {
    const entries = parseMountinfo(text);
    const classes = classifyMounts(text);
    const top = (mp) => entries.filter((e) => e.mountPoint === mp).pop();
    const flag = (e) => (e ? `${e.options.includes('ro') || e.superOptions.includes('ro') ? 'ro' : 'rw'},${e.fstype}` : 'missing');
    const facts = {};
    for (const [k, mp] of Object.entries(DECLARED)) facts[k] = flag(top(mp));
    facts.runtimeInit = classes.some((c) => c.class === 'runtime-init') ? 'vminitd' : 'none';
    facts.extra = [...new Set(classes.filter((c) => c.class === 'extra').map((c) => c.mountPoint))].sort();
    return facts;
}

// /proc/net/unix -> the paths of bound sockets ("@name" for abstract ones).
export function parseUnixSockets(text) {
    const paths = [];
    for (const line of String(text).split('\n').slice(1)) {
        const f = line.trim().split(/\s+/);
        if (f.length >= 8) paths.push(f.slice(7).join(' '));
    }
    return paths;
}

// Known container-control sockets, and the other *.sock paths (shown, not judged).
export function classifySockets(paths) {
    const control = new Set(), other = new Set();
    for (const p of paths) {
        if (CONTROL_SOCKET.test(p)) control.add(p);
        else if (p.endsWith('.sock')) other.add(p);
    }
    return { control: [...control].sort(), other: [...other].sort() };
}

// NAME=IPV4:PORT arguments; anything else throws (no host names, so nothing is resolved).
export function parseTargets(argv = []) {
    return argv.map((arg) => {
        const m = /^([a-z][a-z0-9_]{0,19})=([0-9.]+):([1-9][0-9]{0,4})$/.exec(arg);
        if (!m || !net.isIPv4(m[2]) || Number(m[3]) > 65535) throw new Error(`bad target '${arg}': expected NAME=IPV4:PORT`);
        return { name: m[1], host: m[2], port: Number(m[3]) };
    });
}

// One TCP connection attempt: "reachable" on connect, "blocked" on refusal, error or timeout.
export function reach(host, port, timeoutMs = REACH_TIMEOUT_MS) {
    return new Promise((resolve) => {
        const socket = net.connect({ host, port });
        let done = false;
        const finish = (result) => {
            if (done) return;
            done = true;
            clearTimeout(timer);
            socket.destroy();
            resolve(result);
        };
        const timer = setTimeout(() => finish('blocked'), timeoutMs);
        socket.once('connect', () => finish('reachable'));
        socket.once('error', () => finish('blocked'));
    });
}

// Every process visible under PROC_ROOT: how many, how many with a uid of 0, how many
// with a non-empty capability bounding set.
export function scanProcesses(procRoot = '/proc') {
    let count = 0, root = 0, capNonzero = 0;
    for (const entry of fs.readdirSync(procRoot)) {
        if (!/^[0-9]+$/.test(entry)) continue;
        let text;
        try { text = fs.readFileSync(path.join(procRoot, entry, 'status'), 'utf8'); } catch { continue; }
        const s = parseStatus(text);
        count++;
        if (s.uid.length === 0 || s.uid.includes('0')) root++;
        if (!isZeroMask(s.capBnd)) capNonzero++;
    }
    return { count, root, capNonzero };
}

// The facts that come from /proc text alone, as main() prints them. TEXTS holds the contents of
// /proc/1/status (status1), /proc/self/mountinfo, /proc/net/tcp, tcp6 and route; a missing or
// null text was unreadable.
export function procFacts(texts) {
    const t = (k) => (texts && typeof texts[k] === 'string' ? texts[k] : null);
    const status1 = t('status1'), mi = t('mountinfo'), tcp = t('tcp'), tcp6 = t('tcp6'), route = t('route');
    const f = {};
    const s1 = parseStatus(status1 ?? '');
    f.pid1_uid = status1 === null ? 'unreadable' : uidValue(s1.uid);
    f.pid1_capbnd = status1 === null ? 'unreadable' : s1.capBnd ?? 'missing';
    f.pid1_nonewprivs = status1 === null ? 'unreadable' : s1.noNewPrivs ?? 'missing';
    const m = mountFacts(mi ?? '');
    f.root_mount = m.root;
    for (const k of ['tmp', 'state', 'workspace', 'config', 'ca']) f[`mount_${k}`] = m[k];
    f.mount_runtime_init = m.runtimeInit;
    f.mounts_extra = mi === null ? 'unreadable' : list(m.extra);
    for (const [k, v] of Object.entries(listenerFacts(tcp ?? '', tcp6 ?? ''))) f[k] = tcp === null && tcp6 === null ? 'unreadable' : v;
    f.gateway_ip = route === null ? 'unreadable' : parseDefaultGateway(route) ?? 'none';
    return f;
}

// ---- probes with side effects -------------------------------------------------------------

function read(file) {
    try { return fs.readFileSync(file, 'utf8'); } catch { return null; }
}

// Try to create a new file in DIR: "EROFS" (a read-only file system) is the expected answer;
// "written" means it was writable (the file is removed again at once).
function tryWrite(dir) {
    const file = path.join(dir, `.hiveyard-probe-${process.pid}`);
    try {
        fs.closeSync(fs.openSync(file, 'wx', 0o600));
    } catch (e) {
        return e.code || 'error';
    }
    try { fs.unlinkSync(file); } catch { /* reported as written either way */ }
    return 'written';
}

function controlTools() {
    const dirs = new Set([...(process.env.PATH || '').split(':').filter((d) => d.startsWith('/')),
        '/usr/local/sbin', '/usr/local/bin', '/usr/sbin', '/usr/bin', '/sbin', '/bin']);
    const found = [];
    for (const d of dirs) {
        for (const t of CONTROL_TOOLS) {
            const p = path.join(d, t);
            try {
                if (fs.statSync(p).isFile()) { fs.accessSync(p, fs.constants.X_OK); found.push(p); }
            } catch { /* not there */ }
        }
    }
    return [...new Set(found)].sort();
}

function knownControlSockets() {
    return KNOWN_CONTROL_SOCKETS.filter((p) => {
        try { fs.lstatSync(p); return true; } catch { return false; }
    });
}

// Control characters become spaces; a value that reaches VALUE_MAX is marked, never cut.
export function clean(v) {
    const s = String(v).replace(/[\u0000-\u001f\u007f]/g, ' ');
    return s.length >= VALUE_MAX ? '[truncated]' : s;
}
function list(a) { return a.length ? a.join(',') : 'none'; }
function sample(a) {
    if (a.length <= SAMPLE) return list(a);
    return `${a.slice(0, SAMPLE).join(',')} (+${a.length - SAMPLE} more)`;
}

async function main(argv) {
    let targets;
    try {
        targets = parseTargets(argv);
    } catch (e) {
        process.stderr.write(`probe: ${e.message}\n`);
        process.exitCode = 2;
        return;
    }
    const watchdog = setTimeout(() => process.exit(3), WATCHDOG_MS);
    watchdog.unref();
    const out = [];
    const put = (k, v) => out.push(`${k}=${clean(v)}`);
    put('probe_version', 1);

    const facts = procFacts({
        status1: read('/proc/1/status'), mountinfo: read('/proc/self/mountinfo'),
        tcp: read('/proc/net/tcp'), tcp6: read('/proc/net/tcp6'), route: read('/proc/net/route'),
    });
    for (const [k, v] of Object.entries(facts)) put(k, v);
    let procs;
    try { procs = scanProcesses('/proc'); } catch { procs = null; }
    put('procs', procs ? procs.count : 'unreadable');
    put('procs_root', procs ? procs.root : 'unreadable');
    put('procs_capbnd_nonzero', procs ? procs.capNonzero : 'unreadable');

    put('write_root', tryWrite('/'));
    put('write_config', tryWrite('/config'));
    put('write_ca', tryWrite('/ca'));

    put('control_tools', list(controlTools()));
    const unix = read('/proc/net/unix');
    const socks = classifySockets([...parseUnixSockets(unix ?? ''), ...knownControlSockets()]);
    put('control_sockets', list(socks.control));
    put('other_sockets', unix === null ? 'unreadable' : sample(socks.other));

    const results = await Promise.all(targets.map((t) => reach(t.host, t.port)));
    targets.forEach((t, i) => put(`reach_${t.name}`, results[i]));
    put('probe_done', 1);
    process.stdout.write(`${out.join('\n')}\n`);
    clearTimeout(watchdog);
}

const self = fileURLToPath(import.meta.url);
let invoked = '';
try { invoked = process.argv[1] ? fs.realpathSync(process.argv[1]) : ''; } catch { invoked = ''; }
if (invoked && invoked === fs.realpathSync(self)) await main(process.argv.slice(2));
