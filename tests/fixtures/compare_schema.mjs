import { DatabaseSync } from 'node:sqlite';
const [a, b] = [new DatabaseSync(process.argv[2], { readOnly: true }), new DatabaseSync(process.argv[3], { readOnly: true })];
const q = db => db.prepare("SELECT type, name, sql FROM sqlite_master WHERE type IN ('table','index') AND sql IS NOT NULL AND name NOT LIKE 'sqlite_%' ORDER BY name").all();
const norm = s => String(s).replace(/\s+/g, ' ').replace(/ ,/g, ',').replace(/\( /g, '(').replace(/ \)/g, ')').trim().replace(/;$/,'');
const [ta, tb] = [q(a), q(b)];
const ma = new Map(ta.map(r => [r.type + ':' + r.name, norm(r.sql)]));
const mb = new Map(tb.map(r => [r.type + ':' + r.name, norm(r.sql)]));
const skip = n => /^(chunks|line_units|chunks_tri)_(data|idx|content|docsize|config)$/.test(n) || n === 'sqlite_sequence';
let bad = 0;
for (const [k, v] of ma) { const name = k.split(':')[1]; if (skip(name)) continue; if (!mb.has(k)) { console.log('MISSING ' + k); bad++; } else if (mb.get(k) !== v) { console.log('DIFF ' + k); console.log('  upstream: ' + v.slice(0,300)); console.log('  fresh   : ' + mb.get(k).slice(0,300)); bad++; } }
for (const [k] of mb) { const name = k.split(':')[1]; if (skip(name)) continue; if (!ma.has(k)) { console.log('EXTRA ' + k); bad++; } }
console.log('schema_objects_compared=' + [...ma.keys()].filter(k => !skip(k.split(':')[1])).length + ' diffs=' + bad);
a.close(); b.close();
if (bad) process.exit(1);
console.log('SCHEMA_MATCH_OK');