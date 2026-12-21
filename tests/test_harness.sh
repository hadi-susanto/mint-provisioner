#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

__fixture() {
    printf '%s/fixtures/runner/%s' "$HARNESS_TESTS_DIR" "$1"
}

test_sandbox_sets_home_tmpdir_and_locale() {
    assert_eq "$SANDBOX/home" "$HOME"
    assert_eq "$SANDBOX/tmp" "$TMPDIR"
    assert_eq "C" "$LC_ALL"
    assert_eq "$SANDBOX" "$PWD"
    [[ -d "$HOME" && -d "$TMPDIR" ]]
}

test_sandbox_unsets_xdg_and_color_variables() {
    assert_eq "" "${XDG_CONFIG_HOME:-}${XDG_STATE_HOME:-}${XDG_CACHE_HOME:-}${XDG_DATA_HOME:-}${XDG_RUNTIME_DIR:-}"
    assert_eq "" "${NO_COLOR:-}${FORCE_COLOR:-}"
}

test_sandbox_points_catalog_to_empty_sandbox_folders() {
    assert_eq "$SANDBOX/categories" "$MP_CATEGORIES"
    assert_eq "" "$(ls -A -- "$MP_CATEGORIES")"
    assert_eq "$SANDBOX/modules" "$MP_MODULES"
    assert_eq "" "$(ls -A -- "$MP_MODULES")"
}

test_sandbox_unsets_caller_environment() {
    run_cmd env MP_FOO=1 HARNESS_TIMEOUT=5 NO_COLOR=1 XDG_CONFIG_HOME=/nowhere \
        "$HARNESS_TESTS_DIR/run.sh" "$(__fixture test_env.sh)"

    assert_status 0
}

test_sandbox_puts_guard_mocks_first_on_path() {
    local mock_name

    assert_eq "$SANDBOX/bin" "${PATH%%:*}"

    for mock_name in "${HARNESS_MOCKS[@]}"; do
        assert_eq "$SANDBOX/bin/$mock_name" "$(command -v "$mock_name")"
    done
}

test_guard_mock_logs_call_and_fails() {
    run_cmd curl --silent "https://example.invalid/a b"

    assert_status 1
    assert_contains "$RUN_STDERR" "mock: curl must not run in tests"
    assert_eq 'curl --silent https://example.invalid/a\ b' "$(cat -- "$MOCK_LOG")"

    # The call was expected here; clear it so the stray-call check passes.
    : > "$MOCK_LOG"
}

test_guard_mock_call_fails_test_even_when_ignored() {
    run_cmd "$HARNESS_TESTS_DIR/run.sh" "$(__fixture test_mock.sh)"

    assert_status 1
    assert_contains "$RUN_STDOUT" "FAIL test_mock.sh::test_calls_curl (called a guard mock)"
    assert_contains "$RUN_STDOUT" "curl --silent https://example.invalid"
}

test_slow_test_times_out() {
    local started="$SECONDS"

    run_cmd env HARNESS_TIMEOUT=1 "$HARNESS_TESTS_DIR/run.sh" "$(__fixture test_slow.sh)"

    assert_status 1
    assert_contains "$RUN_STDOUT" "FAIL test_slow.sh::test_sleeps (timed out after 1s)"
    (( SECONDS - started < 5 ))
}

test_file_without_tests_fails() {
    run_cmd "$HARNESS_TESTS_DIR/run.sh" "$(__fixture test_empty.sh)"

    assert_status 1
    assert_contains "$RUN_STDOUT" "FAIL test_empty.sh: no test_* functions"
}

test_run_cmd_captures_streams_and_status() {
    run_cmd bash -c 'printf out; printf err >&2; exit 4'

    assert_status 4
    assert_eq "out" "$RUN_STDOUT"
    assert_eq "err" "$RUN_STDERR"
}

test_run_cmd_reads_stdin_from_dev_null() {
    run_cmd cat

    assert_status 0
    assert_eq "" "$RUN_STDOUT"
}

test_mp_run_runs_checkout_mp() {
    mp_run help

    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: mp"
}

test_run_tty_gives_terminal_and_status() {
    run_tty "" bash -c '[[ -t 1 && -t 2 ]] && printf "on a tty"; exit 3'

    assert_status 3
    assert_eq "on a tty" "$RUN_STDOUT"
    assert_eq "" "$RUN_STDERR"
}

test_run_tty_types_input() {
    # shellcheck disable=SC2016 # expanded by the child shell
    run_tty $'typed\n' bash -c 'read -r line; printf "got %s" "$line"'

    assert_status 0
    assert_contains "$RUN_STDOUT" "got typed"
}

test_use_lib_exports_paths_and_sources() {
    use_lib core/color.sh

    assert_eq "$HARNESS_REPO_DIR" "$MP_ROOT"
    assert_eq "$HARNESS_REPO_DIR/cmd" "$MP_CMD"
    assert_eq "$HARNESS_REPO_DIR/lib" "$MP_LIB"
    declare -F color_enabled >/dev/null
}

test_assert_eq_passes_and_fails() {
    run_cmd assert_eq same same
    assert_status 0

    run_cmd assert_eq one two
    assert_status 1
    assert_contains "$RUN_STDERR" "expected: one"
    assert_contains "$RUN_STDERR" "actual:   two"
}

test_assert_status_passes_and_fails() {
    RUN_STATUS=3
    assert_status 3

    run_cmd assert_status 1
    assert_status 1
}

test_assert_contains_passes_and_fails() {
    run_cmd assert_contains "haystack" "st"
    assert_status 0

    run_cmd assert_contains "haystack" "needle"
    assert_status 1
    assert_contains "$RUN_STDERR" "missing: needle"
}

test_assert_not_contains_passes_and_fails() {
    run_cmd assert_not_contains "haystack" "needle"
    assert_status 0

    run_cmd assert_not_contains "haystack" "st"
    assert_status 1
    assert_contains "$RUN_STDERR" "found: st"
}

run_tests
