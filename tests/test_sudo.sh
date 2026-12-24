#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Waits up to 3 seconds until a command succeeds: __until <command> [arg...]
__until() {
    local polls

    for (( polls = 0; polls < 150; polls++ )); do
        if "$@"; then
            return 0
        fi

        sleep 0.02
    done

    return 1
}

__is_gone() {
    ! kill -0 "$1" 2>/dev/null
}

# Whether sudo was refreshed at least this many times.
__refreshed() {
    (( $(grep -c '^sudo -n -v$' "$MOCK_LOG") >= $1 ))
}

test_no_password_prompt_when_sudo_works() {
    use_lib core/sudo.sh
    mock_reply sudo 0 --args "-n true"
    sudo_start
    sudo_stop

    assert_mock_log "sudo -n true"
}

test_asks_once_when_needed_and_hides_the_first_message() {
    use_lib core/sudo.sh
    cat > "$SANDBOX/fake-sudo" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$SANDBOX/calls"
echo "sudo said $*" >&2
[[ "$1" == "-v" ]]
EOF
    chmod +x "$SANDBOX/fake-sudo"
    ln -sfn -- "$SANDBOX/fake-sudo" "$SANDBOX/bin/sudo"

    run_cmd sudo_start
    sudo_stop

    assert_status 0
    assert_file "$SANDBOX/calls" --content $'-n true\n-v'
    assert_eq "sudo said -v" "$RUN_STDERR"
}

test_refused_sudo_is_an_error_without_a_refresh() {
    use_lib core/sudo.sh
    mock_reply sudo 1
    run_cmd sudo_start

    assert_status 1
    assert_eq "[ERR ] sudo is needed to change the system, and was refused" "$RUN_STDERR"
    assert_eq "" "$__SUDO_REFRESH_PID"
    assert_mock_log $'sudo -n true\nsudo -v'
}

test_refreshes_until_stopped() {
    use_lib core/sudo.sh
    local refresh_pid
    local calls

    mock_reply sudo 0
    sudo_start --interval 0.1
    refresh_pid="$__SUDO_REFRESH_PID"
    __until __refreshed 2

    sudo_stop
    __is_gone "$refresh_pid"
    calls="$(wc -l < "$MOCK_LOG")"
    sleep 0.3
    assert_eq "$calls" "$(wc -l < "$MOCK_LOG")"
}

test_stop_is_safe_twice_and_without_a_start() {
    use_lib core/sudo.sh
    mock_reply sudo 0
    run_cmd sudo_stop
    assert_status 0
    sudo_start
    run_cmd sudo_stop
    assert_status 0
    run_cmd sudo_stop

    assert_status 0
    assert_eq "" "$RUN_STDOUT$RUN_STDERR"
}

test_refresh_ends_when_sudo_is_refused() {
    use_lib core/sudo.sh
    mock_reply sudo 0
    mock_reply sudo 1 --args "-n -v"
    sudo_start --interval 0.1

    __until __is_gone "$__SUDO_REFRESH_PID"
    assert_mock_log $'sudo -n true\nsudo -n -v'
}

test_refresh_ends_after_the_command_is_killed() {
    use_lib core/sudo.sh
    local command_pid

    mock_reply sudo 0
    # shellcheck disable=SC2016 # expanded by the inner bash
    bash -c 'source "$MP_LIB/core/sudo.sh"; sudo_start --interval 0.2; echo "$__SUDO_REFRESH_PID" > pid; exec sleep 30' &
    command_pid=$!
    __until test -s pid
    kill -9 "$command_pid"
    wait "$command_pid" || true

    __until __is_gone "$(< pid)"
}

test_a_pipe_closes_when_the_command_ends() {
    use_lib core/sudo.sh
    mock_reply sudo 0

    # The interval is longer than the timeout of a test, so this one fails when the sleep keeps the pipe open.
    # shellcheck disable=SC2016 # expanded by the inner bash
    assert_eq "done" "$(bash -c 'source "$MP_LIB/core/sudo.sh"; trap sudo_stop EXIT; sudo_start --interval 30
        sleep 0.2; echo done')"
}

test_stop_ends_the_sleep_too() {
    use_lib core/sudo.sh
    local sleep_pid

    mock_reply sudo 0
    sudo_start --interval 30
    __until pgrep -P "$__SUDO_REFRESH_PID" -x sleep > sleep.pid
    sleep_pid="$(< sleep.pid)"
    sudo_stop

    __until __is_gone "$sleep_pid"
}

test_refresh_does_not_hold_the_lock() {
    use_lib core/sudo.sh
    mock_reply sudo 0
    # shellcheck disable=SC2016 # expanded by the inner bash
    bash -c 'source "$MP_LIB/core/sudo.sh"; lock_acquire; sudo_start --interval 3; echo "$__SUDO_REFRESH_PID" > pid
        sleep 0.2; kill -9 $$' || true

    kill -0 "$(< pid)"
    lock_acquire
    kill "$(< pid)"
}

test_wrong_options_are_logged() {
    use_lib core/sudo.sh
    run_cmd sudo_start --interval
    assert_status 2
    run_cmd sudo_start --every 5
    assert_status 2
    assert_eq "[ERR ] sudo_start: expected --interval <seconds>" "$RUN_STDERR"
}

test_root_is_refused() {
    use_lib core/sudo.sh
    mock_reply id 0 --stdout $'0\n'
    run_cmd sudo_refuse_root
    assert_status 1
    assert_contains "$RUN_STDERR" "do not run mp as root"

    mock_reply id 0 --stdout $'1000\n'
    run_cmd sudo_refuse_root
    assert_status 0
}

run_tests
