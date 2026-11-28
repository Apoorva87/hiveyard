// Run inside the guest. Only minute totals and model names leave its transcript store.
import { DatabaseSync } from 'node:sqlite';
import { zstdDecompressSync } from 'node:zlib';

const since = Number(process.argv[1]);
const db = new DatabaseSync('/state/agents/main/agent/openclaw-agent.sqlite', {readOnly: true});
const query = db.prepare(`SELECT event_json, event_zstd FROM transcript_events
                          WHERE message_role = 'assistant' AND created_at >= ?`);
const buckets = new Map();
let skipped = 0;
for (const row of query.iterate(since)) {
  try {
    const event = JSON.parse(row.event_zstd ? zstdDecompressSync(row.event_zstd).toString() : row.event_json);
    const message = event.message;
    const usage = message?.usage;
    if (!usage) continue;
    const counts = ['input', 'cacheRead', 'cacheWrite', 'output'].map(key => usage[key] ?? 0);
    if (counts.some(n => !Number.isSafeInteger(n) || n < 0)) { skipped++; continue; }
    const total = counts.reduce((a, b) => a + b, 0);
    if (!total) continue;
    const time = Number.isFinite(message.timestamp) ? message.timestamp : Date.parse(event.timestamp);
    const minute = Number.isFinite(time) ? Math.floor(time / 60000) * 60 : null;
    const model = typeof message.model === 'string' ? message.model : '';
    const key = JSON.stringify([minute, model]);
    const bucket = buckets.get(key) ?? [minute, model, 0, 0];
    bucket[2] += total;
    bucket[3] += total - counts[1];
    buckets.set(key, bucket);
  } catch {
    skipped++;
  }
}
db.close();
console.log(JSON.stringify({points: [...buckets.values()], skipped}));
