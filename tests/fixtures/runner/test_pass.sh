#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../../lib/harness.sh"

# Fixture for test_runner.sh: two passing tests.

test_first_passes() {
    assert_eq 1 1
}

test_second_passes() {
    assert_contains "abc" "b"
}

run_tests
