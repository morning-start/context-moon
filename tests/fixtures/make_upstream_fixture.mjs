// Generate a schema-v12 sample context.db with the real upstream context-mode.
// Usage: node spike/make_upstream_fixture.mjs <outDir> [path-to-upstream-cli.mjs]
// The upstream package is only used to produce fixture data, never at runtime by context-moon.
import { spawnSync } from 'node:child_process';
import { mkdirSync, rmSync } from 'node:fs';
import { join, resolve } from 'node:path';

const outDir = resolve(process.argv[2] ?? 'spike/upstream-data');
const cli = process.argv[3] ?? process.env.CONTEXT_MODE_UPSTREAM_CLI;
if (!cli) { console.error('missing upstream cli path'); process.exit(2); }
rmSync(outDir, { recursive: true, force: true });
mkdirSync(outDir, { recursive: true });
const cwd = process.cwd();
const base = { session_id: 'fixture-session', cwd };
function hook(event, fields) {
  const payload = JSON.stringify({ ...base, hook_event_name: event, ...fields });
  const r = spawnSync(process.execPath, [cli, 'hook', '--agent', 'claude-code'], {
    cwd, env: { ...process.env, CONTEXT_MODE_DATA_DIR: outDir }, input: payload, encoding: 'utf8', timeout: 60000,
  });
  console.log('[' + event + '] exit=' + r.status + ' stdout=' + (r.stdout ?? '').trim().slice(0, 200));
  if (r.status !== 0) console.error(r.stderr);
}
hook('SessionStart', { source: 'startup' });
hook('UserPromptSubmit', { prompt: 'How do I configure the shared SQLite context index for testing?' });
const lines = [];
for (let i = 0; i < 120; i += 1) {
  lines.push('fixture line ' + i + ': sqlite fts5 tokenizer porter unicode61 trigram shared context index');
}
hook('PostToolUse', {
  tool_name: 'Bash',
  tool_input: { command: 'cat fixture-log.txt' },
  tool_response: { stdout: lines.join('\n'), stderr: '' },
});
console.log('dataDir=' + outDir);
