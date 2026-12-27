#!/usr/bin/env bash
#
# The summary of a run: one result per module, printed as a table at the end.

if [[ -n "${__MP_CORE_REPORT_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_REPORT_LOADED=1

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/table.sh
source "$MP_LIB/core/table.sh"

# Table rows of the results so far.
declare -ga __REPORT_ROWS=()

# 1 when a result is FAILED.
declare -g __REPORT_FAILED=0

##
# report_add <id> <status> [--message <text>]
#
# Adds the result of a module. The table keeps the order of the calls.
#
# Parameters:
#   id           Module ID.
#   status       OK, SKIPPED or FAILED.
#   --message    Text for the last column, such as the version or the step that failed.
#
# Returns:
#   2 when the status or an option is unknown (logged).
#
report_add() {
    local module_id="$1"
    local status="$2"
    shift 2

    local message=""

    if [[ "$status" != @(OK|SKIPPED|FAILED) ]]; then
        log_error "report_add: unknown status $status"

        return 2
    fi

    while (( $# > 0 )); do
        if [[ "$1" != "--message" || $# -lt 2 ]]; then
            log_error "report_add: expected --message <text>"

            return 2
        fi

        message="$2"
        shift 2
    done

    if [[ "$status" == "FAILED" ]]; then
        __REPORT_FAILED=1
    fi

    # A tab would shift the columns.
    __REPORT_ROWS+=("$module_id"$'\t'"$status"$'\t'"${message//[[:cntrl:]]/ }")
}

##
# report_print
#
# Output:
#   Prints a table with a header; nothing without results.
#
# Returns:
#   1 when a result is FAILED.
#
report_print() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a rows=($'ID\tRESULT\tDETAIL' "${__REPORT_ROWS[@]}")

    if (( ${#__REPORT_ROWS[@]} > 0 )); then
        table_render rows
    fi

    return "$__REPORT_FAILED"
}
