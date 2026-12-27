import { existsSync, readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const required = [
  'bin/context-moon.js',
  'bin/context-mode.js',
  'bin/win32-x64/context-moon.exe',
  'lib/npm-launch.js',
  '.claude-plugin/marketplace.json',
  'hosts/claude-code/.claude-plugin/plugin.json',
  'hosts/claude-code/.codex-plugin/plugin.json',
  'hosts/dsh/package.json',
  'README.md',
  'LICENSE',
];

const missing = required.filter((file) => !existsSync(path.join(root, file)));
if (missing.length > 0) {
  console.error('npm package is missing required files:');
  for (const file of missing) console.error('  - ' + file);
  process.exit(1);
}

const pkg = JSON.parse(readFileSync(path.join(root, 'package.json'), 'utf8'));
if (pkg.name !== 'context-moon' || pkg.version !== '0.1.0') {
  console.error('unexpected package name/version: ' + pkg.name + '@' + pkg.version);
  process.exit(1);
}
console.log('npm package files are present');
