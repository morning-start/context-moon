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

echo "=== MoonBit migration gate ==="
bash tests/moonbit-migration.sh

echo "LINUX_TEST_OK"
