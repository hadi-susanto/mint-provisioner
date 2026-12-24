#!/usr/bin/env bash
#
# Keeps a second mp from changing the system at the same time (D14). The lock is a flock on mp.lock in the state
# directory. It ends with the process, so a crash needs no cleanup, and the file stays.

if [[ -n "${__MP_CORE_LOCK_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_LOCK_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/paths.sh
source "$MP_LIB/core/paths.sh"

# File descriptor that holds the lock, or empty.
declare -g __LOCK_FD=""

##
# lock_acquire
#
# Takes the lock without waiting and holds it until the process ends. Creates the state directory.
#
# Returns:
#   1 when another run holds the lock, or it cannot be taken. Both are logged.
#
lock_acquire() {
    local dir
    local file
    local holder=""
    local status=0

    dir="$(mp_state_dir)" || return $?
    file="$dir/mp.lock"

    # <> does not truncate, so a refused attempt keeps the PID of the holder.
    if ! mkdir -p -- "$dir" || ! { exec {__LOCK_FD}<>"$file"; } 2>/dev/null; then
        __LOCK_FD=""
        log_error "cannot open the lock file $file"

        return 1
    fi

    flock -n "$__LOCK_FD" || status=$?

    if (( status == 0 )); then
        # Emptied first, or digits of a longer PID would remain.
        if : > "$file" && printf '%s\n' "$$" >&"$__LOCK_FD"; then
            return 0
        fi

        log_error "cannot write the lock file $file"
    elif (( status == 1 )); then
        # The holder may not have written its PID yet.
        read -r holder <&"$__LOCK_FD" || true
        log_error "another mp run is in progress${holder:+ (PID $holder)}"
    else
        log_error "cannot lock $file: flock failed with status $status"
    fi

    lock_release_child

    return 1
}

##
# lock_release_child
#
# Closes the lock's file descriptor. Call it in a child process before that starts a program: children inherit the
# descriptor, and one that keeps running would keep the lock. The lock of the parent is not affected. Does nothing when
# no lock is held.
#
lock_release_child() {
    if [[ -n "$__LOCK_FD" ]]; then
        exec {__LOCK_FD}>&-
        __LOCK_FD=""
    fi
}
