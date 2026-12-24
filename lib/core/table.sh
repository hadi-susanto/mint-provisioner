#!/usr/bin/env bash
#
# Aligned tables on stdout, built from tab-separated rows.

if [[ -n "${__MP_CORE_TABLE_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_TABLE_LOADED=1

# shellcheck source=lib/core/color.sh
source "$MP_LIB/core/color.sh"

##
# table_render <rows_name>
#
# Prints rows of tab-separated cells as a table. The first row is the header, bold when stdout takes colors. Columns are
# as wide as their longest cell, counted in characters of the current locale, and separated by two spaces; the last
# column is not padded. Empty cells keep their column. Nothing is truncated.
#
# Parameters:
#   rows_name    Indexed array of rows.
#
# Output:
#   Prints one line per row; nothing when there are no rows.
#
table_render() {
    local -n rows_ref="$1"

    local -a table_cells
    local -a _widths=()
    local _row
    local _column
    local _line
    local _padding
    local _start
    local _reset
    local _is_header=1

    for _row in "${rows_ref[@]}"; do
        __table_split table_cells "$_row"

        for _column in "${!table_cells[@]}"; do
            if (( ${#table_cells[_column]} > ${_widths[_column]:-0} )); then
                _widths[_column]=${#table_cells[_column]}
            fi
        done
    done

    _start="$(color_code 1 bold)" || _start=""
    _reset="$(color_code 1 reset)" || _reset=""

    for _row in "${rows_ref[@]}"; do
        __table_split table_cells "$_row"
        _line=""

        for _column in "${!table_cells[@]}"; do
            _line+="${table_cells[_column]}"

            # printf's own field width counts bytes, so the padding is added separately.
            if (( _column < ${#table_cells[@]} - 1 )); then
                printf -v _padding '%*s' \
                    $(( ${_widths[_column]:-0} - ${#table_cells[_column]} + 2 )) ''
                _line+="$_padding"
            fi
        done

        if (( _is_header )); then
            printf '%s%s%s\n' "$_start" "$_line" "$_reset"
            _is_header=0
            continue
        fi

        printf '%s\n' "$_line"
    done
}

# Splits a row at every tab into the array named by $1. `IFS=$'\t' read` would merge consecutive tabs.
# shellcheck disable=SC2034 # cells_ref fills the caller's array
__table_split() {
    local -n cells_ref="$1"
    local _rest="$2"

    cells_ref=()

    while [[ "$_rest" == *$'\t'* ]]; do
        cells_ref+=("${_rest%%$'\t'*}")
        _rest="${_rest#*$'\t'}"
    done

    cells_ref+=("$_rest")
}
