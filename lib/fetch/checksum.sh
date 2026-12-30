#!/usr/bin/env bash
#
# SHA256 checksums of downloaded files (D28).

if [[ -n "${__MP_FETCH_CHECKSUM_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_FETCH_CHECKSUM_LOADED=1

##
# checksum_from_sums <sums_text> <asset_name> <result_name>
#
# Finds the checksum of a file in a list such as SHA256SUMS, with one "<checksum>  <name>" per line. A name may start
# with "*" or with a folder. A text that is only one checksum belongs to the file: many projects publish one such file
# for each asset.
#
# Parameters:
#   sums_text      Content of the list.
#   asset_name     File name to look for.
#   result_name    Variable to fill with the checksum in lowercase; empty when there is none.
#
# Returns:
#   1 when the list does not have the file.
#
# shellcheck disable=SC2034 # sum_ref fills the caller's variable
checksum_from_sums() {
    local _text="$1"
    local _asset="$2"
    local -n sum_ref="$3"

    local LC_ALL=C
    local _line
    local _name

    sum_ref=""

    if [[ "$_text" =~ ^[[:space:]]*([0-9A-Fa-f]{64})[[:space:]]*$ ]]; then
        sum_ref="${BASH_REMATCH[1],,}"

        return 0
    fi

    while IFS= read -r _line; do
        if [[ ! "${_line%$'\r'}" =~ ^([0-9A-Fa-f]{64})[[:blank:]]+(.+)$ ]]; then
            continue
        fi

        _name="${BASH_REMATCH[2]#"*"}"

        if [[ "${_name##*/}" == "$_asset" ]]; then
            sum_ref="${BASH_REMATCH[1],,}"

            return 0
        fi
    done <<< "$_text"

    return 1
}
