#!/usr/bin/env bash
#
# The KEY=value parser for every configuration file of mp: categories, modules and registry entries. Files are read as
# data in pure Bash (D3), never sourced, against an allowlist of keys. Answers are JSON instead (D55).

if [[ -n "${__MP_CORE_CONF_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_CONF_LOADED=1

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"

##
# conf_read <file> <result_name> <allowed_name> <repeatable_name>
#
# Parses a KEY=value file into an associative array. Lines are blank (only spaces and tabs), comments ("#" in the
# first column), or KEY=value, KEY="value" or KEY='value' starting in the first column with nothing around "=" (D48).
# KEY matches ^[A-Z][A-Z0-9_]*$. An unquoted value holds no whitespace and no quote; a quoted value ends the line with
# its quote and does not contain it. No value is empty (D47). There is no escape processing and no expansion.
#
# Every error in the file is logged as "file:line: message" before returning (D6). A file with a carriage return, or
# a missing or unreadable file, is one error.
#
# Parameters:
#   file               Path of the file, shown as given in errors.
#   result_name        Associative array to fill, reset first. A repeatable key's values are joined with newlines,
#                      in file order (D4). Keys absent from the file are absent from it.
#   allowed_name       Indexed array of the allowed keys.
#   repeatable_name    Indexed array of the allowed keys that may repeat.
#
# Returns:
#   1 when the file cannot be read or holds any error; the result must not be used then.
#
# shellcheck disable=SC2034 # conf_result_ref fills the caller's array
conf_read() {
    local conf_file="$1"
    local -n conf_result_ref="$2"
    local -n conf_allowed_ref="$3"
    local -n conf_repeatable_ref="$4"

    local LC_ALL=C
    local -A conf_allowed_set=()
    local -A conf_repeatable_set=()
    local -A conf_first_line=()
    local conf_line
    local conf_line_no=0
    local conf_key
    local conf_value
    local conf_message
    local conf_failed=0

    conf_result_ref=()

    if [[ ! -f "$conf_file" || ! -r "$conf_file" ]]; then
        log_error "$conf_file: cannot read"

        return 1
    fi

    for conf_key in "${conf_allowed_ref[@]}"; do
        conf_allowed_set[$conf_key]=1
    done

    for conf_key in "${conf_repeatable_ref[@]}"; do
        conf_repeatable_set[$conf_key]=1
    done

    while IFS= read -r conf_line || [[ -n "$conf_line" ]]; do
        conf_line_no=$(( conf_line_no + 1 ))

        if [[ "$conf_line" == *$'\r'* ]]; then
            log_error "$conf_file: CRLF line endings are not allowed"
            conf_result_ref=()

            return 1
        fi

        if [[ "$conf_line" =~ ^[[:blank:]]*$ || "$conf_line" == "#"* ]]; then
            continue
        fi

        if [[ ! "$conf_line" =~ ^([A-Z][A-Z0-9_]*)=(.*)$ ]]; then
            log_error "$conf_file:$conf_line_no: $(__conf_line_problem "$conf_line")"
            conf_failed=1
            continue
        fi

        conf_key="${BASH_REMATCH[1]}"

        if [[ -z "${conf_allowed_set[$conf_key]:-}" ]]; then
            log_error "$conf_file:$conf_line_no: unknown key $conf_key (allowed: $(__conf_join "${conf_allowed_ref[@]}"))"
            conf_failed=1
            continue
        fi

        if ! __conf_value "${BASH_REMATCH[2]}" conf_value conf_message; then
            log_error "$conf_file:$conf_line_no: $conf_key: $conf_message"
            conf_failed=1
            continue
        fi

        if [[ -n "${conf_first_line[$conf_key]:-}" && -z "${conf_repeatable_set[$conf_key]:-}" ]]; then
            log_error "$conf_file:$conf_line_no: duplicate key $conf_key (first set on line ${conf_first_line[$conf_key]})"
            conf_failed=1
            continue
        fi

        if [[ -n "${conf_first_line[$conf_key]:-}" ]]; then
            conf_result_ref["$conf_key"]+=$'\n'"$conf_value"
            continue
        fi

        conf_first_line[$conf_key]="$conf_line_no"
        conf_result_ref["$conf_key"]="$conf_value"
    done < "$conf_file"

    if (( conf_failed )); then
        conf_result_ref=()

        return 1
    fi
}

##
# __conf_value <raw> <value_name> <message_name>
#
# Checks the text after "=" and stores the value, without its quotes, in value_name.
#
# Returns:
#   1 when the value is invalid; message_name then holds the reason.
#
# shellcheck disable=SC2034 # conf_value_ref and conf_message_ref fill the caller's variables
__conf_value() {
    local conf_raw="$1"
    local -n conf_value_ref="$2"
    local -n conf_message_ref="$3"

    local conf_quote
    local conf_inner

    conf_value_ref=""
    conf_message_ref=""

    if [[ -z "$conf_raw" ]]; then
        conf_message_ref="empty value; leave the key out instead"

        return 1
    fi

    if [[ "$conf_raw" =~ ^[[:blank:]] ]]; then
        conf_message_ref="no whitespace is allowed around '='"

        return 1
    fi

    conf_quote="${conf_raw:0:1}"

    if [[ "$conf_quote" != '"' && "$conf_quote" != "'" ]]; then
        if [[ "$conf_raw" =~ [[:blank:]]# ]]; then
            conf_message_ref="inline comments are not allowed"

            return 1
        fi

        if [[ "$conf_raw" =~ [[:space:]] ]]; then
            conf_message_ref="unquoted value contains whitespace; quote it"

            return 1
        fi

        if [[ "$conf_raw" == *[\"\']* ]]; then
            conf_message_ref="unquoted value contains a quote"

            return 1
        fi

        conf_value_ref="$conf_raw"

        return 0
    fi

    if (( ${#conf_raw} < 2 )) || [[ "${conf_raw: -1}" != "$conf_quote" ]]; then
        if [[ "${conf_raw:1}" == *"$conf_quote"*[[:blank:]]#* ]]; then
            conf_message_ref="inline comments are not allowed"
        else
            conf_message_ref="quoted value must end the line with its closing $conf_quote"
        fi

        return 1
    fi

    conf_inner="${conf_raw:1:${#conf_raw}-2}"

    if [[ -z "$conf_inner" ]]; then
        conf_message_ref="empty value; leave the key out instead"

        return 1
    fi

    if [[ "$conf_inner" == *"$conf_quote"* ]]; then
        conf_message_ref="quoted value contains its own quote $conf_quote"

        return 1
    fi

    conf_value_ref="$conf_inner"
}

# Prints why a line is neither blank, a comment nor KEY=value.
__conf_line_problem() {
    local conf_line="$1"

    if [[ "$conf_line" =~ ^[[:blank:]] ]]; then
        printf 'keys and comments must start in the first column'

        return 0
    fi

    if [[ "$conf_line" =~ ^[A-Z][A-Z0-9_]*[[:blank:]]+= ]]; then
        printf "no whitespace is allowed around '='"

        return 0
    fi

    printf 'expected KEY=value with KEY matching ^[A-Z][A-Z0-9_]*$'
}

# Prints the arguments joined with ", ".
__conf_join() {
    local conf_text=""

    if (( $# > 0 )); then
        printf -v conf_text '%s, ' "$@"
    fi

    printf '%s' "${conf_text%, }"
}
