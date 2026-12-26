// Reads the shared DB with node:sqlite (the same engine upstream context-mode uses)
// and checks both the upstream-written rows and the rows written by context-moon.
// Usage: node tests/fixtures/verify_with_upstream.mjs <db path>
import { DatabaseSync } from 'node:sqlite';
let failed = false;
function check(cond, name) { console.log((cond ? 'PASS ' : 'FAIL ') + name); if (!cond) failed = true; }
const db = new DatabaseSync(process.argv[2], { readOnly: true });
const scalar = (sql, ...p) => db.prepare(sql).get(...p);
check(scalar('PRAGMA user_version').user_version === 12, 'user_version_12');
const ev = scalar('SELECT count(*) AS c FROM events').c;
check(ev >= 3, 'events_visible');
check(scalar("SELECT count(*) AS c FROM events WHERE session_id = 'fixture-session' AND kind = 'prompt'").c === 1, 'upstream_event_readable');
check(scalar("SELECT count(*) AS c FROM sources WHERE session_id = 'fixture-session'").c === 1, 'upstream_source_readable');
check(scalar("SELECT count(*) AS c FROM chunks WHERE session_id = 'fixture-session'").c === 120, 'upstream_chunks_readable');
check(scalar("SELECT count(*) AS c FROM chunks WHERE chunks MATCH 'porter'").c > 0, 'upstream_fts_readable');
const ourEvent = scalar("SELECT * FROM events WHERE session_id = 'moon-write-session' AND kind = 'prompt'");
check(!!ourEvent && String(ourEvent.body).includes('quillfeather'), 'our_event_readable');
const ourSource = scalar("SELECT * FROM sources WHERE label = 'context-moon:write-probe'");
check(!!ourSource, 'our_source_readable');
const ourChunk = scalar("SELECT rowid, * FROM chunks WHERE chunks MATCH 'quillfeather'");
check(!!ourChunk && ourChunk.session_id === 'moon-write-session' && ourChunk.source_id === ourSource.id, 'our_chunk_fts_readable');
check(scalar("SELECT count(*) AS c FROM chunks_tri WHERE chunks_tri MATCH 'quill'" ).c > 0, 'our_chunks_tri_readable');
check(scalar("SELECT count(*) AS c FROM line_units WHERE line_units MATCH 'quillfeather'").c > 0, 'our_line_unit_readable');
check(scalar('PRAGMA integrity_check').integrity_check === 'ok', 'integrity_check_ok');
db.close();
if (failed) process.exit(1);
console.log('UPSTREAM_READER_OK');