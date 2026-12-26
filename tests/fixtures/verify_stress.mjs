import { DatabaseSync } from 'node:sqlite';

// Independent verifier for tests/m2-stress.ps1. Reads context.db via node:sqlite (read-only).
// usage: node verify_stress.mjs <db> <lines> <session> [session...]
const [dbPath, linesArg, ...sessions] = process.argv.slice(2);
let bad = 0;
const check = (c, n) => { console.log((c ? 'PASS ' : 'FAIL ') + n); if (!c) bad++; };
const tokenFor = (session, i) => 'stk' + session.replace(/[^A-Za-z0-9]/g, '') + 'n' + String(i).padStart(6, '0');

if (!dbPath || !linesArg || sessions.length === 0) {
  console.log('usage: node verify_stress.mjs <db> <lines> <session> [session...]');
  process.exit(1);
}
const lines = Number(linesArg);
if (!Number.isInteger(lines) || lines <= 0) { console.log('FAIL bad lines ' + linesArg); process.exit(1); }

const db = new DatabaseSync(dbPath, { readOnly: true });
const one = (sql, ...p) => db.prepare(sql).get(...p);
const all = (sql, ...p) => db.prepare(sql).all(...p);

check(one('PRAGMA user_version').user_version === 12, 'user_version_12');
const integrity = one('PRAGMA integrity_check').integrity_check;
check(integrity === 'ok', 'integrity_check_ok' + (integrity === 'ok' ? '' : ' (' + integrity + ')'));

const sampled = new Map();
for (const session of sessions) {
  const tag = '[' + session + '] ';
  const srcs = all('SELECT id, session_id, worktree, agent, kind, label, bytes_total, chunk_count, chunk_lo, chunk_hi, unit_lo, unit_hi FROM sources WHERE session_id = ? ORDER BY id', session);
  check(srcs.length === 1, tag + 'sources=1 (got ' + srcs.length + ')');
  if (srcs.length !== 1) continue;
  const src = srcs[0];
  check(src.kind === 'content' && src.label === 'stress:' + session, tag + 'source kind=content label=stress:' + session);
  check(src.bytes_total >= 100000, tag + 'bytes_total>=100000 (' + src.bytes_total + ')');
  check(src.chunk_count === lines, tag + 'source.chunk_count=' + lines);

  const ch = one('SELECT count(*) c, count(DISTINCT ord) d, min(ord) lo, max(ord) hi FROM chunks WHERE session_id = ?', session);
  check(ch.c === lines && ch.d === lines && ch.lo === 0 && ch.hi === lines - 1, tag + 'chunks=' + lines + ' ord=0..' + (lines - 1));
  const lu = one('SELECT count(*) c, count(DISTINCT ord) d, min(ord) lo, max(ord) hi FROM line_units WHERE session_id = ?', session);
  check(lu.c === lines && lu.d === lines && lu.lo === 0 && lu.hi === lines - 1, tag + 'line_units=' + lines + ' ord=0..' + (lines - 1));

  const cb = one('SELECT min(rowid) lo, max(rowid) hi FROM chunks WHERE source_id = ?', src.id);
  check(src.chunk_lo === cb.lo && src.chunk_hi === cb.hi, tag + 'sources.chunk_lo/hi match chunk rowids');
  const ub = one('SELECT min(rowid) lo, max(rowid) hi FROM line_units WHERE source_id = ?', src.id);
  check(src.unit_lo === ub.lo && src.unit_hi === ub.hi, tag + 'sources.unit_lo/hi match line_unit rowids');

  const ev = one('SELECT count(*) c FROM events WHERE session_id = ?', session);
  check(ev.c === 0, tag + 'events=0 (index_text does not write events)');

  const ftsChunks = db.prepare('SELECT session_id FROM chunks WHERE chunks MATCH ?');
  const ftsUnits = db.prepare('SELECT count(*) c FROM line_units WHERE line_units MATCH ?');
  let tokenOk = 0;
  const tokenBad = [];
  for (let i = 0; i < lines; i++) {
    const token = tokenFor(session, i);
    let hits = [];
    try { hits = ftsChunks.all('"' + token + '"'); } catch (e) { hits = []; }
    let unitHits = 0;
    try { unitHits = ftsUnits.get('"' + token + '"').c; } catch (e) { unitHits = 0; }
    if (hits.length === 1 && hits[0].session_id === session && unitHits >= 1) tokenOk++;
    else if (tokenBad.length < 5) tokenBad.push({ i, chunkHits: hits.length, unitHits });
  }
  check(tokenOk === lines, tag + 'all ' + lines + ' unique tokens hit chunks+line_units FTS (' + tokenOk + '/' + lines + (tokenBad.length ? ' bad=' + JSON.stringify(tokenBad) : '') + ')');
  sampled.set(session, [tokenFor(session, 0), tokenFor(session, Math.floor(lines / 2)), tokenFor(session, lines - 1)]);
}

// cross-session isolation for sampled tokens (first/middle/last of each session)
const ftsScoped = db.prepare('SELECT count(*) c FROM chunks WHERE chunks MATCH ? AND session_id = ?');
for (const session of sessions) {
  let ok = true;
  for (const token of sampled.get(session) || []) {
    for (const other of sessions) {
      const c = ftsScoped.get('"' + token + '"', other).c;
      if (other === session ? c !== 1 : c !== 0) ok = false;
    }
  }
  check(ok, '[' + session + '] sampled tokens isolated to own session');
}

check(one('SELECT count(*) c FROM sources').c === sessions.length, 'total sources=' + sessions.length);
check(one('SELECT count(*) c FROM chunks').c === sessions.length * lines, 'total chunks=' + sessions.length * lines);
check(one('SELECT count(*) c FROM line_units').c === sessions.length * lines, 'total line_units=' + sessions.length * lines);
db.close();
if (bad) { console.log('M2_STRESS_DB_FAIL (' + bad + ' checks failed)'); process.exit(1); }
console.log('M2_STRESS_DB_OK');
