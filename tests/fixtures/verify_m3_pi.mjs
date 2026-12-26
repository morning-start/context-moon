import { DatabaseSync } from 'node:sqlite';
const db = new DatabaseSync(process.argv[2], { readOnly: true });
let bad = 0; const check = (c,n) => { console.log((c?'PASS ':'FAIL ')+n); if(!c) bad++; };
const one = (sql, ...p) => db.prepare(sql).get(...p);
check(one("SELECT count(*) c FROM events WHERE session_id='pi-session' AND kind='prompt' AND body LIKE '%pi prompt hook test%'").c === 1, 'pi_user_prompt_event');
check(one("SELECT count(*) c FROM sources WHERE session_id='pi-session' AND label LIKE 'context-moon:post:Bash:%'").c === 1, 'pi_posttooluse_indexed');
check(one("SELECT count(*) c FROM chunks WHERE chunks MATCH 'pibigtoken'").c > 0, 'pi_fts_token');
check(one('PRAGMA integrity_check').integrity_check === 'ok', 'pi_integrity_check');
db.close(); if (bad) process.exit(1); console.log('PI_DB_OK');
