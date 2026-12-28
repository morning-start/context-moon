#!/usr/bin/env sh
set -eu

source_root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

if [ ! -x "$source_root/context-moon" ]; then
  echo "install: context-moon binary not found next to install.sh in $source_root" >&2
  exit 1
fi
for dir in .claude-plugin hosts; do
  if [ ! -d "$source_root/$dir" ]; then
    echo "install: missing host resource directory $dir in $source_root" >&2
    exit 1
  fi
done

install_root="${CONTEXT_MOON_INSTALL_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/context-moon}"
source_root_real=$(CDPATH= cd -- "$source_root" && pwd -P)
if [ -d "$install_root" ]; then
  install_root_real=$(CDPATH= cd -- "$install_root" && pwd -P)
else
  install_root_real=$(printf '%s\n' "$install_root")
fi
if [ "$install_root_real" = "$source_root_real" ]; then
  echo "install: choose an install directory different from the extracted package directory; the portable layout is already usable in place" >&2
  exit 1
fi
bin_dir="$install_root/bin"
mkdir -p "$bin_dir"

install -m 755 "$source_root/context-moon" "$bin_dir/context-moon"
if [ -x "$source_root/context-mode" ]; then
  install -m 755 "$source_root/context-mode" "$bin_dir/context-mode"
else
  install -m 755 "$source_root/context-moon" "$bin_dir/context-mode"
fi

for dir in .claude-plugin hosts; do
  rm -rf "$install_root/$dir"
  cp -R "$source_root/$dir" "$install_root/$dir"
done
for file in README.md LICENSE; do
  if [ -f "$source_root/$file" ]; then
    cp "$source_root/$file" "$install_root/$file"
  fi
done

path_entry="$bin_dir"
if [ "${CONTEXT_MOON_NO_PATH:-0}" != "1" ]; then
  case "${SHELL:-}" in
    */zsh) rc="$HOME/.zshrc" ;;
    */bash) rc="$HOME/.bashrc" ;;
    *) rc="$HOME/.profile" ;;
  esac
  if [ ! -f "$rc" ] && [ "$rc" = "$HOME/.zshrc" ]; then
    rc="$HOME/.zprofile"
  fi
  if [ ! -f "$rc" ] && [ "$rc" = "$HOME/.bashrc" ]; then
    rc="$HOME/.profile"
  fi
  if ! grep -Fq "$path_entry" "$rc" 2>/dev/null; then
    printf '\n# context-moon\n' >> "$rc"
    printf 'export PATH="%s:$PATH"\n' "$path_entry" >> "$rc"
    echo "Added $bin_dir to PATH in $rc"
  fi
fi

"$bin_dir/context-moon" --version

echo
echo "Installed to: $install_root"
if [ "${CONTEXT_MOON_NO_PATH:-0}" = "1" ]; then
  echo "PATH not updated. Add this directory to PATH: $bin_dir"
else
  echo "Restart your shell or source $rc, then run:"
fi
echo "  context-moon setup --list"
echo "  context-moon setup --repair --agents claude-code --yes"
