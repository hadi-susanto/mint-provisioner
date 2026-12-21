#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../../lib/harness.sh"

# Fixture for test_runner.sh: waits to be interrupted. Writes "started" and the PID of its sleep into
# $FIXTURE_STATE, which the calling test created.

test_waits() {
    sleep 30 &
    printf '%s\n' "$!" > "$FIXTURE_STATE/sleep.pid"
    : > "$FIXTURE_STATE/started"
    wait
}

run_tests
