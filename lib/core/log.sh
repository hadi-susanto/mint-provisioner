#!/usr/bin/env bash
#
# Logging to stderr with six-character prefixes; only the prefix is colored (D8). The prefixes are [ERR ], [WARN],
# [INFO] and [ OK ], so every log line has the same width.

if [[ -n "${__MP_CORE_LOG_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_LOG_LOADED=1

# shellcheck source=lib/core/color.sh
source "$MP_LIB/core/color.sh"

##
# log_error <message>...
#
# Writes an error to stderr with the [ERR ] prefix. Messages about one module start with "[<id>]".
#
# Parameters:
#   message    Words joined with spaces.
#
log_error() {
    __log_write red "[ERR ]" "$@"
}

##
# log_warn <message>...
#
# Writes a warning to stderr with the [WARN] prefix: something is wrong, and the command continues.
#
# Parameters:
#   message    Words joined with spaces.
#
log_warn() {
    __log_write yellow "[WARN]" "$@"
}

##
# log_info <message>...
#
# Writes progress information to stderr with the [INFO] prefix.
#
# Parameters:
#   message    Words joined with spaces.
#
log_info() {
    __log_write blue "[INFO]" "$@"
}

##
# log_success <message>...
#
# Writes the success of a step to stderr with the [ OK ] prefix.
#
# Parameters:
#   message    Words joined with spaces.
#
log_success() {
    __log_write green "[ OK ]" "$@"
}

# Prints "<colored prefix> <message>" to stderr. Never fails, so a log call cannot trip `set -e` in the caller.
__log_write() {
    local color="$1"
    local prefix="$2"
    shift 2

    local start=""
    local reset=""

    start="$(color_code 2 "$color")" || start=""
    reset="$(color_code 2 reset)" || reset=""

    printf '%s%s%s %s\n' "$start" "$prefix" "$reset" "$*" >&2 || true

    return 0
}
