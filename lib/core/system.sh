#!/usr/bin/env bash
#
# System files: every path under /etc, /usr, /opt or /var that mp reads or writes itself goes through this library, so
# tests can redirect it with MP_SYSTEM_ROOT (D13). Callers pass and record real paths; only this library adds the
# prefix.

if [[ -n "${__MP_CORE_SYSTEM_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_SYSTEM_LOADED=1

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"

##
# mp_system_path <path>
#
# Parameters:
#   path    Absolute path on the user's system, such as /etc/apt/keyrings/mp-vscode.gpg.
#
# Output:
#   Prints the path to use, prefixed with MP_SYSTEM_ROOT (empty for users).
#
# Returns:
#   1 when the path is not absolute.
#
mp_system_path() {
    local system_path="$1"

    if [[ "$system_path" != /* ]]; then
        log_error "system path must be absolute: $system_path"

        return 1
    fi

    printf '%s\n' "${MP_SYSTEM_ROOT:-}$system_path"
}

##
# system_write <source> <path>
#
# Copies a file to a system path with sudo, readable by everyone (mode 644). Creates missing folders and replaces an
# existing file.
#
# Parameters:
#   source    File to copy.
#   path      Absolute system path.
#
# Returns:
#   1 when the path is not absolute or the copy failed.
#
system_write() {
    local system_source="$1"
    local system_path="$2"

    local system_target

    system_target="$(mp_system_path "$system_path")" || return $?

    if ! sudo install -D -m 644 -- "$system_source" "$system_target"; then
        log_error "cannot write $system_path"

        return 1
    fi
}

##
# system_remove <path>
#
# Deletes a system file with sudo. A file that does not exist is not an error.
#
# Parameters:
#   path    Absolute system path.
#
# Returns:
#   1 when the path is not absolute or the file cannot be deleted.
#
system_remove() {
    local system_path="$1"

    local system_target

    system_target="$(mp_system_path "$system_path")" || return $?

    if ! sudo rm -f -- "${system_target:?}"; then
        log_error "cannot delete $system_path"

        return 1
    fi
}
