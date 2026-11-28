// Runs inside OpenClaw. The read-only operator mount supplies its one dedicated grant.
import { readFile } from 'node:fs/promises';
import { isIPv4 } from 'node:net';
import { randomUUID } from 'node:crypto';

const allowed = new Set(['whoami', 'search', 'get_page', 'put_page', 'get_write_request']);
async function call(tool) {
  if (!allowed.has(tool) || process.argv.length !== 3) throw Error('Expected a granted GBrain tool name');
  const host = (await readFile('/config/gbrain-address', 'utf8')).trim();
  if (!isIPv4(host)) throw Error('Invalid GBrain endpoint. Refresh the memory service on the Mac.');
  let input = '';
  for await (const chunk of process.stdin) input += chunk;
  const args = JSON.parse(input || '{}');
  if (!args || typeof args !== 'object' || Array.isArray(args)) throw Error('Expected a JSON object');
  const token = (await readFile('/config/gbrain.token', 'utf8')).trim();
  const id = randomUUID();
  const response = await fetch('http://' + host + ':3131/mcp', {
    method: 'POST', redirect: 'error', signal: AbortSignal.timeout(35000),
    headers: {Authorization: 'Bearer ' + token, Accept: 'application/json, text/event-stream', 'Content-Type': 'application/json'},
    body: JSON.stringify({jsonrpc: '2.0', id, method: 'tools/call', params: {name: tool, arguments: args}})
  });
  if (!response.ok) throw Error('GBrain returned HTTP ' + response.status);
  const text = await response.text();
  const envelope = response.headers.get('content-type')?.startsWith('text/event-stream')
    ? text.split(/\r?\n/).filter(line => line.startsWith('data:')).map(line => JSON.parse(line.slice(5))).find(msg => msg.id === id)
    : JSON.parse(text);
  if (envelope?.id !== id || !envelope.result) throw Error('Unexpected GBrain RPC response');
  const payload = JSON.parse(envelope.result.content[0].text);
  if (envelope.result.isError) throw Error('GBrain returned ' + (payload.error?.code || payload.error || payload.code));
  console.log(JSON.stringify(payload));
}
call(process.argv[2]).catch(error => { console.error(error.message); process.exitCode = 1; });
