#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../../lib/harness.sh"

# Fixture for test_harness.sh: checks that nothing from the caller's environment reaches a test. The calling
# test exports MP_FOO, HARNESS_TIMEOUT, NO_COLOR and XDG_CONFIG_HOME.

test_environment_is_clean() {
    assert_eq "" "${MP_FOO:-}" "MP_FOO leaked"
    assert_eq "" "${HARNESS_TMP:-}" "HARNESS_TMP leaked"
    assert_eq "" "${HARNESS_RESULTS:-}" "HARNESS_RESULTS leaked"
    assert_eq "" "${HARNESS_TIMEOUT:-}" "HARNESS_TIMEOUT leaked"
    assert_eq "" "${NO_COLOR:-}" "NO_COLOR leaked"
    assert_eq "" "${XDG_CONFIG_HOME:-}" "XDG_CONFIG_HOME leaked"
}

run_tests
