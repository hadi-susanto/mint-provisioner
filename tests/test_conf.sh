#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Writes the given text, as is, to $SANDBOX/test.conf.
__write_conf() {
    printf '%s' "$1" > "$SANDBOX/test.conf"
}

# Parses $SANDBOX/test.conf into the caller's `config`, with NAME, DESCRIPTION and the repeatable TAG allowed. Uses
# the variable names real callers use.
__read_conf() {
    run_cmd conf_read "$SANDBOX/test.conf" config allowed repeatable
}

# Checks that parsing $SANDBOX/test.conf fails with exactly one error, on line 1, containing the message.
__assert_line_error() {
    local message="$1"

    __read_conf

    assert_status 1
    assert_eq "[ERR ] $SANDBOX/test.conf:1: $message" "$RUN_STDERR"
}

__setup() {
    use_lib core/conf.sh
}

test_reads_every_line_form() {
    __setup
    local -A config
    local -a allowed=(NAME DESCRIPTION TAG)
    local -a repeatable=(TAG)

    __write_conf $'# A comment\n\n  \t\nNAME=vscode\nDESCRIPTION="Code editor, by Microsoft"\nTAG=\'editor\'\n'
    __read_conf

    assert_status 0
    assert_eq "" "$RUN_STDERR"
    assert_eq "vscode" "${config[NAME]}"
    assert_eq "Code editor, by Microsoft" "${config[DESCRIPTION]}"
    assert_eq "editor" "${config[TAG]}"
    assert_eq 3 "${#config[@]}"
}

test_reads_last_line_without_newline() {
    __setup
    local -A config
    local -a allowed=(NAME DESCRIPTION TAG)
    local -a repeatable=(TAG)

    __write_conf $'NAME=first\nDESCRIPTION=last'
    __read_conf

    assert_status 0
    assert_eq "last" "${config[DESCRIPTION]}"
}

test_empty_file_gives_empty_result() {
    __setup
    local -A config=([STALE]=1)
    local -a allowed=(NAME DESCRIPTION TAG)
    local -a repeatable=(TAG)

    __write_conf ""
    __read_conf

    assert_status 0
    assert_eq 0 "${#config[@]}"
}

test_absent_keys_stay_absent() {
    __setup
    local -A config
    local -a allowed=(NAME DESCRIPTION TAG)
    local -a repeatable=(TAG)

    __write_conf $'NAME=vscode\n'
    __read_conf

    assert_status 0
    assert_eq "" "${config[DESCRIPTION]+set}"
}

test_quoted_values_keep_the_other_quote_and_spaces() {
    __setup
    local -A config
    local -a allowed=(NAME DESCRIPTION TAG)
    local -a repeatable=(TAG)

    __write_conf $'NAME="it\'s"\nDESCRIPTION=\'say "hi" ${HOME} \\n\'\n'
    __read_conf

    assert_status 0
    assert_eq "it's" "${config[NAME]}"
    # shellcheck disable=SC2016 # the value is literal: the parser expands nothing
    assert_eq 'say "hi" ${HOME} \n' "${config[DESCRIPTION]}"
}

test_repeatable_key_joins_values_in_file_order() {
    __setup
    local -A config
    local -a allowed=(NAME DESCRIPTION TAG)
    local -a repeatable=(TAG)
    local -a tags

    __write_conf $'TAG=editor\nNAME=vscode\nTAG="code editor"\nTAG=ide\n'
    __read_conf

    assert_status 0
    assert_eq $'editor\ncode editor\nide' "${config[TAG]}"

    mapfile -t tags <<< "${config[TAG]}"
    assert_eq 3 "${#tags[@]}"
}

test_indented_comment_is_rejected() {
    __setup
    local -A config
    local -a allowed=(NAME DESCRIPTION TAG)
    local -a repeatable=(TAG)

    __write_conf $'  # note\n'
    __assert_line_error "keys and comments must start in the first column"
}

