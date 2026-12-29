#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Prints the commands listed in the help overview, one per line.
__overview_commands() {
    local line
    local in_commands=0

    mp_run help

    while IFS= read -r line; do
        if [[ "$line" == "Commands:" ]]; then
            in_commands=1
            continue
        fi

        if (( in_commands )) && [[ -z "$line" ]]; then
            break
        fi

        if (( in_commands )); then
            read -r line _ <<< "$line"
            printf '%s\n' "$line"
        fi
    done <<< "$RUN_STDOUT"
}

test_overview_forms_print_the_same_overview() {
    local overview
    local form

    mp_run
    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: mp <command> [options]"
    assert_eq "" "$RUN_STDERR"
    overview="$RUN_STDOUT"

    for form in help -h --help; do
        mp_run "$form"

        assert_status 0
        assert_eq "$overview" "$RUN_STDOUT" "mp $form differs from mp"
    done
}

test_command_help_forms_print_the_same_text() {
    local text
    local -a form

    mp_run help help
    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: mp help [<command>]"
    text="$RUN_STDOUT"

    for form in "-h help" "help -h" "help --help"; do
        read -ra form <<< "$form"
        mp_run "${form[@]}"

        assert_status 0
        assert_eq "$text" "$RUN_STDOUT" "mp ${form[*]} differs from mp help help"
    done
}

test_every_overview_command_routes_and_has_help() {
    local -a commands
    local command

    mapfile -t commands < <(__overview_commands)
    assert_eq "help hold info install list outdated plan questions remove unhold upgrade" "${commands[*]}" \
        "overview lists only implemented commands"

    for command in "${commands[@]}"; do
        mp_run help "$command"
        assert_status 0
        assert_contains "$RUN_STDOUT" "Usage: mp $command"

        mp_run "$command" --help
        assert_status 0
        assert_contains "$RUN_STDOUT" "Usage: mp $command"
    done
}

test_unknown_command_exits_2() {
    local command

    # doctor is planned for a later spec, so it is unknown here (D10).
    for command in nope doctor; do
        mp_run "$command"

        assert_status 2
        assert_eq "" "$RUN_STDOUT"
        assert_contains "$RUN_STDERR" "[ERR ] Unknown command: $command. Run 'mp help'"
    done
}

test_unknown_leading_option_exits_2() {
    mp_run --bogus help

    assert_status 2
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "Unknown option: --bogus"
}

test_help_for_unknown_command_exits_2() {
    mp_run help nope

    assert_status 2
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "Unknown command: nope"
}

test_help_with_unknown_option_exits_2() {
    mp_run help --bogus

    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown option: --bogus"
}

test_help_with_extra_arguments_exits_2() {
    mp_run help help help

    assert_status 2
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "Too many arguments"
}

test_entrypoint_works_through_a_link() {
    ln -s -- "$HARNESS_REPO_DIR/mp" "$SANDBOX/bin/mp-link"

    run_cmd "$SANDBOX/bin/mp-link" help

    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: mp"
}

run_tests
