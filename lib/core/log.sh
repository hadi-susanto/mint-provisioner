#!/usr/bin/env bash
#
# Logging to stderr with six-character prefixes; only the prefix is colored (D8). The prefixes are [ERR ], and later
# [INFO], [WARN] and [ OK ], so every log line has the same width.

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

# Prints "<colored prefix> <message>" to stderr. Never fails, so a log call cannot trip `set -e` in the caller.
__log_write() {
    local log_color="$1"
    local log_prefix="$2"
    shift 2

    local log_start=""
    local log_reset=""

    log_start="$(color_code 2 "$log_color")" || log_start=""
    log_reset="$(color_code 2 reset)" || log_reset=""

    printf '%s%s%s %s\n' "$log_start" "$log_prefix" "$log_reset" "$*" >&2 || true

    return 0
}