test_indented_key_is_rejected() {
    __setup
    local -A config
    local -a allowed=(NAME DESCRIPTION TAG)
    local -a repeatable=(TAG)

    __write_conf $'\tNAME=vscode\n'
    __assert_line_error "keys and comments must start in the first column"
}

test_whitespace_around_equals_is_rejected() {
    __setup
    local -A config
    local -a allowed=(NAME DESCRIPTION TAG)
    local -a repeatable=(TAG)

    __write_conf $'NAME =vscode\n'
    __assert_line_error "no whitespace is allowed around '='"

    __write_conf $'NAME= vscode\n'
    __assert_line_error "NAME: no whitespace is allowed around '='"
}

test_inline_comment_is_rejected() {
    __setup
    local -A config
    local -a allowed=(NAME DESCRIPTION TAG)
    local -a repeatable=(TAG)

    __write_conf $'NAME=vscode # the editor\n'
    __assert_line_error "NAME: inline comments are not allowed"

    __write_conf $'NAME="vscode" # the editor\n'
    __assert_line_error "NAME: inline comments are not allowed"
}

test_unquoted_value_with_whitespace_or_quote_is_rejected() {
    __setup
    local -A config
    local -a allowed=(NAME DESCRIPTION TAG)
    local -a repeatable=(TAG)

    __write_conf $'NAME=code\teditor\n'
    __assert_line_error "NAME: unquoted value contains whitespace; quote it"

    __write_conf $'NAME=it\'s\n'
    __assert_line_error "NAME: unquoted value contains a quote"
}

test_quoted_value_must_end_with_its_only_quote() {
    __setup
    local -A config
    local -a allowed=(NAME DESCRIPTION TAG)
    local -a repeatable=(TAG)

    __write_conf $'NAME="a"b"\n'
    __assert_line_error 'NAME: quoted value contains its own quote "'

    __write_conf $'NAME="unterminated\n'
    __assert_line_error 'NAME: quoted value must end the line with its closing "'

    __write_conf $'NAME=\'a\'b\n'
    __assert_line_error "NAME: quoted value must end the line with its closing '"

    __write_conf $'NAME="\n'
    __assert_line_error 'NAME: quoted value must end the line with its closing "'
}

test_empty_value_is_rejected_for_every_key() {
    __setup
    local -A config
    local -a allowed=(NAME DESCRIPTION TAG)
    local -a repeatable=(TAG)
    local line

    for line in 'NAME=' 'NAME=""' "NAME=''" 'TAG=' 'TAG=""'; do
        __write_conf "$line"$'\n'
        __assert_line_error "${line%%=*}: empty value; leave the key out instead"
    done
}

test_unknown_key_lists_allowed_keys_in_order() {
    __setup
    local -A config
    local -a allowed=(NAME DESCRIPTION TAG)
    local -a repeatable=(TAG)

    __write_conf $'VENDOR=microsoft\n'
    __assert_line_error "unknown key VENDOR (allowed: NAME, DESCRIPTION, TAG)"
}

test_invalid_key_is_rejected() {
    __setup
    local -A config
    local -a allowed=(NAME DESCRIPTION TAG)
    local -a repeatable=(TAG)
    local line

    for line in 'name=vscode' '1NAME=x' 'NAME' '=vscode' 'NA-ME=x'; do
        __write_conf "$line"$'\n'
        __assert_line_error 'expected KEY=value with KEY matching ^[A-Z][A-Z0-9_]*$'
    done
}

test_duplicate_key_names_the_first_line() {
    __setup
    local -A config
    local -a allowed=(NAME DESCRIPTION TAG)
    local -a repeatable=(TAG)

    __write_conf $'# header\nNAME=one\nDESCRIPTION=x\nNAME=two\n'
    __read_conf

    assert_status 1
    assert_eq "[ERR ] $SANDBOX/test.conf:4: duplicate key NAME (first set on line 2)" "$RUN_STDERR"
}

