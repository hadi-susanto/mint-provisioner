#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../../lib/harness.sh"

# Fixture for test_harness.sh: runs past a short HARNESS_TIMEOUT.

test_sleeps() {
    sleep 30
}

run_tests
