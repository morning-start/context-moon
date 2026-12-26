import { spawn, execFileSync } from 'node:child_process';
import { createInterface } from 'node:readline';
import { existsSync, mkdirSync, rmSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import { performance } from 'node:perf_hooks';
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const outDir = path.join(root, '_build', 'bench-mcp-' + process.pid);
if (existsSync(outDir)) rmSync(outDir, { recursive: true, force: true });
mkdirSync(outDir, { recursive: true });
const exe = path.join(root, '_build', 'native', 'debug', 'build', 'cmd', 'context-moon', 'context-moon.exe');
const officialCli = path.join(root, '_build', 'bench-official', 'node_modules', 'context-mode', 'cli.mjs');
if (!existsSync(officialCli)) { console.error('official context-mode not installed. Run: npm install --prefix _build/bench-official context-mode@2.2.25'); process.exit(1); }
const nodeExe = process.execPath;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
function workingSet(pid) {
  try {
    const v = execFileSync('powershell', ['-NoProfile', '-Command', `(Get-Process -Id ${pid} -ErrorAction SilentlyContinue).WorkingSet64`], { encoding: 'utf8' }).trim();
    return Number(v) || 0;
  } catch { return 0; }
}
class Client {
  constructor(child) {
    this.child = child; this.next = 1; this.pending = new Map();
    this.rl = createInterface({ input: child.stdout });
    this.rl.on('line', (line) => {
      try {
        const m = JSON.parse(line);
        if (m.id !== undefined && this.pending.has(m.id)) { const fn = this.pending.get(m.id); this.pending.delete(m.id); fn(m); }
      } catch {}
    });
  }
  send(method, params) {
    const id = this.next++;
    const msg = { jsonrpc: '2.0', id, method, params };
    return new Promise((resolve, reject) => {
      this.pending.set(id, resolve);
      this.child.stdin.write(JSON.stringify(msg) + '\n');
      setTimeout(() => { if (this.pending.has(id)) { this.pending.delete(id); reject(new Error('timeout ' + method)); } }, 60000);
    });
  }
  notify(method) { this.child.stdin.write(JSON.stringify({ jsonrpc: '2.0', method }) + '\n'); }
  close() { try { this.child.stdin.end(); } catch {} try { this.child.kill(); } catch {} }
}
function stats(rows) {
  const s = [...rows].sort((a,b) => a-b);
  const q = (p) => s[Math.min(s.length - 1, Math.floor((s.length - 1) * p))];
  return { n: s.length, p50: q(0.5), p95: q(0.95), mean: s.reduce((a,b)=>a+b,0)/s.length };
}
const content = Array.from({ length: 1200 }, (_, i) => `benchmcp token line ${i} shared payload`).join('\n');
async function run(kind) {
  const data = path.join(outDir, kind + '-data');
  mkdirSync(data, { recursive: true });
  const env = { ...process.env, CONTEXT_MODE_DATA_DIR: data, CONTEXT_MOON_IDLE_MS: '600000', CONTEXT_MOON_IPC_KEY: 'bench-mcp-' + process.pid + '-' + kind };
  let daemon = null;
  if (kind === 'moon') {
    daemon = spawn(exe, ['daemon'], { cwd: root, env, stdio: 'ignore' });
    await sleep(400);
  }
  const args = kind === 'moon' ? [exe, 'mcp', '--agent', 'claude-code'] : [nodeExe, officialCli, 'server', '--agent', 'claude-code'];
  const child = spawn(args[0], args.slice(1), { cwd: root, env, stdio: ['pipe', 'pipe', 'ignore'] });
  const client = new Client(child);
  const init = await client.send('initialize', { protocolVersion: '2024-11-05', capabilities: {}, clientInfo: { name: 'bench', version: '1' } });
  client.notify('notifications/initialized');
  const tools = ['ctx_index','ctx_search','ctx_resume','ctx_stats','ctx_doctor','ctx_purge'];
  const times = Object.fromEntries(tools.map((t) => [t, []]));
  async function cycle(record) {
    const calls = [
      ['ctx_index', { content, source: 'bench:mcp' }],
      ['ctx_search', { queries: ['benchmcp'] }],
      ['ctx_resume', {}],
      ['ctx_stats', {}],
      ['ctx_doctor', {}],
      ['ctx_purge', { source: 'bench:mcp' }],
    ];
    for (const [name, toolArgs] of calls) {
      const t0 = performance.now();
      const res = await client.send('tools/call', { name, arguments: toolArgs });
      const ms = performance.now() - t0;
      if (record) times[name].push(ms);
      if (res.error) throw new Error(kind + ' ' + name + ': ' + JSON.stringify(res.error));
    }
  }
  await cycle(false); await cycle(false);
  const memBefore = workingSet(child.pid) + (daemon ? workingSet(daemon.pid) : 0);
  for (let i = 0; i < 8; i++) await cycle(true);
  const memAfter = workingSet(child.pid) + (daemon ? workingSet(daemon.pid) : 0);
  const result = { kind, initOk: !!init.result, contentBytes: Buffer.byteLength(content), memBeforeMB: memBefore / 1048576, memAfterMB: memAfter / 1048576, tools: {} };
  for (const t of tools) result.tools[t] = stats(times[t]);
  client.close();
  if (daemon) { try { daemon.kill(); } catch {} }
  return result;
}
const results = [];
for (const kind of ['moon', 'official']) {
  try { results.push(await run(kind)); } catch (e) { results.push({ kind, error: String(e && e.stack || e) }); }
}
console.log(JSON.stringify(results, null, 2));
