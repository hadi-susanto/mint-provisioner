#!/usr/bin/env bash
#
# Checksums of downloaded files (D28): SHA256, and SHA512 for projects that publish nothing better (D140).

if [[ -n "${__MP_FETCH_CHECKSUM_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_FETCH_CHECKSUM_LOADED=1

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"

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

##
# checksum_verify <file> <checksum>
#
# Checks a downloaded file. One with another checksum is deleted, so that the next run does not resume it.
#
# Parameters:
#   file        File to check.
#   checksum    Expected checksum in lowercase. Its length tells the algorithm: 128 digits are SHA512, else SHA256.
#
# Returns:
#   1 when the checksum differs, or the file cannot be read (logged).
#
checksum_verify() {
    local file="$1"
    local expected="$2"

    local program=sha256sum
    local actual

    if (( ${#expected} == 128 )); then
        program=sha512sum
    fi

    if ! actual="$("$program" < "$file")"; then
        log_error "cannot read $file"

        return 1
    fi

    actual="${actual%% *}"

    if [[ "$actual" != "$expected" ]]; then
        log_error "${file##*/} has the checksum $actual instead of $expected, so it is deleted"
        rm -f -- "$file" "$file.aria2" || log_warn "cannot delete $file"

        return 1
    fi
}
