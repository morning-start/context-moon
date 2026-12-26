// Independent verification for core/admin using node:sqlite (no MoonBit code
// in the assertions). Run: node spike/admin_probe/verify.mjs
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';

const root = path.resolve(import.meta.dirname, '..', '..');
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'context-moon-admin-probe-'));
const dbPath = path.join(tmp, 'admin.sqlite');
let passed = 0;

function pass(name) {
  passed += 1;
  console.log('PASS ' + name);
}

function check(cond, name) {
  if (cond) pass(name);
  else {
    console.log('FAIL ' + name);
    throw new Error('check failed: ' + name);
  }
}

function probe(...args) {
  const cmd = ['moon', 'run', '--target', 'native', 'spike/admin_probe', '--', ...args]
    .map((a) => '"' + a + '"')
    .join(' ');
  const r = spawnSync(cmd, { cwd: root, encoding: 'utf8', shell: true });
  if (r.status !== 0) {
    console.log('PROBE COMMAND FAILED: ' + cmd);
    console.log('STDOUT:\n' + (r.stdout || ''));
    console.log('STDERR:\n' + (r.stderr || ''));
    throw new Error('probe command failed');
  }
  return r.stdout || '';
}

function withDb(file, fn) {
  const db = new DatabaseSync(file);
  try {
    return fn(db);
  } finally {
    db.close();
  }
}

function one(db, sql, ...params) {
  const row = db.prepare(sql).get(...params);
  return Object.values(row)[0];
}

function counts(db) {
  const out = {};
  for (const t of ['events', 'meta', 'sources', 'chunks', 'chunks_tri', 'line_units']) {
    out[t] = one(db, 'SELECT count(*) FROM ' + t);
  }
  return out;
}

function expectCounts(db, expected, label) {
  const actual = counts(db);
  for (const t of Object.keys(expected)) {
    check(actual[t] === expected[t], label + '_' + t + '_' + expected[t]);
  }
}

function integrityOk(db, label) {
  check(one(db, 'PRAGMA integrity_check') === 'ok', label + '_integrity_ok');
}

function parseSections(text) {
  const sections = {};
  let current = null;
  for (const raw of text.split('\n')) {
    const line = raw.trim();
    if (line === '') continue;
    if (line.startsWith('[')) {
      current = line;
      sections[current] = {};
    } else if (current && line.includes(' = ')) {
      const i = line.indexOf(' = ');
      sections[current][line.slice(0, i)] = line.slice(i + 3);
    }
  }
  return sections;
}

function copyDb(dst) {
  fs.copyFileSync(dbPath, dst);
  for (const ext of ['-wal', '-shm']) {
    if (fs.existsSync(dbPath + ext)) fs.copyFileSync(dbPath + ext, dst + ext);
  }
  return dst;
}

