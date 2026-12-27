#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __CHOICES=(--choice code "Stable: recommended" --choice code-insiders "Insiders" --choice oss "Open source")
readonly __MULTI="Numbers, separated by spaces (empty for none): "

# Runs one ask function in its own Bash on a pseudo-terminal: __ask <steps_name> <function> <prompt> [option...]. The
# last line shown is "status=<n> reply=<text>"; reply is "unset" when the function did not fill it.
__ask() {
    local ask_steps_name="$1"
    shift

    __write_script
    run_dialog "$ask_steps_name" bash "$SANDBOX/ask.sh" "$@"
}

__write_script() {
    use_lib core/prompt.sh

    cat > "$SANDBOX/ask.sh" <<'EOF'
set -euo pipefail
source "$MP_LIB/core/prompt.sh"
reply=unset
status=0
"$1" "$2" reply "${@:3}" || status=$?
printf 'status=%s reply=<%s>\n' "$status" "$reply"
EOF
}

__assert_reply() {
    assert_status 0
    assert_contains "$RUN_STDOUT" "status=0 reply=<$1>"
}

__assert_cancelled() {
    assert_status 0
    assert_contains "$RUN_STDOUT" "status=1 reply=<unset>"
}

test_text_returns_the_line() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Name: " $' a \\b $c\n')

    __ask steps ask_text "Name"
    __assert_reply " a \\b \$c"
}

test_text_starts_with_the_default() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Dir: /var" $'/lib\n')

    __ask steps ask_text "Dir" --default "/var"
    __assert_reply "/var/lib"
}

test_text_may_be_empty() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Dir: /var" $'\x15\n')

    __ask steps ask_text "Dir" --default "/var"
    __assert_reply ""
}

test_text_keeps_the_punctuation_of_the_prompt() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Which port? " $'1\n')

    __ask steps ask_text "Which port?"
    __assert_reply "1"
}

test_text_cancels_on_an_empty_line_only() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Dir: /var" $'\x04x\n')

    __ask steps ask_text "Dir" --default "/var"
    __assert_reply "/varx"

    # shellcheck disable=SC2034 # read through a nameref
    steps=("Dir: /var" $'\x15\x04')
    __ask steps ask_text "Dir" --default "/var"
    __assert_cancelled
}

test_choice_shows_labels_and_returns_the_value() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Number: " $' 2 \n')

    __ask steps ask_choice "Channel" "${__CHOICES[@]}"
    __assert_reply "code-insiders"
    assert_contains "$RUN_STDOUT" $'Channel\n  1) Stable: recommended\n  2) Insiders\n  3) Open source\n'
}

test_choice_takes_the_default_on_enter() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Number [3]: " $'\n')

    __ask steps ask_choice "Channel" --default oss "${__CHOICES[@]}"
    __assert_reply "oss"
}

test_choice_with_an_empty_default_has_none() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Number: " $'\n' "Enter a number from 1 to 3." $'2\n')

    __ask steps ask_choice "Channel" "${__CHOICES[@]}" --default ""
    __assert_reply "code-insiders"
}

test_choice_asks_again() {
    local hint="Enter a number from 1 to 3."
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Number: " $'\n' "$hint" $'4\n' "$hint" $'0\n' "$hint" $'01\n' "$hint" $'1 2\n' "$hint" $'code\n'
        "$hint" $'1\n')

    __ask steps ask_choice "Channel" "${__CHOICES[@]}"
    __assert_reply "code"
}

test_choice_aligns_long_lists() {
    local -a choices=()
    local number
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Number: " $'10\n')

    for number in {1..10}; do
        choices+=(--choice "v$number" "Label $number")
    done

    __ask steps ask_choice "Pick" "${choices[@]}"
    __assert_reply "v10"
    assert_contains "$RUN_STDOUT" $'\n   9) Label 9\n  10) Label 10\n'
}

test_multi_joins_in_list_order_without_duplicates() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("$__MULTI" $'3  1 3\n')

    __ask steps ask_multi "Tools" "${__CHOICES[@]}"
    __assert_reply "code,oss"
}

