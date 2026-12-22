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
    local -n table_rows_ref="$1"

    local -a table_cells
    local -a table_widths=()
    local table_row
    local table_column
    local table_line
    local table_padding
    local table_start
    local table_reset
    local table_is_header=1

    for table_row in "${table_rows_ref[@]}"; do
        __table_split table_cells "$table_row"

        for table_column in "${!table_cells[@]}"; do
            if (( ${#table_cells[table_column]} > ${table_widths[table_column]:-0} )); then
                table_widths[table_column]=${#table_cells[table_column]}
            fi
        done
    done

    table_start="$(color_code 1 bold)" || table_start=""
    table_reset="$(color_code 1 reset)" || table_reset=""

    for table_row in "${table_rows_ref[@]}"; do
        __table_split table_cells "$table_row"
        table_line=""

        for table_column in "${!table_cells[@]}"; do
            table_line+="${table_cells[table_column]}"

            # printf's own field width counts bytes, so the padding is added separately.
            if (( table_column < ${#table_cells[@]} - 1 )); then
                printf -v table_padding '%*s' \
                    $(( ${table_widths[table_column]:-0} - ${#table_cells[table_column]} + 2 )) ''
                table_line+="$table_padding"
            fi
        done

        if (( table_is_header )); then
            printf '%s%s%s\n' "$table_start" "$table_line" "$table_reset"
            table_is_header=0
            continue
        fi

        printf '%s\n' "$table_line"
    done
}

# Splits a row at every tab into the array named by $1. `IFS=$'\t' read` would merge consecutive tabs.
# shellcheck disable=SC2034 # table_split_ref fills the caller's array
__table_split() {
    local -n table_split_ref="$1"
    local table_rest="$2"

    table_split_ref=()

    while [[ "$table_rest" == *$'\t'* ]]; do
        table_split_ref+=("${table_rest%%$'\t'*}")
        table_rest="${table_rest#*$'\t'}"
    done

    table_split_ref+=("$table_rest")
}