try {
  // ---------------------------------------------------------------- setup
  console.log('== phase: setup');
  const setupOut = probe('setup', dbPath);
  check(setupOut.includes('SETUP_OK sources=5 chunks=7 events=4'), 'moon_setup_ok');
  withDb(dbPath, (db) => {
    expectCounts(db, { events: 4, meta: 0, sources: 5, chunks: 7, chunks_tri: 7, line_units: 7 }, 'initial');
    integrityOk(db, 'initial');
    check(one(db, "SELECT count(*) FROM chunks WHERE chunks MATCH 'alphaone'") === 1, 'initial_chunks_fts_alphaone');
    check(one(db, "SELECT count(*) FROM chunks_tri WHERE chunks_tri MATCH 'quillfeather'") === 1, 'initial_chunks_tri_fts_quillfeather');
    check(one(db, "SELECT count(*) FROM line_units WHERE line_units MATCH 'gammaone'") === 1, 'initial_line_units_fts_gammaone');
    check(one(db, "SELECT count(*) FROM chunks_vocab WHERE term = 'alphaon'") === 1, 'initial_vocab_alphaone');
    check(one(db, "SELECT count(*) FROM chunks_vocab WHERE term = 'sharedtoken'") === 1, 'initial_vocab_sharedtoken');
  });

  // --------------------------------------------------------------- stats
  console.log('== phase: stats');
  const statsOut = probe('stats', dbPath, 'admin-sess-a');
  const sec = parseSections(statsOut);
  const ss = sec['[scope=session session_id=admin-sess-a]'];
  const pp = sec['[scope=project]'];
  check(!!ss && !!pp, 'stats_has_both_sections');
  withDb(dbPath, (db) => {
    const where = "WHERE session_id = 'admin-sess-a'";
    check(ss.sources === String(one(db, 'SELECT count(*) FROM sources ' + where)), 'stats_session_sources_match_sql');
    check(ss.chunks === String(one(db, 'SELECT count(*) FROM chunks ' + where)), 'stats_session_chunks_match_sql');
    check(ss.line_units === String(one(db, 'SELECT count(*) FROM line_units ' + where)), 'stats_session_line_units_match_sql');
    check(ss.events === String(one(db, 'SELECT count(*) FROM events ' + where)), 'stats_session_events_match_sql');
    check(ss.sandbox_bytes === String(one(db, 'SELECT SUM(sandbox_bytes) FROM events ' + where)), 'stats_session_sandbox_match_sql');
    check(ss.returned_bytes === String(one(db, 'SELECT SUM(returned_bytes) FROM events ' + where)), 'stats_session_returned_match_sql');
    const savedSql = one(db, 'SELECT SUM(CASE WHEN sandbox_bytes >= returned_bytes THEN sandbox_bytes - returned_bytes ELSE 0 END) FROM events ' + where);
    check(ss.saved_bytes === String(savedSql), 'stats_session_saved_match_sql');
    check(ss.sources === '2' && ss.chunks === '3' && ss.line_units === '3' && ss.events === '2', 'stats_session_counts_expected');
    check(ss.sandbox_bytes === '1500' && ss.returned_bytes === '1000' && ss.saved_bytes === '750', 'stats_session_bytes_expected');
    check(pp.sessions === '3', 'stats_project_sessions_expected');
    check(pp.sources === String(one(db, 'SELECT count(*) FROM sources')), 'stats_project_sources_match_sql');
    check(pp.chunks === String(one(db, 'SELECT count(*) FROM chunks')), 'stats_project_chunks_match_sql');
    check(pp.chunks_tri === String(one(db, 'SELECT count(*) FROM chunks_tri')), 'stats_project_chunks_tri_match_sql');
    check(pp.vocab_terms === String(one(db, 'SELECT count(*) FROM chunks_vocab')), 'stats_project_vocab_terms_match_sql');
    check(pp.line_units === String(one(db, 'SELECT count(*) FROM line_units')), 'stats_project_line_units_match_sql');
    check(pp.events === String(one(db, 'SELECT count(*) FROM events')), 'stats_project_events_match_sql');
    check(pp.sandbox_bytes === '2200' && pp.returned_bytes === '1150' && pp.saved_bytes === '1300', 'stats_project_bytes_expected');
  });
  const selftestOut = probe('selftest', dbPath);
  check(selftestOut.includes('SELFTEST_OK') && !selftestOut.includes('FAIL'), 'moon_selftest_ok');

  // ------------------------------------------------------------ bad args
  console.log('== phase: bad-args');
  const badOut = probe('bad-args', dbPath);
  check((badOut.match(/^PASS /gm) || []).length === 9 && !badOut.includes('FAIL'), 'moon_bad_args_ok');
  withDb(dbPath, (db) => {
    expectCounts(db, { events: 4, meta: 0, sources: 5, chunks: 7, chunks_tri: 7, line_units: 7 }, 'after_bad_args');
  });

  // ------------------------------------------------------ purge by session
  console.log('== phase: purge-session');
  const psOut = probe('purge-session', dbPath, 'admin-sess-a');
  for (const kv of ['events = 2', 'sources = 2', 'chunks = 3', 'chunks_tri = 3', 'line_units = 3']) {
    check(psOut.includes(kv), 'purge_session_count_' + kv.split(' ')[0]);
  }
  withDb(dbPath, (db) => {
    expectCounts(db, { events: 2, meta: 0, sources: 3, chunks: 4, chunks_tri: 4, line_units: 4 }, 'after_purge_session');
    const where = "WHERE session_id = 'admin-sess-a'";
    for (const t of ['events', 'sources', 'chunks', 'line_units']) {
      check(one(db, 'SELECT count(*) FROM ' + t + ' ' + where) === 0, 'purged_session_a_' + t + '_zero');
    }
    check(one(db, "SELECT count(*) FROM sources WHERE session_id = 'admin-sess-b'") === 2, 'purge_session_sess_b_sources_kept');
    check(one(db, "SELECT count(*) FROM chunks WHERE session_id = 'admin-sess-b'") === 3, 'purge_session_sess_b_chunks_kept');
    check(one(db, "SELECT count(*) FROM chunks WHERE session_id = 'admin-sess-c'") === 1, 'purge_session_sess_c_chunks_kept');
    check(one(db, "SELECT count(*) FROM line_units WHERE session_id = 'admin-sess-b'") === 3, 'purge_session_sess_b_units_kept');
    check(one(db, "SELECT count(*) FROM events WHERE session_id = 'admin-sess-b'") === 1, 'purge_session_sess_b_events_kept');
    // FTS: deleted words are gone from every index
    check(one(db, "SELECT count(*) FROM chunks WHERE chunks MATCH 'alphaone'") === 0, 'purge_session_chunks_fts_alphaone_gone');
    check(one(db, "SELECT count(*) FROM chunks WHERE chunks MATCH 'quillfeather'") === 0, 'purge_session_chunks_fts_quillfeather_gone');
    check(one(db, "SELECT count(*) FROM chunks_tri WHERE chunks_tri MATCH 'alphaone'") === 0, 'purge_session_chunks_tri_fts_alphaone_gone');
    check(one(db, "SELECT count(*) FROM chunks_tri WHERE chunks_tri MATCH 'quillfeather'") === 0, 'purge_session_chunks_tri_fts_quillfeather_gone');
    check(one(db, "SELECT count(*) FROM chunks_tri WHERE chunks_tri MATCH 'alphatwo'") === 0, 'purge_session_chunks_tri_fts_alphatwo_gone');
    check(one(db, "SELECT count(*) FROM line_units WHERE line_units MATCH 'alphaone'") === 0, 'purge_session_line_units_fts_alphaone_gone');
    check(one(db, "SELECT count(*) FROM chunks_vocab WHERE term = 'alphaon'") === 0, 'purge_session_vocab_alphaone_gone');
    check(one(db, "SELECT count(*) FROM chunks_vocab WHERE term = 'betaon'") === 0, 'purge_session_vocab_betaone_gone');
    // FTS: other sessions still searchable
    check(one(db, "SELECT count(*) FROM chunks WHERE chunks MATCH 'betatwo'") === 1, 'purge_session_chunks_fts_betatwo_kept');
    check(one(db, "SELECT count(*) FROM chunks_tri WHERE chunks_tri MATCH 'specialdrop'") === 1, 'purge_session_chunks_tri_fts_specialdrop_kept');
    check(one(db, "SELECT count(*) FROM line_units WHERE line_units MATCH 'gammaone'") === 1, 'purge_session_line_units_fts_gammaone_kept');
    check(one(db, "SELECT count(*) FROM chunks_vocab WHERE term = 'sharedtoken'") === 1, 'purge_session_vocab_sharedtoken_kept');
    // no leftover rows for the deleted source labels
    check(one(db, "SELECT count(*) FROM sources WHERE label LIKE 'probe:a:%'") === 0, 'purge_session_sources_a_gone');
    integrityOk(db, 'after_purge_session');
  });
  const statsAfterSession = parseSections(probe('stats', dbPath, 'admin-sess-a'));
  const sa = statsAfterSession['[scope=session session_id=admin-sess-a]'];
  const pa = statsAfterSession['[scope=project]'];
  check(sa.sources === '0' && sa.chunks === '0' && sa.events === '0' && sa.saved_bytes === '0', 'stats_after_session_purge_zeros');
  check(pa.sessions === '2' && pa.sources === '3' && pa.chunks === '4' && pa.events === '2', 'stats_after_session_purge_project_counts');
  check(pa.sandbox_bytes === '700' && pa.returned_bytes === '150' && pa.saved_bytes === '550', 'stats_after_session_purge_project_bytes');

  // ------------------------------------------------------- purge by source
  console.log('== phase: purge-source');
  const psrcOut = probe('purge-source', dbPath, 'probe:b:drop');
  for (const kv of ['events = 0', 'sources = 1', 'chunks = 1', 'chunks_tri = 1', 'line_units = 1']) {
    check(psrcOut.includes(kv), 'purge_source_count_' + kv.split(' ')[0]);
  }
  withDb(dbPath, (db) => {
    expectCounts(db, { events: 2, meta: 0, sources: 2, chunks: 3, chunks_tri: 3, line_units: 3 }, 'after_purge_source');
    check(one(db, "SELECT count(*) FROM sources WHERE label = 'probe:b:drop'") === 0, 'purge_source_label_gone');
    check(one(db, "SELECT count(*) FROM sources WHERE label = 'probe:b:keep'") === 1, 'purge_source_keep_label_kept');
    check(one(db, "SELECT count(*) FROM chunks WHERE session_id = 'admin-sess-b'") === 2, 'purge_source_sess_b_chunks_kept');
    check(one(db, "SELECT count(*) FROM events WHERE session_id = 'admin-sess-b'") === 1, 'purge_source_events_untouched');
    check(one(db, "SELECT count(*) FROM chunks WHERE chunks MATCH 'specialdrop'") === 0, 'purge_source_chunks_fts_gone');
    check(one(db, "SELECT count(*) FROM chunks_tri WHERE chunks_tri MATCH 'specialdrop'") === 0, 'purge_source_chunks_tri_fts_gone');
    check(one(db, "SELECT count(*) FROM chunks_tri WHERE chunks_tri MATCH 'dropme'") === 0, 'purge_source_chunks_tri_fts_dropme_gone');
    check(one(db, "SELECT count(*) FROM line_units WHERE line_units MATCH 'dropme'") === 0, 'purge_source_line_units_fts_gone');
    check(one(db, "SELECT count(*) FROM chunks_vocab WHERE term = 'specialdrop'") === 0, 'purge_source_vocab_gone');
    check(one(db, "SELECT count(*) FROM chunks WHERE chunks MATCH 'betatwo'") === 1, 'purge_source_kept_chunks_fts');
    check(one(db, "SELECT count(*) FROM chunks_tri WHERE chunks_tri MATCH 'betatwo'") === 1, 'purge_source_kept_chunks_tri_fts');
    check(one(db, "SELECT count(*) FROM line_units WHERE line_units MATCH 'gammaone'") === 1, 'purge_source_kept_line_units_fts');
    check(one(db, "SELECT count(*) FROM chunks WHERE chunks MATCH 'gammaone'") === 1, 'purge_source_kept_sess_c_fts');
    integrityOk(db, 'after_purge_source');
  });

  // ------------------------------------------------------ purge project
  console.log('== phase: purge-project');
  const pprojOut = probe('purge-project', dbPath);
  for (const kv of ['events = 2', 'sources = 2', 'chunks = 3', 'chunks_tri = 3', 'line_units = 3']) {
    check(pprojOut.includes(kv), 'purge_project_count_' + kv.split(' ')[0]);
  }
  withDb(dbPath, (db) => {
    expectCounts(db, { events: 0, meta: 0, sources: 0, chunks: 0, chunks_tri: 0, line_units: 0 }, 'after_purge_project');
    check(one(db, 'SELECT count(*) FROM chunks_vocab') === 0, 'purge_project_vocab_empty');
    check(one(db, "SELECT count(*) FROM chunks WHERE chunks MATCH 'betatwo'") === 0, 'purge_project_chunks_fts_empty');
    check(one(db, "SELECT count(*) FROM chunks_tri WHERE chunks_tri MATCH 'betatwo'") === 0, 'purge_project_chunks_tri_fts_empty');
    check(one(db, "SELECT count(*) FROM line_units WHERE line_units MATCH 'gammaone'") === 0, 'purge_project_line_units_fts_empty');
    integrityOk(db, 'after_purge_project');
  });
  const statsAfterProject = parseSections(probe('stats', dbPath, 'admin-sess-a'));
  const pz = statsAfterProject['[scope=project]'];
  check(
    pz.sessions === '0' && pz.sources === '0' && pz.chunks === '0' && pz.chunks_tri === '0' &&
      pz.vocab_terms === '0' && pz.line_units === '0' && pz.events === '0' &&
      pz.sandbox_bytes === '0' && pz.returned_bytes === '0' && pz.saved_bytes === '0',
    'stats_after_project_purge_all_zero',
  );

  // ------------------------------------------------------------ doctor
  console.log('== phase: doctor');
  const docOut = probe('doctor', dbPath);
  for (const needle of [
    'user_version = 12 (expected 12)',
    'integrity_check = ok',
    'fts5 = ok',
    'table.events = present',
    'table.meta = present',
    'table.sources = present',
    'table.chunks = present',
    'table.chunks_tri = present',
    'table.chunks_vocab = present',
    'table.line_units = present',
    'issues = none',
    'result = OK',
  ]) {
    check(docOut.includes(needle), 'doctor_healthy_contains_' + needle.split(' ')[0].replace(/[.=]/g, '_'));
  }

  // doctor-missing: drop a core table on a copy
  const missingCopy = copyDb(path.join(tmp, 'missing.sqlite'));
  const missingOut = probe('doctor-missing', missingCopy);
  check(missingOut.includes('table.events = MISSING'), 'doctor_missing_table_reported');
  check(missingOut.includes('result = PROBLEMS'), 'doctor_missing_result_problems');
  check(missingOut.includes('issues = 1'), 'doctor_missing_one_issue');
  withDb(dbPath, (db) => {
    check(one(db, "SELECT count(*) FROM sqlite_master WHERE name = 'events'") === 1, 'doctor_missing_original_untouched');
  });

  // doctor-bad-version: user_version=13 on a copy
  const badVerCopy = copyDb(path.join(tmp, 'badver.sqlite'));
  const badVerOut = probe('doctor-bad-version', badVerCopy);
  check(badVerOut.includes('user_version = 13 (expected 12) FAIL'), 'doctor_bad_version_flagged');
  check(badVerOut.includes('result = PROBLEMS'), 'doctor_bad_version_result_problems');
  check(badVerOut.includes('integrity_check = ok'), 'doctor_bad_version_integrity_still_ok');

  // corrupt / unsupported databases are rejected by Store::open without crashing
  const garbage = path.join(tmp, 'garbage.sqlite');
  fs.writeFileSync(garbage, Buffer.alloc(4096, 0x41));
  const garbageOut = probe('open-expect-error', garbage);
  check(garbageOut.includes('OPEN_ERROR_OK'), 'store_open_rejects_garbage_file');

  // malformed sqlite_master SQL in the main file (all on-disk copies corrupted):
  // Store::open rejects it as a StoreError (doctor itself never sees this Store).
  const malformed = copyDb(path.join(tmp, 'malformed.sqlite'));
  {
    const needle = Buffer.from('CREATE TABLE events');
    const replacement = Buffer.from('XREATE TABLE events');
    const buf = fs.readFileSync(malformed);
    let count = 0;
    let idx = buf.indexOf(needle);
    while (idx >= 0) {
      replacement.copy(buf, idx);
      count += 1;
      idx = buf.indexOf(needle, idx + needle.length);
    }
    check(count >= 1, 'malformed_schema_copies_corrupted');
    fs.writeFileSync(malformed, buf);
  }
  const malformedOut = probe('open-expect-error', malformed);
  check(malformedOut.includes('OPEN_ERROR_OK'), 'store_open_rejects_malformed_schema');

  console.log('\nALL PASS (' + passed + ' checks)');
  if (!process.env.KEEP_TMP) {
    fs.rmSync(tmp, { recursive: true, force: true });
  } else {
    console.log('tmp kept at ' + tmp);
  }
} catch (err) {
  console.log('\nRESULT: FAIL - ' + err.message);
  console.log('tmp kept at ' + tmp);
  process.exitCode = 1;
}
