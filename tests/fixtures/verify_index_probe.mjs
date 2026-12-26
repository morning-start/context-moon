// Verify rows written by spike/index_probe with node:sqlite (independent SQLite reader).
import { DatabaseSync } from 'node:sqlite';
const db = new DatabaseSync(process.argv[2], { readOnly: true });
let bad = 0;
const check = (c, n) => { console.log((c ? 'PASS ' : 'FAIL ') + n); if (!c) bad++; };
const one = (sql, ...p) => db.prepare(sql).get(...p);
const src = one("SELECT * FROM sources WHERE label = 'probe:index'");
check(!!src, 'source_present');
check(src.chunk_count === 5 && src.bytes_total === 5088, 'source_counts_and_bytes');
check(src.chunk_lo <= src.chunk_hi && src.unit_lo <= src.unit_hi, 'source_spans');
check(one('SELECT count(*) c FROM chunks WHERE session_id = ?', 'probe-session').c === 5, 'chunks_count');
check(one('SELECT count(*) c FROM chunks_tri').c === 5, 'chunks_tri_count');
check(one('SELECT count(*) c FROM line_units WHERE session_id = ?', 'probe-session').c === 5, 'line_units_count');
check(one("SELECT count(*) c FROM chunks WHERE chunks MATCH 'quillfeather'").c === 1, 'chunks_fts_match');
check(one("SELECT count(*) c FROM chunks_tri WHERE chunks_tri MATCH 'tailtoken'").c === 1, 'chunks_tri_match');
check(one('PRAGMA integrity_check').integrity_check === 'ok', 'integrity_check_ok');
db.close();
if (bad) process.exit(1);
console.log('INDEX_READER_OK');
