const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const root = path.resolve(__dirname, '..');
const executable = path.join(root, 'bin', 'win32-x64', 'context-moon.exe');

if (!fs.existsSync(executable)) {
  console.error('context-moon: packaged Windows binary is missing: ' + executable);
  process.exit(1);
}

const args = process.argv.slice(2);
const command = args[0];
const setupCommands = new Set(['setup', 'migrate', 'upgrade']);
const cwd = setupCommands.has(command) ? root : process.cwd();

const result = spawnSync(executable, args, {
  cwd,
  env: {
    ...process.env,
    CONTEXT_MOON_BIN: executable,
    CONTEXT_MOON_ROOT: root,
  },
  stdio: 'inherit',
  windowsHide: false,
});

if (result.error) {
  console.error('context-moon: failed to start the packaged binary: ' + result.error.message);
  process.exit(1);
}
if (result.signal) {
  process.kill(process.pid, result.signal);
}
process.exit(result.status ?? 1);
