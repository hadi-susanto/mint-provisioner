#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

test_columns_are_aligned_and_the_last_is_not_padded() {
    use_lib core/table.sh
    local -a rows=($'ID\tNAME\tCATEGORY' $'apache-maven\tApache Maven\tdev' $'htop\thtop\ttui')

    run_cmd table_render rows

    assert_status 0
    assert_eq $'ID            NAME          CATEGORY\napache-maven  Apache Maven  dev\nhtop          htop          tui' \
        "$RUN_STDOUT"
}

test_empty_cells_keep_their_column() {
    use_lib core/table.sh
    local -a rows=($'A\tB\tC' $'1\t\t3')

    run_cmd table_render rows

    assert_eq $'A  B  C\n1     3' "$RUN_STDOUT"
}

test_cells_are_padded_by_characters_not_bytes() {
    use_lib core/table.sh
    export LC_ALL=C.UTF-8
    local -a rows=($'NAME\tX' $'héllo\t1' $'hello\t2')

    run_cmd table_render rows

    assert_eq $'NAME   X\nhéllo  1\nhello  2' "$RUN_STDOUT"
}

test_no_rows_print_nothing() {
    use_lib core/table.sh
    local -a rows=()

    run_cmd table_render rows

    assert_status 0
    assert_eq "" "$RUN_STDOUT"
}

# shellcheck disable=SC2034 # rows is read through table_render's nameref
test_header_is_bold_only_when_stdout_takes_colors() {
    use_lib core/table.sh
    local -a rows=($'ID\tNAME' $'a\tb')

    run_cmd table_render rows

    assert_not_contains "$RUN_STDOUT" $'\e['

    FORCE_COLOR=1 run_cmd table_render rows

    assert_eq $'\e[1mID  NAME\e[0m\na   b' "$RUN_STDOUT"
}

run_tests
