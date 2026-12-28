#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

arch="$(uname -m)"
if [[ "$arch" != "x86_64" && "$arch" != "amd64" ]]; then
  echo "package-release: unsupported architecture $arch; only x86_64 is built" >&2
  exit 1
fi

version="$(sed -n 's/^version[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' moon.mod | head -n 1)"
if [[ -z "$version" ]]; then
  echo "package-release: version not found in moon.mod" >&2
  exit 1
fi

binary="_build/native/release/build/cmd/context-moon/context-moon"
if [[ ! -f "$binary" && -f "${binary}.exe" ]]; then
  binary="${binary}.exe"
fi
if [[ ! -f "$binary" ]]; then
  echo "package-release: native release binary not found at $binary; run 'moon build --release --target native cmd/context-moon' first" >&2
  exit 1
fi

name="context-moon-v${version}-linux-x64"
stage="dist/$name"
rm -rf "$stage"
mkdir -p "$stage"

cp "$binary" "$stage/context-moon"
cp "$binary" "$stage/context-mode"
chmod 755 "$stage/context-moon" "$stage/context-mode"

for dir in .claude-plugin hosts; do
  if [[ ! -d "$dir" ]]; then
    echo "package-release: missing host resource directory $dir" >&2
    exit 1
  fi
  cp -R "$dir" "$stage/$dir"
done

cp README.mbt.md "$stage/README.md"
cp LICENSE "$stage/LICENSE"
cp packaging/linux/install.sh "$stage/install.sh"
chmod 755 "$stage/install.sh"

archive="dist/$name.tar.gz"
rm -f "$archive"
tar -czf "$archive" -C dist "$name"

echo "created $archive ($(wc -c < "$archive") bytes)"
