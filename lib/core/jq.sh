#!/usr/bin/env bash
#
# Running jq: the check that it is installed, and reading its output into an array. The longer programs are in lib/jq/;
# a caller that needs plain text or JSON runs jq itself.

if [[ -n "${__MP_CORE_JQ_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_JQ_LOADED=1

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"

##
# jq_require <what> [--id <id>]
#
# Checks that jq is installed. Call it before the first jq of an operation, so a missing jq is never reported as a
# broken file.
#
# Parameters:
#   what    What jq is needed for, such as "questions.json" or "--json"; ends the error message.
#   --id    Module ID to start the error message with.
#
# Returns:
#   1 when jq is missing (logged).
#   2 when an option is unknown or has no value.
#
jq_require() {
    local jq_what="$1"
    shift

    local jq_prefix=""

    while (( $# > 0 )); do
        if [[ "$1" != "--id" || $# -lt 2 ]]; then
            log_error "jq_require: unknown option or missing value: $1"

            return 2
        fi

        jq_prefix="[$2] "
        shift 2
    done

    if ! command -v jq >/dev/null 2>&1; then
        log_error "${jq_prefix}jq is not installed; it is needed for $jq_what"

        return 1
    fi
}

##
# jq_records <result_name> <arg>...
#
# Runs `jq -j <arg>...` with a program that ends every record with "\u0000", and stores the records in an array. Records
# may be empty and hold newlines. The errors of jq go to stderr; redirect the call to hide them.
#
# Parameters:
#   result_name    Indexed array to fill, reset first. It stays empty when jq fails, also after printing some records.
#   arg            Arguments for jq: options, the program and the files.
#
# Returns:
#   The status of jq when it fails.
#
# shellcheck disable=SC2034 # jq_records_ref fills the caller's array
jq_records() {
    local -n jq_records_ref="$1"
    shift

    local jq_status=0

    mapfile -d '' -t jq_records_ref < <(jq -j "$@")
    wait "$!" || jq_status=$?

    if (( jq_status != 0 )); then
        jq_records_ref=()
    fi

    return "$jq_status"
}