test_every_error_is_listed_and_result_is_cleared() {
    __setup
    local -A config
    local -a allowed=(NAME DESCRIPTION TAG)
    local -a repeatable=(TAG)
    local expected

    __write_conf $'NAME=vscode\nVENDOR=x\nDESCRIPTION=\n  TAG=a\nNAME=again\n'
    __read_conf

    expected="[ERR ] $SANDBOX/test.conf:2: unknown key VENDOR (allowed: NAME, DESCRIPTION, TAG)"
    expected+=$'\n'"[ERR ] $SANDBOX/test.conf:3: DESCRIPTION: empty value; leave the key out instead"
    expected+=$'\n'"[ERR ] $SANDBOX/test.conf:4: keys and comments must start in the first column"
    expected+=$'\n'"[ERR ] $SANDBOX/test.conf:5: duplicate key NAME (first set on line 1)"

    assert_status 1
    assert_eq "$expected" "$RUN_STDERR"
    assert_eq 0 "${#config[@]}"
}

test_crlf_is_reported_once() {
    __setup
    local -A config
    local -a allowed=(NAME DESCRIPTION TAG)
    local -a repeatable=(TAG)

    __write_conf $'NAME=vscode\r\nDESCRIPTION=x\r\nVENDOR=y\r\n'
    __read_conf

    assert_status 1
    assert_eq "[ERR ] $SANDBOX/test.conf: CRLF line endings are not allowed" "$RUN_STDERR"
    assert_eq 0 "${#config[@]}"
}

test_missing_or_unreadable_file_is_one_error() {
    __setup
    local -A config
    local -a allowed=(NAME DESCRIPTION TAG)
    local -a repeatable=(TAG)

    run_cmd conf_read "$SANDBOX/missing.conf" config allowed repeatable
    assert_status 1
    assert_eq "[ERR ] $SANDBOX/missing.conf: cannot read" "$RUN_STDERR"

    mkdir -- "$SANDBOX/dir.conf"
    run_cmd conf_read "$SANDBOX/dir.conf" config allowed repeatable
    assert_status 1
    assert_eq "[ERR ] $SANDBOX/dir.conf: cannot read" "$RUN_STDERR"
}

test_result_is_reset_between_calls() {
    __setup
    local -A config
    local -a allowed=(NAME DESCRIPTION TAG)
    local -a repeatable=(TAG)

    __write_conf $'NAME=first\nTAG=a\n'
    __read_conf
    assert_status 0

    __write_conf $'DESCRIPTION=second\n'
    __read_conf

    assert_status 0
    assert_eq "" "${config[NAME]+set}${config[TAG]+set}"
    assert_eq "second" "${config[DESCRIPTION]}"
}

# shellcheck disable=SC2034 # keys and repeat are read through conf_read's namerefs
test_other_caller_variable_names_work() {
    __setup
    local -A result
    local -a keys=(NAME DESCRIPTION TAG)
    local -a repeat=(TAG)

    __write_conf $'NAME=vscode\nTAG=a\nTAG=b\n'
    run_cmd conf_read "$SANDBOX/test.conf" result keys repeat

    assert_status 0
    assert_eq "vscode" "${result[NAME]}"
    assert_eq $'a\nb' "${result[TAG]}"
}

# shellcheck disable=SC2034 # allowed and repeatable are read through conf_read's namerefs
test_utf8_locale_reads_the_same_and_is_restored() {
    __setup
    local -A config
    local -a allowed=(NAME DESCRIPTION TAG)
    local -a repeatable=(TAG)

    export LC_ALL=C.UTF-8
    __write_conf $'NAME="Café ☕"\nname=lower\n'
    __read_conf

    assert_status 1
    assert_eq "[ERR ] $SANDBOX/test.conf:2: expected KEY=value with KEY matching ^[A-Z][A-Z0-9_]*\$" "$RUN_STDERR"
    assert_eq "C.UTF-8" "$LC_ALL"

    __write_conf $'NAME="Café ☕"\n'
    __read_conf

    assert_status 0
    assert_eq "Café ☕" "${config[NAME]}"
}

run_tests
