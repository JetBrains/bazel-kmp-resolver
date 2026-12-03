#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."

healthcheck() {
  echo 'Running Kotlin tests to verify the resolver and prime dependencies...'
  ./kotlin test
  echo 'Caching the project GraalVM archives...'
  ./kotlin do cacheGraalVmArchives
  echo 'Environment checks completed.'
}

if [ "${AIR_STARTUP_MODE:-}" = warmup ]; then
  healthcheck
fi
