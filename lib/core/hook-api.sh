#!/usr/bin/env bash
#
# Functions for module hooks. A hook sources this library itself: source "$MP_LIB/core/hook-api.sh".

if [[ -n "${__MP_CORE_HOOK_API_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_HOOK_API_LOADED=1

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"

# File descriptor a hook uses to send variables back to mp. It is a pipe that mp opens before starting the hook:
# 0, 1 and 2 are stdin, stdout and stderr, and 3 is the first free number. Only mp_set writes to it, so normal hook
# output never mixes with variables. sudo closes it, so call mp_set in the hook itself, not inside `sudo bash -c`.
#
# Bash needs a literal number to open a descriptor, so hooks.sh has to write `3>&1`. Change both together.
readonly MP_VARS_FD=3

##
# mp_set <NAME> <value>
#
# Gives a variable to the later hooks of the same module, which get it as HOOK_<NAME> (D57). The last value of a name
# wins. It is not logged or recorded, and is gone when mp ends.
#
# Parameters:
#   NAME     Uppercase letters, digits and _, starting with a letter.
#   value    Any text, also empty or with newlines.
#
# Returns:
#   1 when the name is not valid, or no later hook can get the variable (logged).
#
mp_set() {
    local name="$1"
    local value="$2"

    local LC_ALL=C

    if [[ ! "$name" =~ ^[A-Z][A-Z0-9_]*$ ]]; then
        log_error "mp_set: not a valid name: $name"

        return 1
    fi

    if ! { : >&"$MP_VARS_FD"; } 2>/dev/null; then
        log_error "mp_set $name: works only in the install and remove hooks that mp runs"

        return 1
    fi

    printf '%s=%s\0' "$name" "$value" >&"$MP_VARS_FD"
}
