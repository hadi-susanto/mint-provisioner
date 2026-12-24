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
# shellcheck disable=SC2034 # result_ref fills the caller's array
conf_read() {
    local _file="$1"
    local -n result_ref="$2"
    local -n allowed_ref="$3"
    local -n repeatable_ref="$4"

    local LC_ALL=C
    local -A _allowed_set=()
    local -A _repeatable_set=()
    local -A _first_line=()
    local _line
    local _line_no=0
    local _key
    local conf_value
    local conf_message
    local _failed=0

    result_ref=()

    if [[ ! -f "$_file" || ! -r "$_file" ]]; then
        log_error "$_file: cannot read"

        return 1
    fi

    for _key in "${allowed_ref[@]}"; do
        _allowed_set[$_key]=1
    done

    for _key in "${repeatable_ref[@]}"; do
        _repeatable_set[$_key]=1
    done

    while IFS= read -r _line || [[ -n "$_line" ]]; do
        _line_no=$(( _line_no + 1 ))

        if [[ "$_line" == *$'\r'* ]]; then
            log_error "$_file: CRLF line endings are not allowed"
            result_ref=()

            return 1
        fi

        if [[ "$_line" =~ ^[[:blank:]]*$ || "$_line" == "#"* ]]; then
            continue
        fi

        if [[ ! "$_line" =~ ^([A-Z][A-Z0-9_]*)=(.*)$ ]]; then
            log_error "$_file:$_line_no: $(__conf_line_problem "$_line")"
            _failed=1
            continue
        fi

        _key="${BASH_REMATCH[1]}"

        if [[ -z "${_allowed_set[$_key]:-}" ]]; then
            log_error "$_file:$_line_no: unknown key $_key (allowed: $(__conf_join "${allowed_ref[@]}"))"
            _failed=1
            continue
        fi

        if ! __conf_value "${BASH_REMATCH[2]}" conf_value conf_message; then
            log_error "$_file:$_line_no: $_key: $conf_message"
            _failed=1
            continue
        fi

        if [[ -n "${_first_line[$_key]:-}" && -z "${_repeatable_set[$_key]:-}" ]]; then
            log_error "$_file:$_line_no: duplicate key $_key (first set on line ${_first_line[$_key]})"
            _failed=1
            continue
        fi

        if [[ -n "${_first_line[$_key]:-}" ]]; then
            result_ref["$_key"]+=$'\n'"$conf_value"
            continue
        fi

        _first_line[$_key]="$_line_no"
        result_ref["$_key"]="$conf_value"
    done < "$_file"

    if (( _failed )); then
        result_ref=()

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
# shellcheck disable=SC2034 # value_ref and message_ref fill the caller's variables
__conf_value() {
    local _raw="$1"
    local -n value_ref="$2"
    local -n message_ref="$3"

    local _quote
    local _inner

    value_ref=""
    message_ref=""

    if [[ -z "$_raw" ]]; then
        message_ref="empty value; leave the key out instead"

        return 1
    fi

    if [[ "$_raw" =~ ^[[:blank:]] ]]; then
        message_ref="no whitespace is allowed around '='"

        return 1
    fi

    _quote="${_raw:0:1}"

    if [[ "$_quote" != '"' && "$_quote" != "'" ]]; then
        if [[ "$_raw" =~ [[:blank:]]# ]]; then
            message_ref="inline comments are not allowed"

            return 1
        fi

        if [[ "$_raw" =~ [[:space:]] ]]; then
            message_ref="unquoted value contains whitespace; quote it"

            return 1
        fi

        if [[ "$_raw" == *[\"\']* ]]; then
            message_ref="unquoted value contains a quote"

            return 1
        fi

        value_ref="$_raw"

        return 0
    fi

    if (( ${#_raw} < 2 )) || [[ "${_raw: -1}" != "$_quote" ]]; then
        if [[ "${_raw:1}" == *"$_quote"*[[:blank:]]#* ]]; then
            message_ref="inline comments are not allowed"
        else
            message_ref="quoted value must end the line with its closing $_quote"
        fi

        return 1
    fi

    _inner="${_raw:1:${#_raw}-2}"

    if [[ -z "$_inner" ]]; then
        message_ref="empty value; leave the key out instead"

        return 1
    fi

    if [[ "$_inner" == *"$_quote"* ]]; then
        message_ref="quoted value contains its own quote $_quote"

        return 1
    fi

    value_ref="$_inner"
}

# Prints why a line is neither blank, a comment nor KEY=value.
__conf_line_problem() {
    local line="$1"

    if [[ "$line" =~ ^[[:blank:]] ]]; then
        printf 'keys and comments must start in the first column'

        return 0
    fi

    if [[ "$line" =~ ^[A-Z][A-Z0-9_]*[[:blank:]]+= ]]; then
        printf "no whitespace is allowed around '='"

        return 0
    fi

    printf 'expected KEY=value with KEY matching ^[A-Z][A-Z0-9_]*$'
}

# Prints the arguments joined with ", ".
__conf_join() {
    local text=""

    if (( $# > 0 )); then
        printf -v text '%s, ' "$@"
    fi

    printf '%s' "${text%, }"
}
