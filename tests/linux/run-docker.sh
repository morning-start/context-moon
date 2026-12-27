#!/usr/bin/env bash
# Run the Linux test suite in a Docker image. The repository is mounted
# read-only and copied into the container without host build artifacts, so the
# run starts from a clean tree and cannot write root-owned files back to the
# checkout.
set -euo pipefail

image="${1:-context-moon-linux-test}"

docker run --rm \
  --volume "$PWD:/src:ro" \
  "$image" \
  bash -c 'mkdir -p /work && tar -C /src --exclude=./_build --exclude=./.git -cf - . | tar -C /work -xf - && cd /work && bash tests/linux/run.sh'
