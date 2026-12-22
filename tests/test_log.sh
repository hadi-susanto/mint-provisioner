#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __RED=$'\e[31m'
readonly __RESET=$'\e[0m'

test_log_error_writes_prefixed_words_to_stderr() {
    use_lib core/log.sh

    run_cmd log_error "[vscode]" "failed" "to install"

    assert_status 0
    assert_eq "" "$RUN_STDOUT"
    assert_eq "[ERR ] [vscode] failed to install" "$RUN_STDERR"
}

test_every_level_writes_its_prefix_to_stderr() {
    use_lib core/log.sh

    run_cmd log_warn "[vscode]" "old lists"
    assert_status 0
    assert_eq "" "$RUN_STDOUT"
    assert_eq "[WARN] [vscode] old lists" "$RUN_STDERR"

    run_cmd log_info "updating"
    assert_status 0
    assert_eq "" "$RUN_STDOUT"
    assert_eq "[INFO] updating" "$RUN_STDERR"

    run_cmd log_success "installed"
    assert_status 0
    assert_eq "" "$RUN_STDOUT"
    assert_eq "[ OK ] installed" "$RUN_STDERR"
}

test_every_level_has_its_color() {
    use_lib core/log.sh
    export FORCE_COLOR=1

    run_cmd log_warn "text"
    assert_eq $'\e[33m[WARN]\e[0m text' "$RUN_STDERR"

    run_cmd log_info "text"
    assert_eq $'\e[34m[INFO]\e[0m text' "$RUN_STDERR"

    run_cmd log_success "text"
    assert_eq $'\e[32m[ OK ]\e[0m text' "$RUN_STDERR"
}

test_log_error_is_plain_without_terminal() {
    use_lib core/log.sh

    run_cmd log_error "plain"

    assert_eq "[ERR ] plain" "$RUN_STDERR"
}

test_force_color_colors_only_the_prefix() {
    use_lib core/log.sh
    export FORCE_COLOR=1

    run_cmd log_error "colored"

    assert_eq "${__RED}[ERR ]${__RESET} colored" "$RUN_STDERR"
}

test_force_color_0_does_not_force() {
    use_lib core/log.sh
    export FORCE_COLOR=0

    run_cmd log_error "plain"

    assert_eq "[ERR ] plain" "$RUN_STDERR"
}

test_no_color_wins_over_force_color() {
    use_lib core/log.sh
    export NO_COLOR=1
    export FORCE_COLOR=1

    run_cmd log_error "plain"

    assert_eq "[ERR ] plain" "$RUN_STDERR"
}

test_terminal_gets_colors() {
    use_lib core/log.sh

    # shellcheck disable=SC2016 # expanded by the child shell
    run_tty "" bash -c 'source "$MP_LIB/core/log.sh"; log_error "on a tty"'

    assert_status 0
    assert_eq "${__RED}[ERR ]${__RESET} on a tty" "$RUN_STDOUT"
}

test_no_color_on_terminal_is_plain() {
    use_lib core/log.sh
    export NO_COLOR=1

    # shellcheck disable=SC2016 # expanded by the child shell
    run_tty "" bash -c 'source "$MP_LIB/core/log.sh"; log_error "on a tty"'

    assert_eq "[ERR ] on a tty" "$RUN_STDOUT"
}

test_color_enabled_follows_the_descriptor() {
    use_lib core/color.sh

    run_cmd color_enabled 2
    assert_status 1

    # shellcheck disable=SC2016 # expanded by the child shell
    run_tty "" bash -c 'source "$MP_LIB/core/color.sh"; color_enabled 1'
    assert_status 0
}

test_color_code_rejects_unknown_name() {
    use_lib core/color.sh
    export FORCE_COLOR=1

    run_cmd color_code 1 purple
    assert_status 1
    assert_eq "" "$RUN_STDOUT"

    run_cmd color_code 1 red
    assert_status 0
    assert_eq "$__RED" "$RUN_STDOUT"
}

run_tests
