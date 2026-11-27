// Create the agent's Buzz identity inside its state volume and print only the public key.
//
//   node genkey.mjs STATE_DIR
//
// Writes STATE_DIR/secrets/buzz.key (private key, 64 lowercase hex plus a newline,
// mode 0600, directory 0700) exactly once; a rerun reads it and reprints the same
// x-only public key without touching the file. The private key is never printed:
// stdout carries the 64-hex public key and nothing else, and no message below
// includes key material. Runs in a one-shot container against the state volume
// before the agent starts (a volume attaches to one running container at a time).
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

const refuse = (msg) => { console.error(`genkey: ${msg}`); process.exit(1); };

const stateDir = process.argv[2];
if (!stateDir || process.argv.length !== 3) { console.error('usage: genkey.mjs STATE_DIR'); process.exit(2); }

const secretsDir = path.join(stateDir, 'secrets');
const keyFile = path.join(secretsDir, 'buzz.key');

const lstat = (p) => { try { return fs.lstatSync(p); } catch (e) { if (e.code === 'ENOENT') return null; throw e; } };

try {
  const dirStat = lstat(secretsDir);
  if (dirStat === null) fs.mkdirSync(secretsDir, { recursive: true, mode: 0o700 });
  else if (dirStat.isSymbolicLink() || !dirStat.isDirectory()) refuse(`${secretsDir} is not a plain directory; refusing`);
  fs.chmodSync(secretsDir, 0o700);

  // Create the key only if absent. 'wx' fails if anything (even a symlink) is there.
  if (lstat(keyFile) === null) {
    const ecdh = crypto.createECDH('secp256k1');
    ecdh.generateKeys();
    const priv = ecdh.getPrivateKey().toString('hex').padStart(64, '0');
    try {
      fs.writeFileSync(keyFile, `${priv}\n`, { flag: 'wx', mode: 0o600 });
    } catch (e) {
      if (e.code !== 'EEXIST') throw e; // lost a race: fall through and validate what is there
    }
  }

  // Validate and read through one descriptor opened without following a symlink.
  let fd;
  try {
    fd = fs.openSync(keyFile, fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW);
  } catch (e) {
    if (e.code === 'ELOOP') refuse(`${keyFile} is a symbolic link; refusing`);
    throw e;
  }
  let text;
  try {
    const st = fs.fstatSync(fd);
    if (!st.isFile()) refuse(`${keyFile} is not a regular file; refusing`);
    if (st.nlink !== 1) refuse(`${keyFile} has more than one hard link; refusing`);
    text = fs.readFileSync(fd, 'utf8');
  } finally {
    fs.closeSync(fd);
  }
  const m = /^([0-9a-f]{64})\n?$/.exec(text);
  if (!m) refuse(`${keyFile} is not exactly 64 lowercase hex characters; refusing`);

  const ecdh = crypto.createECDH('secp256k1');
  try { ecdh.setPrivateKey(Buffer.from(m[1], 'hex')); } catch { refuse(`${keyFile} is not a valid secp256k1 private key; refusing`); }
  // Compressed form is 02|03 + x; Nostr/Buzz public keys are the x coordinate alone.
  console.log(ecdh.getPublicKey(null, 'compressed').subarray(1).toString('hex'));
} catch (e) {
  refuse(`cannot prepare ${keyFile}: ${e.code ?? 'error'}`);
}
