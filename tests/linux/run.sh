#!/usr/bin/env bash
# Linux test entry point. Run inside the Docker image built from
# tests/linux/Dockerfile (or in an equivalent Ubuntu environment with the
# MoonBit toolchain and python3 available).
set -euo pipefail

cd "$(dirname "$0")/../.."
export PATH="$HOME/.moon/bin:/root/.moon/bin:$PATH"

echo "=== Linux environment ==="
uname -a
cat /etc/os-release | head -3
moon version --all

echo "=== C surface ratchet ==="
python3 tests/linux/check_c_surface.py

echo "=== Update MoonBit package registry ==="
moon update

echo "=== Build all native packages ==="
moon build --target native

echo "=== Unit tests ==="
moon test --target native

echo "=== Process-level Linux smoke test ==="
python3 tests/linux/smoke.py

echo "LINUX_TEST_OK"
