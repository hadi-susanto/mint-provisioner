#!/usr/bin/env bash
#
# Terminal colors. Decides per file descriptor whether output is colored, following NO_COLOR and FORCE_COLOR (D8).

if [[ -n "${__MP_CORE_COLOR_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_COLOR_LOADED=1

declare -grA __MP_COLOR_CODES=(
    [red]=$'\e[31m'
    [green]=$'\e[32m'
    [yellow]=$'\e[33m'
    [blue]=$'\e[34m'
    [bold]=$'\e[1m'
    [reset]=$'\e[0m'
)

##
# color_enabled <fd>
#
# Decides whether output written to a file descriptor should be colored. A non-empty NO_COLOR disables colors.
# Otherwise a FORCE_COLOR that is non-empty and not 0 enables them. Otherwise the descriptor's terminal state decides.
#
# Parameters:
#   fd    File descriptor number, such as 1 or 2.
#
# Returns:
#   1 when output on the descriptor should not be colored.
#
color_enabled() {
    local fd="$1"

    if [[ -n "${NO_COLOR:-}" ]]; then
        return 1
    fi

    if [[ -n "${FORCE_COLOR:-}" && "$FORCE_COLOR" != "0" ]]; then
        return 0
    fi

    [[ -t "$fd" ]]
}

##
# color_code <fd> <name>
#
# Prints the escape sequence of a color, or nothing when output on the descriptor should not be colored.
#
# Parameters:
#   fd      File descriptor the colored text is written to.
#   name    One of red, green, yellow, blue, bold, reset.
#
# Output:
#   Prints the escape sequence without a trailing newline.
#
# Returns:
#   1 when the name is unknown.
#
color_code() {
    local fd="$1"
    local name="$2"

    if [[ -z "${__MP_COLOR_CODES[$name]+set}" ]]; then
        return 1
    fi

    if color_enabled "$fd"; then
        printf '%s' "${__MP_COLOR_CODES[$name]}"
    fi

    return 0
}
