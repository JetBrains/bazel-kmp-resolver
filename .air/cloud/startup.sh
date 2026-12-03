#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."

# Native Image needs a C compiler, linker and zlib headers.
if ! command -v gcc >/dev/null 2>&1 || ! dpkg -s build-essential zlib1g-dev >/dev/null 2>&1; then
  echo 'Installing native build prerequisites...'
  sudo apt-get update
  sudo apt-get install -y build-essential zlib1g-dev
fi

healthcheck() {
  echo 'Running Kotlin tests to verify the resolver and prime dependencies...'
  ./kotlin test
  echo 'Caching the project GraalVM archives...'
  ./kotlin do cacheGraalVmArchives
  echo 'Building and testing the GraalVM native image...'
  ./kotlin do buildNativeImage
  ./kotlin do testNativeImage
  echo 'Environment checks completed.'
}

if [ "${AIR_STARTUP_MODE:-}" = warmup ]; then
  healthcheck
fi
