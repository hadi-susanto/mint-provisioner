#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

__fixture() {
    printf '%s/fixtures/runner/%s' "$HARNESS_TESTS_DIR" "$1"
}

# Checks the calls that would fail this test, then forgets them because they were expected.
__expect_stray() {
    assert_eq "$1" "$(cat -- "$MOCK_STRAY")" "stray calls differ"
    : > "$MOCK_STRAY"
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

test_sandbox_points_directories_into_the_sandbox() {
    assert_eq "$SANDBOX/config" "$MP_CONFIG_DIR"
    assert_eq "$SANDBOX/state" "$MP_STATE_DIR"
    assert_eq "$SANDBOX/cache" "$MP_CACHE_DIR"
    assert_eq "$SANDBOX/opt" "$MP_INSTALL_DIR"
    assert_eq "$SANDBOX/user-bin" "$MP_BIN_DIR"
    assert_eq "$SANDBOX/root" "$MP_SYSTEM_ROOT"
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

    __expect_stray 'curl --silent https://example.invalid/a\ b'
}

test_guard_mock_call_fails_test_even_when_ignored() {
    run_cmd "$HARNESS_TESTS_DIR/run.sh" "$(__fixture test_mock.sh)"

    assert_status 1
    assert_contains "$RUN_STDOUT" "FAIL test_mock.sh::test_calls_curl (called a guard mock)"
    assert_contains "$RUN_STDOUT" "curl --silent https://example.invalid"
}

test_mock_reply_prints_stdout_and_returns_status() {
    mock_reply apt-cache 3 --stdout $'two\nlines\n'

    run_cmd apt-cache policy htop

    assert_status 3
    assert_eq $'two\nlines' "$RUN_STDOUT"
    assert_eq "" "$RUN_STDERR"
}

test_replied_call_passes_without_a_log_assert() {
    run_cmd "$HARNESS_TESTS_DIR/run.sh" "$(__fixture test_reply.sh)"

    assert_contains "$RUN_STDOUT" "ok   test_reply.sh::test_replied_call"
}

test_stray_call_fails_even_after_a_log_assert() {
    run_cmd "$HARNESS_TESTS_DIR/run.sh" "$(__fixture test_reply.sh)"

    assert_status 1
    assert_contains "$RUN_STDOUT" "FAIL test_reply.sh::test_asserted_stray_call (called a guard mock)"
    assert_contains "$RUN_STDOUT" "FAIL test_reply.sh::test_call_with_other_arguments (called a guard mock)"
}

test_newest_matching_reply_wins() {
    mock_reply dpkg-query 1
    mock_reply dpkg-query 0 --stdout "code" --args "* code"
    mock_reply dpkg-query 0 --stdout "htop" --args "* htop"

    run_cmd dpkg-query -W code
    assert_status 0
    assert_eq "code" "$RUN_STDOUT"

    run_cmd dpkg-query -W other
    assert_status 1

    mock_reply dpkg-query 0 --stdout "new" --args "* code"
    run_cmd dpkg-query -W code
    assert_eq "new" "$RUN_STDOUT"
}

test_the_architecture_has_a_default_reply() {
    run_cmd dpkg --print-architecture
    assert_status 0
    assert_eq amd64 "$RUN_STDOUT"

    mock_reply dpkg 0 --args "--print-architecture" --stdout $'arm64\n'
    run_cmd dpkg --print-architecture
    assert_eq arm64 "$RUN_STDOUT"
}

test_mock_download_writes_the_file() {
    printf 'a\0b\n' > file
    mkdir dl
    mock_download https://example.com/a "$SANDBOX/file"

    run_cmd aria2c -x 4 -d dl -o name -- https://example.com/a
    assert_status 0
    cmp file dl/name
}

test_build_deb() {
    build_deb app app.deb
    assert_eq app "$(dpkg-deb -f app.deb Package)"
}

test_mock_reply_reaches_child_processes() {
    mock_reply curl 0 --stdout "body"

    run_cmd bash -c 'curl https://example.invalid'

    assert_status 0
    assert_eq "body" "$RUN_STDOUT"
}

test_mock_reply_mocks_any_command() {
    mock_reply id 0 --stdout "0"

    run_cmd id -u

    assert_eq "0" "$RUN_STDOUT"
}

test_mock_reply_rejects_bad_options() {
    run_cmd mock_reply curl 0 --stdin x
    assert_status 2
    assert_contains "$RUN_STDERR" "unknown option --stdin"

    run_cmd mock_reply curl 0 --stdout
    assert_status 2
    assert_contains "$RUN_STDERR" "--stdout needs a value"
}

test_mock_missing_hides_mock_and_real_command() {
    # A stand-in for a command that the real system has, mocked like add-apt-repository.
    mkdir -- "$SANDBOX/system"
    printf '#!/bin/sh\necho real\n' > "$SANDBOX/system/gpg"
    chmod +x "$SANDBOX/system/gpg"
    export PATH="$SANDBOX/bin:$SANDBOX/system:${PATH#*:}"

    mock_missing gpg
    run_cmd command -v gpg
    assert_status 1

    run_cmd gpg --version
    assert_status 127

    # Other real commands and mocks are still found, and a second command can be hidden too.
    command -v sed >/dev/null
    assert_eq "$SANDBOX/bin/curl" "$(command -v curl)"
    mock_missing curl
    run_cmd command -v curl
    assert_status 1
}

test_assert_mock_log_compares_and_clears() {
    mock_reply curl 0
    curl "a b"
    curl c

    run_cmd assert_mock_log "curl c"
    assert_status 1
    assert_contains "$RUN_STDERR" "mock calls differ"

    assert_mock_log $'curl a\\ b\ncurl c'
    assert_mock_log ""
}

test_sudo_mock_runs_mocks_and_logs_both_calls() {
    mock_reply apt-get 100

    run_cmd sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y htop

    assert_status 100
    assert_mock_log "$(printf '%s\n' \
        'sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y htop' 'apt-get install -y htop')"
}

test_sudo_mock_runs_real_install_and_rm_in_the_sandbox() {
    printf 'text' > "$TMPDIR/source"

    sudo install -D -m 644 -- "$TMPDIR/source" "$SANDBOX/root/etc/file"
    assert_file "$SANDBOX/root/etc/file" --content "text"

    sudo rm -f -- "$SANDBOX/root/etc/file"
    assert_no_file "$SANDBOX/root/etc/file"
}

test_sudo_mock_refuses_other_commands() {
    run_cmd sudo touch "$SANDBOX/file"
    assert_status 1
    assert_contains "$RUN_STDERR" "mock: sudo refused: command not allowed: touch"
    __expect_stray "sudo touch $SANDBOX/file"

    run_cmd sudo env A=1 touch "$SANDBOX/file"
    assert_contains "$RUN_STDERR" "command not allowed: touch"
    __expect_stray "sudo env A=1 touch $SANDBOX/file"

    run_cmd sudo env PATH=/nowhere apt-get update
    assert_contains "$RUN_STDERR" "env must not change PATH"
    __expect_stray "sudo env PATH=/nowhere apt-get update"

    run_cmd sudo env -i apt-get update
    assert_contains "$RUN_STDERR" "command not allowed: -i"
    __expect_stray "sudo env -i apt-get update"

    run_cmd sudo /usr/bin/apt-get update
    assert_contains "$RUN_STDERR" "command not allowed: /usr/bin/apt-get"
    __expect_stray "sudo /usr/bin/apt-get update"

    assert_no_file "$SANDBOX/file"
}

test_sudo_mock_refuses_paths_outside_the_sandbox() {
    # None of these paths exists, so a broken check could not delete or write anything real.
    local outside="/nonexistent-mp-test/file"
    local each

    printf 'text' > "$TMPDIR/source"
    ln -s -- /nonexistent-mp-test "$SANDBOX/link"

    for each in "$outside" "$SANDBOX/../../../../../../..$outside" "$SANDBOX/link/file" "../../../../../../..$outside"; do
        run_cmd sudo rm -f -- "$each"
        assert_status 1
        assert_contains "$RUN_STDERR" "path outside the sandbox: $each"

        run_cmd sudo install -m 644 "$TMPDIR/source" "$each"
        assert_status 1
        assert_contains "$RUN_STDERR" "path outside the sandbox: $each"
    done

    run_cmd sudo install "--target-directory=$outside" "$TMPDIR/source"
    assert_contains "$RUN_STDERR" "path outside the sandbox: $outside"

    run_cmd sudo install "-t$outside" "$TMPDIR/source"
    assert_contains "$RUN_STDERR" "as its own argument"

    assert_eq "10" "$(wc -l < "$MOCK_STRAY")"
    : > "$MOCK_STRAY"
}

test_sudo_mock_deletes_a_symlink_not_its_target() {
    ln -s -- /nonexistent-mp-test "$SANDBOX/link"

    sudo rm -f -- "$SANDBOX/link"

    assert_no_file "$SANDBOX/link"
}

test_sudo_mock_needs_a_reply_for_options() {
    run_cmd sudo -v
    assert_status 1
    __expect_stray "sudo -v"

    mock_reply sudo 0 --args "-v"
    run_cmd sudo -v
    assert_status 0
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

test_run_dialog_types_after_the_text_and_passes_the_status() {
    local -a steps=("Name: " $'mint\n' "Again: " $'secret\n')

    # shellcheck disable=SC2016 # expanded by the inner bash
    run_dialog steps bash -c 'read -r -p "Name: " a; read -r -s -p "Again: " b; echo "<$a|${#b}>"; exit 4'

    assert_status 4
    assert_contains "$RUN_STDOUT" "<mint|6>"
    assert_not_contains "$RUN_STDOUT" "secret"
    assert_eq "" "$RUN_STDERR"
}

test_run_dialog_waits_for_new_output() {
    local -a steps=("Next: " $'one\n' "Next: " $'two\n')

    # shellcheck disable=SC2016 # expanded by the inner bash
    run_dialog steps bash -c 'read -r -p "Next: " a; sleep 0.2; read -r -s -p "Next: " b; echo "<$a|$b>"'

    assert_status 0
    assert_eq $'Next: one\nNext: <one|two>' "$RUN_STDOUT"
}

test_run_dialog_passes_ctrl_c() {
    local -a steps=("Name: " $'\x03')

    run_dialog steps bash -c 'read -r -p "Name: "; echo not-reached'

    assert_status 130
    assert_not_contains "$RUN_STDOUT" "not-reached"
}

test_run_dialog_fails_and_stops_the_command_when_a_text_never_comes() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Never" "")

    # Longer than the timeout of a test, so this one fails when the command is not stopped.
    run_cmd run_dialog steps sleep 60

    assert_status 1
    assert_contains "$RUN_STDERR" "missing: Never"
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

test_assert_file_passes_and_fails() {
    printf 'one\ntwo\n' > "$SANDBOX/file"

    assert_file "$SANDBOX/file"
    assert_file "$SANDBOX/file" --content $'one\ntwo'

    run_cmd assert_file "$SANDBOX/file" --content "one"
    assert_status 1
    assert_contains "$RUN_STDERR" "file content differs"

    run_cmd assert_file "$SANDBOX/none"
    assert_status 1
    assert_contains "$RUN_STDERR" "file not found"

    run_cmd assert_file "$SANDBOX/file" "one"
    assert_status 2
}

test_assert_no_file_passes_and_fails() {
    assert_no_file "$SANDBOX/none"

    ln -s -- "$SANDBOX/none" "$SANDBOX/broken"
    run_cmd assert_no_file "$SANDBOX/broken"
    assert_status 1
    assert_contains "$RUN_STDERR" "unexpected file"
}

test_assert_not_contains_passes_and_fails() {
    run_cmd assert_not_contains "haystack" "needle"
    assert_status 0

    run_cmd assert_not_contains "haystack" "st"
    assert_status 1
    assert_contains "$RUN_STDERR" "found: st"
}

run_tests
