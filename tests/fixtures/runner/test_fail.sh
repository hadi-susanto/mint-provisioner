#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../../lib/harness.sh"

# Fixture for test_runner.sh: one passing and one failing test.

test_passes() {
    assert_eq 1 1
}

test_fails() {
    assert_eq "expected" "actual"
}

run_tests
