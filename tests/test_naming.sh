#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Checks a function with this body: __check_body <line>...
__check_body() {
    {
        printf 'sample() {\n'
        printf '    %s\n' "$@"
        printf '}\n'
    } > sample.sh

    run_cmd awk -f "$HARNESS_TESTS_DIR/lib/naming.awk" sample.sh
    assert_status 0
}

test_every_local_follows_the_rules() {
    local -a files

    mapfile -d '' -t files < <(find "$HARNESS_REPO_DIR/lib" "$HARNESS_REPO_DIR/cmd" -name '*.sh' -print0 | sort -z)
    files+=("$HARNESS_REPO_DIR/tools/shellcheck-all" "$HARNESS_TESTS_DIR/run.sh")

    run_cmd awk -f "$HARNESS_TESTS_DIR/lib/naming.awk" "${files[@]}"

    assert_status 0
    assert_eq "" "$RUN_STDOUT"
}

# shellcheck disable=SC2016 # Bash code for the sample
test_valid_functions_have_no_problem() {
    __check_body 'local key="$1"' 'local -a rows=()' 'fill "$key" rows' 'read -r key <<< "$key"'
    assert_eq "" "$RUN_STDOUT"

    __check_body 'local module_id="$1"' 'local -n config_ref="$2"' 'local _given_name="$3"' 'local _key' \
        'local -A plan_answers' 'for _key in "${!config_ref[@]}"; do' 'fill "$_key" plan_answers "$2" "$_given_name"' \
        'done' '(( _key > 1 )) || return 1'
    assert_eq "" "$RUN_STDOUT"

    # The name of a function that ends in "read" is not the builtin.
    __check_body 'local -n out_ref="$1"' 'local _line' 'local read_line' '__my_read read_line "$2"' \
        'read -r "$@" -p "$2" _line'
    assert_eq "" "$RUN_STDOUT"
}

# shellcheck disable=SC2016 # Bash code for the sample
test_wrong_names_are_reported() {
    __check_body 'local -n out_ref="$1"' 'local names=(x)' 'out_ref=("${names[@]}")'
    assert_eq "sample.sh: sample: names must start with an underscore, because the function receives a variable name" \
        "$RUN_STDOUT"

    __check_body 'local -n out_ref="$1"' 'local names' 'fill names'
    assert_contains "$RUN_STDOUT" "names must start with an underscore"

    __check_body 'local _out_name="$1"' 'local key' 'fill "$_out_name"'
    assert_contains "$RUN_STDOUT" "key must start with an underscore"

    __check_body 'local _key="$1"'
    assert_contains "$RUN_STDOUT" "_key needs no underscore"

    __check_body 'local -n out_ref="$1"' 'local _names' 'fill _names || return $?'
    assert_contains "$RUN_STDOUT" "_names must not be passed by name"

    __check_body 'local -n out_ref="$1"' 'fill out_ref'
    assert_contains "$RUN_STDOUT" "out_ref must not be passed by name"

    __check_body 'local module_id' 'fill module_id'
    assert_contains "$RUN_STDOUT" "module_id must not be passed by name"

    __check_body 'local -n out="$1"'
    assert_contains "$RUN_STDOUT" "out is a nameref"

    __check_body 'local out_ref="$1"'
    assert_contains "$RUN_STDOUT" "out_ref is not a nameref"
}

run_tests
