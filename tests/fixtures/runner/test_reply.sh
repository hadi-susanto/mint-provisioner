#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../../lib/harness.sh"

# Fixture for test_harness.sh: a mock call with a reply passes; one without fails the test, asserted or not.

test_replied_call() {
    mock_reply curl 0
    curl https://example.invalid
}

test_asserted_stray_call() {
    curl a 2>/dev/null || true
    assert_mock_log "curl a"
}

test_call_with_other_arguments() {
    mock_reply curl 0 --args "a"
    curl b 2>/dev/null || true
}

run_tests
