#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."

healthcheck() {
    echo "Running the Kotlin test suite and warming dependency and build caches"
    ./kotlin test
}

if [[ "${AIR_STARTUP_MODE:-}" == warmup ]]; then
    healthcheck
fi
