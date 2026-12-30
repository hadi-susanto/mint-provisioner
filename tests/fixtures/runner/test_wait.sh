#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../../lib/harness.sh"

# Fixture for test_runner.sh: waits to be interrupted. Writes the PID of its sleep into a file of its own in
# $FIXTURE_STATE, which the calling test created.

test_waits() {
    sleep 30 &
    printf '%s\n' "$!" > "$FIXTURE_STATE/$!.tmp"
    mv -- "$FIXTURE_STATE/$!.tmp" "$FIXTURE_STATE/$!.pid"
    wait
}

run_tests
