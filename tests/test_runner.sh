#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

__fixture() {
    printf '%s/fixtures/runner/%s' "$HARNESS_TESTS_DIR" "$1"
}

# Waits up to five seconds for a file to appear.
__wait_for_file() {
    local file="$1"
    local attempt

    for attempt in {1..50}; do
        if [[ -e "$file" ]]; then
            return 0
        fi

        sleep 0.1
    done

    printf 'timed out waiting for %s (%s attempts)\n' "$file" "$attempt" >&2

    return 1
}

# Builds a copy of the runner and harness in the sandbox, with the given test files, to test discovery without
# running the real suite.
__make_suite() {
    local suite="$SANDBOX/suite"
    local name

    mkdir -p -- "$suite/lib" "$suite/mocks"
    cp -- "$HARNESS_TESTS_DIR/run.sh" "$suite/run.sh"
    cp -- "$HARNESS_TESTS_DIR/lib/harness.sh" "$suite/lib/harness.sh"
    cp -- "$HARNESS_TESTS_DIR/mocks/mock" "$suite/mocks/mock"

    for name in "$@"; do
        cat > "$suite/$name" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

test_passes() {
    assert_eq 1 1
}

run_tests
EOF
    done

    printf 'not a test\n' > "$suite/helper.sh"
}

test_all_passing_exits_0() {
    run_cmd "$HARNESS_TESTS_DIR/run.sh" "$(__fixture test_pass.sh)"

    assert_status 0
    assert_contains "$RUN_STDOUT" "ok   test_pass.sh::test_first_passes"
    assert_contains "$RUN_STDOUT" "2 passed, 0 failed"
}

test_failing_test_exits_1_and_is_listed() {
    run_cmd "$HARNESS_TESTS_DIR/run.sh" "$(__fixture test_fail.sh)"

    assert_status 1
    assert_contains "$RUN_STDOUT" "1 passed, 1 failed"
    assert_contains "$RUN_STDOUT" $'Failed tests:\n  test_fail.sh::test_fails'
    assert_contains "$RUN_STDOUT" "expected: expected"
}

test_given_files_are_all_run() {
    run_cmd "$HARNESS_TESTS_DIR/run.sh" "$(__fixture test_pass.sh)" "$(__fixture test_fail.sh)"

    assert_status 1
    assert_contains "$RUN_STDOUT" "3 passed, 1 failed"
}

test_without_arguments_runs_test_files_sorted() {
    __make_suite test_b.sh test_a.sh

    run_cmd "$SANDBOX/suite/run.sh"

    assert_status 0
    assert_contains "$RUN_STDOUT" $'ok   test_a.sh::test_passes\nok   test_b.sh::test_passes'
    assert_contains "$RUN_STDOUT" "2 passed, 0 failed"
}

test_missing_file_is_usage_error() {
    run_cmd "$HARNESS_TESTS_DIR/run.sh" "$SANDBOX/test_missing.sh"

    assert_status 2
    assert_contains "$RUN_STDERR" "Not a test file"
    assert_eq "" "$RUN_STDOUT"
}

test_file_not_named_test_is_usage_error() {
    printf 'true\n' > "$SANDBOX/helper.sh"

    run_cmd "$HARNESS_TESTS_DIR/run.sh" "$(__fixture test_pass.sh)" "$SANDBOX/helper.sh"

    assert_status 2
    assert_contains "$RUN_STDERR" "Not a test file"
    assert_eq "" "$RUN_STDOUT"
}

test_file_exiting_without_results_fails() {
    run_cmd "$HARNESS_TESTS_DIR/run.sh" "$(__fixture test_broken.sh)"

    assert_status 1
    assert_contains "$RUN_STDOUT" "FAIL test_broken.sh exited with status 3 without a failed test"
    assert_contains "$RUN_STDOUT" "0 passed, 1 failed"
}

test_failures_of_several_files_are_listed_in_order() {
    run_cmd "$HARNESS_TESTS_DIR/run.sh" "$(__fixture test_fail.sh)" "$(__fixture test_pass.sh)" \
        "$(__fixture test_broken.sh)"

    assert_status 1
    assert_contains "$RUN_STDOUT" "3 passed, 2 failed"
    assert_contains "$RUN_STDOUT" $'Failed tests:\n  test_fail.sh::test_fails\n  test_broken.sh (exit 3)'
}

test_temporary_root_is_removed() {
    run_cmd "$HARNESS_TESTS_DIR/run.sh" "$(__fixture test_fail.sh)"

    assert_status 1
    assert_eq "" "$(ls -A -- "$TMPDIR")"
}

test_interrupt_exits_130_and_stops_tests() {
    local runner_pid
    local status=0
    local sleep_pid
    local attempt

    export FIXTURE_STATE="$SANDBOX/state"
    mkdir -p -- "$FIXTURE_STATE"

    # Job control, so the runner does not start with SIGINT ignored, as from a terminal.
    set -m
    "$HARNESS_TESTS_DIR/run.sh" "$(__fixture test_wait.sh)" >"$SANDBOX/run.out" 2>&1 &
    runner_pid=$!
    set +m

    __wait_for_file "$FIXTURE_STATE/started"
    kill -INT "$runner_pid"
    wait "$runner_pid" || status=$?

    assert_eq 130 "$status"
    assert_contains "$(cat -- "$SANDBOX/run.out")" "Interrupted"
    assert_eq "" "$(ls -A -- "$TMPDIR")"

    sleep_pid="$(cat -- "$FIXTURE_STATE/sleep.pid")"

    for attempt in {1..20}; do
        if ! kill -0 "$sleep_pid" 2>/dev/null; then
            return 0
        fi

        sleep 0.1
    done

    assert_eq "gone" "still running after $attempt checks" "the test's sleep survived the interrupt"
}

run_tests
