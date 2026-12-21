#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../../lib/harness.sh"

# Fixture for test_harness.sh: calls a guard mock and ignores its status; the harness still fails the test.

test_calls_curl() {
    curl --silent https://example.invalid 2>/dev/null || true
}

run_tests
