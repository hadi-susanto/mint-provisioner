#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

test_results_are_a_table_in_the_order_added() {
    use_lib core/report.sh

    report_add vscode OK --message 1.107.0
    report_add htop SKIPPED --message $'already\tinstalled'
    report_add bat OK

    run_cmd report_print
    assert_status 0
    assert_eq "ID      RESULT   DETAIL
vscode  OK       1.107.0
htop    SKIPPED  already installed
bat     OK       " "$RUN_STDOUT"
    assert_eq "" "$RUN_STDERR"
}

test_one_failure_gives_status_1() {
    use_lib core/report.sh

    report_add vscode FAILED --message post-install.sh
    report_add htop OK

    run_cmd report_print
    assert_status 1
    assert_contains "$RUN_STDOUT" "vscode  FAILED  post-install.sh"
}

test_no_results_print_nothing() {
    use_lib core/report.sh

    run_cmd report_print
    assert_status 0
    assert_eq "" "$RUN_STDOUT"
}

test_wrong_arguments_are_refused() {
    use_lib core/report.sh

    run_cmd report_add htop DONE
    assert_status 2
    run_cmd report_add htop OK --message
    assert_status 2
    run_cmd report_add htop OK --text x
    assert_status 2
}

run_tests
