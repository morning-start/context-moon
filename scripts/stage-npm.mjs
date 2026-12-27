import { copyFileSync, mkdirSync, existsSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const source = path.join(
  root,
  '_build',
  'native',
  'release',
  'build',
  'cmd',
  'context-moon',
  'context-moon.exe',
);
const targetDir = path.join(root, 'bin', 'win32-x64');
const target = path.join(targetDir, 'context-moon.exe');

if (!existsSync(source)) {
  console.error('stage-npm: release binary not found at ' + source);
  console.error('Run `moon build --release --target native cmd/context-moon` first.');
  process.exit(1);
}
mkdirSync(targetDir, { recursive: true });
copyFileSync(source, target);
console.log('staged ' + target);
