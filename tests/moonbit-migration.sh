#!/usr/bin/env bash
# POSIX counterpart of tests/moonbit-migration.ps1.
# Runs the MoonBit migration gate without PowerShell: C surface ratchet,
# moon update/check/build/test and, on Linux, the process-level smoke test.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
export PATH="$HOME/.moon/bin:$PATH"

failures=()

run_check() {
  local name="$1"
  local token="$2"
  shift 2
  local out_log="$root/_build/moonbit-migration-${name}.log"
  mkdir -p "$root/_build"
  rm -f "$out_log"
  local code=0
  "$@" >"$out_log" 2>&1 || code=$?
  local ok=1
  if [[ $code -ne 0 ]]; then
    ok=0
  fi
  if [[ -n "$token" ]] && ! grep -qF -- "$token" "$out_log" 2>/dev/null; then
    ok=0
  fi
  if [[ $ok -eq 1 ]]; then
    echo "PASS $name"
  else
    if [[ -n "$token" ]]; then
      echo "FAIL $name token=$token exit=$code"
    else
      echo "FAIL $name exit=$code"
    fi
    tail -n 30 "$out_log" 2>/dev/null | sed 's/^/  /' || true
    failures+=("$name")
  fi
}

run_check 'moon-update' '' moon update
run_check 'c-surface' 'C_SURFACE_OK' moon run --target native tools/c_surface
run_check 'moon-check' '' moon check --target native
run_check 'moon-build' '' moon build --target native
run_check 'moon-test' '' moon test --target native

if [[ "$(uname -s)" == "Linux" ]]; then
  run_check 'linux-smoke' 'LINUX_SMOKE_OK' python3 tests/linux/smoke.py
else
  echo "SKIP linux-smoke (host $(uname -s))"
fi

if (( ${#failures[@]} > 0 )); then
  joined="$(IFS=,; echo "${failures[*]}")"
  echo "MOONBIT_MIGRATION_FAILED: $joined"
  exit 1
fi
echo "MOONBIT_MIGRATION_OK"