test_multi_starts_with_the_defaults() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("${__MULTI}1 3" $'\n')

    __ask steps ask_multi "Tools" "${__CHOICES[@]}" --default "code,oss"
    __assert_reply "code,oss"
}

test_multi_defaults_can_be_cleared() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("${__MULTI}1 3" $'\x15\n')

    __ask steps ask_multi "Tools" "${__CHOICES[@]}" --default "code,oss"
    __assert_reply ""
}

test_multi_accepts_an_empty_default() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("$__MULTI" $'2\n')

    __ask steps ask_multi "Tools" "${__CHOICES[@]}" --default ""
    __assert_reply "code-insiders"
}

test_multi_asks_again_from_the_reply() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("$__MULTI" $'1 4\n' "Enter numbers from 1 to 3." "" "${__MULTI}1 4" $'\x7f2\n')

    __ask steps ask_multi "Tools" "${__CHOICES[@]}"
    __assert_reply "code,code-insiders"
}

test_secret_is_not_shown_and_asked_until_both_match() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Password: " $' hunter2\n' "Password (again): " $'hunter3\n' "The two entries differ" ""
        "Password: " $' hunter2\n' "Password (again): " $' hunter2\n')

    # shellcheck disable=SC2016 # expanded by the inner bash
    local script='source "$MP_LIB/core/prompt.sh"; ask_secret "Password" reply; [[ "$reply" == " hunter2" ]]'

    use_lib core/prompt.sh
    run_dialog steps bash -c "$script"

    assert_status 0
    assert_not_contains "$RUN_STDOUT" "hunter"
}

test_secret_cancels_at_both_prompts() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Password: " $'\x04')

    __ask steps ask_secret "Password"
    __assert_cancelled

    # shellcheck disable=SC2034 # read through a nameref
    steps=("Password: " $'a\n' "(again): " $'\x04')
    __ask steps ask_secret "Password"
    __assert_cancelled
}

test_confirm_tells_no_from_cancel() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Continue? [y/n] " $'No\n')

    __ask steps ask_confirm "Continue?"
    __assert_reply 0

    # shellcheck disable=SC2034 # read through a nameref
    steps=("Continue? [y/n] " $'\x04')
    __ask steps ask_confirm "Continue?"
    __assert_cancelled
    assert_contains "$RUN_STDOUT" $'[y/n] \nstatus=1'
}

test_confirm_takes_the_default_on_enter() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Continue? [Y/n] " $'\n')

    __ask steps ask_confirm "Continue?" --default 1
    __assert_reply 1

    # shellcheck disable=SC2034 # read through a nameref
    steps=("Continue? [y/N] " $'\n')
    __ask steps ask_confirm "Continue?" --default 0
    __assert_reply 0
}

test_confirm_with_an_empty_default_has_none() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Continue? [y/n] " $'\n' "Enter y or n." $'n\n')

    __ask steps ask_confirm "Continue?" --default ""
    __assert_reply 0
}

test_confirm_asks_again() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("[y/n] " $'\n' "Enter y or n." $'maybe\n' "Enter y or n." $'Y\n')

    __ask steps ask_confirm "Continue?"
    __assert_reply 1
}

test_word_must_match_exactly() {
    use_lib core/prompt.sh
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Type PURGE: " $'PURGE\n')
    # shellcheck disable=SC2016 # expanded by the inner bash
    local script='source "$MP_LIB/core/prompt.sh"; ask_word "Type PURGE" PURGE'

    run_dialog steps bash -c "$script"
    assert_status 0

    # shellcheck disable=SC2034 # read through a nameref
    steps=("Type PURGE: " $'purge\n')
    run_dialog steps bash -c "$script"
    assert_status 1

    # shellcheck disable=SC2034 # read through a nameref
    steps=("Type PURGE: " $'\x04')
    run_dialog steps bash -c "$script"
    assert_status 1
}

