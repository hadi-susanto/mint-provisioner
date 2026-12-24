#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Waits up to 2 seconds until a command succeeds: __until <command> [arg...]
__until() {
    local polls

    for (( polls = 0; polls < 100; polls++ )); do
        if "$@"; then
            return 0
        fi

        sleep 0.02
    done

    return 1
}

# Takes the lock in its own Bash: __lock [code to run while holding it]
__lock() {
    # shellcheck disable=SC2016 # expanded by the inner bash
    bash -c 'set -euo pipefail; source "$MP_LIB/core/lock.sh"; lock_acquire; echo "pid=$$"; eval "$1"' _ "${1:-:}"
}

# Starts a holder in the background and waits until it has the lock. Sets HOLDER_PID.
__hold() {
    __lock 'exec sleep 30' > holder.out &
    __until grep -q '^pid=' holder.out
    HOLDER_PID="$(sed -n 's/^pid=//p' holder.out)"
}

test_creates_the_directory_and_writes_the_pid() {
    use_lib core/lock.sh
    run_cmd __lock

    assert_status 0
    assert_file "$MP_STATE_DIR/mp.lock" --content "${RUN_STDOUT#pid=}"
}

test_second_run_is_refused_with_the_pid_and_keeps_it() {
    use_lib core/lock.sh
    __hold

    run_cmd __lock
    assert_status 1
    assert_eq "[ERR ] another mp run is in progress (PID $HOLDER_PID)" "$RUN_STDERR"

    run_cmd __lock
    assert_contains "$RUN_STDERR" "(PID $HOLDER_PID)"
    kill "$HOLDER_PID"
}

test_a_holder_without_a_pid_yet() {
    use_lib core/lock.sh
    mkdir -- "$MP_STATE_DIR"
    exec 9<>"$MP_STATE_DIR/mp.lock"
    flock -n 9

    run_cmd __lock
    assert_status 1
    assert_eq "[ERR ] another mp run is in progress" "$RUN_STDERR"
}

test_a_longer_old_pid_leaves_no_digits() {
    use_lib core/lock.sh
    mkdir -- "$MP_STATE_DIR"
    printf '123456789012\n' > "$MP_STATE_DIR/mp.lock"
    run_cmd __lock

    assert_status 0
    assert_file "$MP_STATE_DIR/mp.lock" --content "${RUN_STDOUT#pid=}"
}

test_free_after_exit_and_after_kill() {
    use_lib core/lock.sh
    __lock > /dev/null
    __hold
    kill -9 "$HOLDER_PID"
    wait || true

    run_cmd __lock
    assert_status 0
}

test_a_refused_attempt_can_be_repeated() {
    use_lib core/lock.sh
    __hold
    run_cmd lock_acquire
    assert_status 1
    assert_eq "" "$__LOCK_FD"

    kill -9 "$HOLDER_PID"
    wait || true
    lock_acquire
}

test_children_keep_the_lock_unless_they_release_it() {
    use_lib core/lock.sh
    __lock 'sleep 30 >/dev/null & echo "child=$!"' > keeps.out
    run_cmd __lock
    assert_status 1

    kill "$(sed -n 's/^child=//p' keeps.out)"
    __until __lock > /dev/null 2>&1

    __lock '(lock_release_child; exec sleep 30 >/dev/null) & echo "child=$!"; sleep 0.2' > releases.out
    run_cmd __lock
    assert_status 0
    kill "$(sed -n 's/^child=//p' releases.out)"
}

test_releasing_in_a_child_keeps_the_lock_of_the_parent() {
    use_lib core/lock.sh
    lock_acquire
    (lock_release_child)

    run_cmd __lock
    assert_status 1
}

test_release_without_a_lock_does_nothing() {
    use_lib core/lock.sh
    run_cmd lock_release_child

    assert_status 0
    assert_eq "" "$RUN_STDOUT$RUN_STDERR"
}

test_directory_or_file_that_cannot_be_used() {
    use_lib core/lock.sh
    : > "$MP_STATE_DIR"
    run_cmd lock_acquire
    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] cannot open the lock file $MP_STATE_DIR/mp.lock"

    rm -- "$MP_STATE_DIR"
    mkdir -p -- "$MP_STATE_DIR/mp.lock"
    run_cmd lock_acquire
    assert_status 1
    assert_eq "[ERR ] cannot open the lock file $MP_STATE_DIR/mp.lock" "$RUN_STDERR"
}

test_other_flock_failures_are_not_another_run() {
    use_lib core/lock.sh
    mock_reply flock 66
    run_cmd lock_acquire

    assert_status 1
    assert_eq "[ERR ] cannot lock $MP_STATE_DIR/mp.lock: flock failed with status 66" "$RUN_STDERR"
}

run_tests
