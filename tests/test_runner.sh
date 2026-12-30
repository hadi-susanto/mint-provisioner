#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

__fixture() {
    printf '%s/fixtures/runner/%s' "$HARNESS_TESTS_DIR" "$1"
}

# Waits up to five seconds until a folder has this many .pid files: __wait_for_pids <dir> <count>.
__wait_for_pids() {
    local dir="$1"
    local count="$2"
    local attempt

    for attempt in {1..50}; do
        if (( $(find "$dir" -name '*.pid' | wc -l) >= count )); then
            return 0
        fi

        sleep 0.1
    done

    printf 'timed out waiting for %s files in %s (%s attempts)\n' "$count" "$dir" "$attempt" >&2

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

# Adds a test file with one test to the suite of __make_suite: __suite_file <name> <body>. The body can use
# `note <line>`, which appends a line to $FIXTURE_LOG, and `await <line>`, which waits up to five seconds for one.
__suite_file() {
    cat > "$SANDBOX/suite/$1" <<EOF
#!/usr/bin/env bash
set -euo pipefail

source "$SANDBOX/suite/lib/harness.sh"

note() {
    printf '%s\n' "\$1" >> "\$FIXTURE_LOG"
}

await() {
    local attempt

    for attempt in {1..50}; do
        if grep -qx "\$1" "\$FIXTURE_LOG"; then
            return 0
        fi

        sleep 0.1
    done

    printf 'no "%s" after %s attempts\n' "\$1" "\$attempt"

    return 1
}

test_one() {
    $2
}

run_tests
EOF
}

# Makes an empty suite and the log that its files share.
__make_shared_suite() {
    export FIXTURE_LOG="$SANDBOX/log"
    : > "$FIXTURE_LOG"
    __make_suite "$@"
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

test_files_run_at_the_same_time() {
    __make_shared_suite
    __suite_file test_a.sh "note a; await b"
    __suite_file test_b.sh "note b; await a"

    run_cmd "$SANDBOX/suite/run.sh" --jobs 2

    assert_status 0
    assert_contains "$RUN_STDOUT" "2 passed, 0 failed"
}

test_one_job_runs_one_file_after_another() {
    __make_shared_suite
    __suite_file test_a.sh "note 'start a'; sleep 0.3; note 'end a'"
    __suite_file test_b.sh "note 'start b'"

    run_cmd "$SANDBOX/suite/run.sh" --jobs 1

    assert_status 0
    assert_eq $'start a\nend a\nstart b' "$(cat -- "$FIXTURE_LOG")"
}

test_the_output_is_in_the_order_of_the_files() {
    __make_shared_suite test_d.sh
    # The first file ends last, and the next two fail in different ways.
    __suite_file test_a.sh "await c; echo late; return 1"
    printf 'echo broken\nexit 3\n' > "$SANDBOX/suite/test_b.sh"
    __suite_file test_c.sh "note c; return 1"

    run_cmd "$SANDBOX/suite/run.sh" --jobs 4

    assert_status 1
    assert_eq "FAIL test_a.sh::test_one (status 1)
     | late
broken
FAIL test_b.sh exited with status 3 without a failed test
FAIL test_c.sh::test_one (status 1)
ok   test_d.sh::test_passes

1 passed, 3 failed

Failed tests:
  test_a.sh::test_one
  test_b.sh (exit 3)
  test_c.sh::test_one" "$RUN_STDOUT"
}

test_a_file_that_is_killed_stops_the_run() {
    __make_shared_suite
    # shellcheck disable=SC2016 # expanded by the file
    printf 'kill -KILL "$$"\n' > "$SANDBOX/suite/test_a.sh"
    __suite_file test_b.sh "await never"

    run_cmd "$SANDBOX/suite/run.sh" --jobs 2

    assert_status 130
    assert_contains "$RUN_STDERR" "test_a.sh stopped by a signal (status 137)"
    assert_eq "" "$(ls -A -- "$TMPDIR")"
}

test_bad_options_are_usage_errors() {
    local line
    local -a form

    for line in "--jobs" "--jobs 0" "--jobs -1" "--jobs x" "--jobs 2x" "--jobs 1000" "--bogus"; do
        read -ra form <<< "$line"
        run_cmd "$HARNESS_TESTS_DIR/run.sh" "$(__fixture test_pass.sh)" "${form[@]}"

        assert_status 2
        assert_eq "" "$RUN_STDOUT" "$line"
        assert_contains "$RUN_STDERR" "${form[0]}" "$line"
    done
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
    local alive
    local attempt

    export FIXTURE_STATE="$SANDBOX/state"
    mkdir -p -- "$FIXTURE_STATE"

    # Job control, so the runner does not start with SIGINT ignored, as from a terminal.
    set -m
    "$HARNESS_TESTS_DIR/run.sh" --jobs 2 "$(__fixture test_wait.sh)" "$(__fixture test_wait.sh)" \
        >"$SANDBOX/run.out" 2>&1 &
    runner_pid=$!
    set +m

    __wait_for_pids "$FIXTURE_STATE" 2
    kill -INT "$runner_pid"
    wait "$runner_pid" || status=$?

    assert_eq 130 "$status"
    assert_contains "$(cat -- "$SANDBOX/run.out")" "Interrupted"
    assert_eq "" "$(ls -A -- "$TMPDIR")"

    for attempt in {1..20}; do
        alive="$(cat -- "$FIXTURE_STATE"/*.pid | xargs ps -o pid= -p 2>/dev/null || true)"

        if [[ -z "$alive" ]]; then
            return 0
        fi

        sleep 0.1
    done

    assert_eq "gone" "still running after $attempt checks" "a sleep of the tests survived the interrupt"
}

run_tests