test_ctrl_c_ends_the_command() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Dir: /var" $'\x03')

    __ask steps ask_text "Dir" --default "/var"
    assert_status 130
    assert_not_contains "$RUN_STDOUT" "status="
}

test_prompts_are_shown_when_the_output_is_redirected() {
    # shellcheck disable=SC2016 # expanded by the inner bash
    local script='bash "$SANDBOX/ask.sh" "$@" > "$SANDBOX/out" 2> "$SANDBOX/err"'
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Dir: " $'x\n')

    __write_script
    run_dialog steps bash -c "$script" _ ask_text "Dir"
    assert_status 0
    assert_file "$SANDBOX/out" --content "status=0 reply=<x>"
    assert_file "$SANDBOX/err" --content ""

    # shellcheck disable=SC2034 # read through a nameref
    steps=("  3) Open source" "" "Number: " $'9\n' "Enter a number" $'2\n')
    run_dialog steps bash -c "$script" _ ask_choice "Channel" "${__CHOICES[@]}"
    assert_status 0
    assert_file "$SANDBOX/out" --content "status=0 reply=<code-insiders>"
    assert_file "$SANDBOX/err" --content ""
}

test_no_terminal_is_status_2_without_output() {
    use_lib core/prompt.sh
    local reply=unset
    local -a call

    for call in ask_text ask_choice ask_multi ask_secret ask_confirm; do
        if [[ "$call" == @(ask_choice|ask_multi) ]]; then
            run_cmd "$call" "Prompt" reply "${__CHOICES[@]}"
        else
            run_cmd "$call" "Prompt" reply
        fi

        assert_status 2
        assert_eq "" "$RUN_STDOUT$RUN_STDERR"
        assert_eq unset "$reply"
    done

    run_cmd ask_word "Prompt" PURGE
    assert_status 2
    assert_eq "" "$RUN_STDOUT$RUN_STDERR"
}

test_no_controlling_terminal_is_status_2() {
    __write_script
    run_tty "" setsid -w bash "$SANDBOX/ask.sh" ask_text "Dir"

    assert_status 0
    assert_contains "$RUN_STDOUT" "status=2 reply=<unset>"
    assert_not_contains "$RUN_STDOUT" "Dir"
}

# Checks the message and status of a wrong call: __assert_misuse <message> <function> [option...]
__assert_misuse() {
    # shellcheck disable=SC2034 # filled through a nameref
    local reply
    local message="$1"
    local function="$2"
    shift 2

    run_cmd "$function" "Prompt" reply "$@"
    assert_status 2
    assert_eq "[ERR ] $function: $message" "$RUN_STDERR"
}

test_wrong_options_are_logged() {
    use_lib core/prompt.sh

    __assert_misuse "expected --default <value>" ask_text --min 1
    __assert_misuse "expected --default <value>" ask_text --default
    __assert_misuse "expected --default <value>" ask_confirm --yes
    __assert_misuse "--default must be 1 or 0" ask_confirm --default yes
    __assert_misuse "--choice is required" ask_choice --default a
    __assert_misuse "--choice needs a value and a label" ask_choice --choice a
    __assert_misuse "expected --default <value>" ask_multi --max 2
    __assert_misuse "the default x is not among the choices" ask_choice "${__CHOICES[@]}" --default x
    __assert_misuse "the default x is not among the choices" ask_multi "${__CHOICES[@]}" --default "code,x"
}

# shellcheck disable=SC2016 # expanded by the inner bash
test_print_shows_text_wherever_the_output_goes() {
    use_lib core/prompt.sh

    run_tty "" bash -c 'source "$MP_LIB/core/prompt.sh"; prompt_print $'"'one\ntwo'"' > out 2> err'
    assert_status 0
    assert_eq $'one\ntwo' "$RUN_STDOUT"
    assert_file out --content ""
    assert_file err --content ""

    run_cmd prompt_print text
    assert_status 2
    assert_eq "" "$RUN_STDOUT$RUN_STDERR"
}

run_tests
