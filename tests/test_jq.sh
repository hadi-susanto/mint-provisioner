#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

test_require_is_silent_when_jq_is_there() {
    use_lib core/jq.sh

    run_cmd jq_require --json
    assert_status 0
    assert_eq "" "$RUN_STDOUT$RUN_STDERR"

    run_cmd jq_require questions.json --id app
    assert_status 0
    assert_eq "" "$RUN_STDOUT$RUN_STDERR"
}

test_require_names_what_needs_jq() {
    use_lib core/jq.sh
    mock_missing jq

    run_cmd jq_require --json
    assert_status 1
    assert_eq "[ERR ] jq is not installed; it is needed for --json" "$RUN_STDERR"

    run_cmd jq_require questions.json --id app
    assert_status 1
    assert_eq "[ERR ] [app] jq is not installed; it is needed for questions.json" "$RUN_STDERR"
}

test_require_refuses_wrong_options() {
    use_lib core/jq.sh

    run_cmd jq_require questions.json --bogus app
    assert_status 2
    assert_contains "$RUN_STDERR" "jq_require: unknown option or missing value: --bogus"

    run_cmd jq_require questions.json --id
    assert_status 2
}

test_records_keep_empty_values_and_newlines() {
    local -a records=(old older oldest oldest-of-all)

    use_lib core/jq.sh
    jq_records records -n '"a", "", "b\nc\n", "" | ., "\u0000"'

    assert_eq 4 "${#records[@]}"
    assert_eq "a" "${records[0]}"
    assert_eq "" "${records[1]}"
    assert_eq $'b\nc\n' "${records[2]}"
    assert_eq "" "${records[3]}"
}

test_no_output_gives_no_records() {
    local -a records=(old)

    use_lib core/jq.sh
    jq_records records -n empty

    assert_eq 0 "${#records[@]}"
}

test_records_read_files_and_descriptors() {
    local -a records=()

    use_lib core/jq.sh
    printf '{"a": 1}\n' > one.json

    jq_records records '.a, "\u0000"' one.json
    assert_eq 1 "${records[*]}"

    jq_records records '.a, "\u0000"' <(printf '{"a": 2}')
    assert_eq 2 "${records[*]}"
}

test_failing_program_gives_its_status_and_no_records() {
    local -a records=(old)
    local status=0

    use_lib core/jq.sh
    jq_records records -n '"a", "\u0000", ("" | halt_error(7))' || status=$?

    assert_eq 7 "$status"
    assert_eq 0 "${#records[@]}"
}

test_errors_of_jq_go_to_stderr() {
    # shellcheck disable=SC2034 # filled through a nameref
    local -a records=()

    use_lib core/jq.sh
    printf '{\n' > broken.json

    run_cmd jq_records records . broken.json
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "parse error"

    # The status differs between versions of jq.
    assert_eq 1 "$(( RUN_STATUS != 0 ))"
}

run_tests
