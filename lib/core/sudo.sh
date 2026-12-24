#!/usr/bin/env bash
#
# Holds sudo for a run: asks for the password at most once and keeps it from expiring (D18).

if [[ -n "${__MP_CORE_SUDO_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_SUDO_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/lock.sh
source "$MP_LIB/core/lock.sh"

# Process ID of the background refresh, or empty.
declare -g __SUDO_REFRESH_PID=""

##
# sudo_refuse_root
#
# Returns:
#   1 when mp runs as root (logged).
#
sudo_refuse_root() {
    # Not EUID, which tests cannot set.
    if [[ "$(id -u)" == "0" ]]; then
        log_error "do not run mp as root or with sudo; it calls sudo itself when needed"

        return 1
    fi
}

##
# sudo_start [--interval <seconds>]
#
# Gets sudo, asking for the password when needed, and refreshes it in the background. Call sudo_stop from the EXIT trap
# of the command.
#
# Parameters:
#   --interval    Seconds between two refreshes, 60 by default; for tests.
#
# Returns:
#   1 when sudo is refused (logged), 2 when an option is unknown or has no value.
#
sudo_start() {
    local interval=60

    while (( $# > 0 )); do
        if [[ "$1" != "--interval" || $# -lt 2 ]]; then
            log_error "sudo_start: expected --interval <seconds>"

            return 2
        fi

        interval="$2"
        shift 2
    done

    # sudo -v asks for a password even when no command needs one, unless all sudoers entries are NOPASSWD (D80).
    if ! sudo -n true 2>/dev/null && ! sudo -v; then
        log_error "sudo is needed to change the system, and was refused"

        return 1
    fi

    # An inherited stdout would keep a pipe such as `mp install | tee log` open.
    __sudo_refresh "$interval" </dev/null >/dev/null 2>&1 &
    __SUDO_REFRESH_PID=$!
}

##
# sudo_stop
#
# Ends the refresh. Never fails, and does nothing when none is running, so it can be called from an EXIT trap.
#
sudo_stop() {
    if [[ -n "$__SUDO_REFRESH_PID" ]]; then
        kill "$__SUDO_REFRESH_PID" 2>/dev/null || true
        wait "$__SUDO_REFRESH_PID" 2>/dev/null || true
        __SUDO_REFRESH_PID=""
    fi
}

# Refreshes sudo until it is refused or the command is gone. Runs in the background.
__sudo_refresh() {
    local interval="$1"

    local sleep_pid=""

    lock_release_child

    # Bash runs a trap only between commands, so it waits for a sleep in the background instead of running it directly.
    trap 'kill "$sleep_pid" || true; exit 0' TERM

    while true; do
        sleep "$interval" &
        sleep_pid=$!
        wait "$sleep_pid"

        # $$ is the command, also in this subshell.
        kill -0 "$$" || return 0
        sudo -n -v || return 0
    done
}
