// Emulates upstream listLiveOwners semantics over owners/*.pid without modifying them.
import { readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
const root = process.argv[2];
let found = 0, bad = 0;
function walk(dir) {
  let entries;
  try { entries = readdirSync(dir, { withFileTypes: true }); } catch { return; }
  for (const e of entries) {
    const p = join(dir, e.name);
    if (e.isDirectory()) { walk(p); continue; }
    if (!e.name.endsWith('.pid')) continue;
    let text; try { text = readFileSync(p, 'utf8'); } catch { continue; }
    const pid = Number(String(text).trim());
    let live = Number.isSafeInteger(pid) && pid > 0;
    if (live) { try { process.kill(pid, 0); } catch (err) { live = err.code === 'EPERM'; } }
    if (live) { found++; console.log('PASS live owner ' + e.name + ' pid=' + pid); }
    else { bad++; console.log('FAIL dead/invalid owner ' + e.name + ' pid=' + pid); }
  }
}
walk(root);
if (found === 0 || bad > 0) { console.log('OWNER_CHECK_FAILED found=' + found + ' bad=' + bad); process.exit(1); }
console.log('OWNER_MARKER_OK');
