#!/usr/bin/env bash
#
# Asks the user on the terminal. The only code that reads user input (D17). Replies come from stdin; prompts, lists and
# hints go to /dev/tty, so they are visible wherever stdout and stderr go (D81).
#
# A function checks only what it needs to understand the reply. Limits, patterns and empty replies are the caller's
# job, which has questions_check_answer for them (D79).
#
# Every function returns 1 when the user cancels with Ctrl-D, and 2 without a terminal (nothing is printed) or for a
# wrong option (logged). The result variable is set only when the function returns 0.

if [[ -n "${__MP_CORE_PROMPT_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_PROMPT_LOADED=1

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"

##
# ask_text <prompt> <result_name> [--default <text>]
#
# Asks for one line in a line editor. The reply may be empty.
#
# Parameters:
#   prompt         Text to show.
#   result_name    Variable to fill.
#   --default      Text the line starts with.
#
# Returns:
#   1 when cancelled, 2 without a terminal or for a wrong option.
#
# shellcheck disable=SC2034 # result_ref fills the caller's variable
ask_text() {
    local _prompt="$1"
    local -n result_ref="$2"
    shift 2

    local _default=""
    local ask_reply

    while (( $# > 0 )); do
        __prompt_check_default ask_text "$@" || return $?
        _default="$2"
        shift 2
    done

    __prompt_has_terminal || return $?
    __prompt_read ask_reply "$(__prompt_label "$_prompt")" -e -i "$_default" || return $?

    result_ref="$ask_reply"
}

##
# ask_choice <prompt> <result_name> --choice <value> <label>... [--default <value>]
#
# Shows a numbered list and asks for one number, until it is one of the list. Enter takes the default.
#
# Parameters:
#   prompt         Text to show above the list.
#   result_name    Variable to fill with the value of the choice.
#   --choice       A value and the label to show for it; repeat it for each choice.
#   --default      Value of one of the choices; empty for none.
#
# Returns:
#   1 when cancelled, 2 without a terminal or for a wrong option.
#
# shellcheck disable=SC2034 # result_ref fills the caller's variable
ask_choice() {
    local _prompt="$1"
    local -n result_ref="$2"
    shift 2

    local -a ask_values=()
    local -a ask_labels=()
    local ask_default=""
    local ask_number=""
    local ask_reply
    local _label="Number: "

    __prompt_parse_choices ask_choice ask_values ask_labels ask_default "$@" || return $?

    if [[ -n "$ask_default" ]]; then
        __prompt_find_value ask_choice ask_values "$ask_default" ask_number || return $?
        _label="Number [$ask_number]: "
    fi

    __prompt_has_terminal || return $?
    __prompt_print_list "$_prompt" "${ask_labels[@]}"

    while true; do
        __prompt_read ask_reply "$_label" || return $?
        ask_reply="${ask_reply:-$ask_number}"

        if __prompt_is_number "$ask_reply" "${#ask_values[@]}"; then
            break
        fi

        prompt_print "Enter a number from 1 to ${#ask_values[@]}."
    done

    result_ref="${ask_values[ask_reply - 1]}"
}

##
# ask_multi <prompt> <result_name> --choice <value> <label>... [--default <values>]
#
# Shows a numbered list and asks for any number of choices, as numbers separated by spaces, until all are in the list.
# The line starts with the numbers of the defaults; an empty line chooses nothing.
#
# Parameters:
#   prompt         Text to show above the list.
#   result_name    Variable to fill with the values, comma-joined in the order of the list.
#   --choice       A value and the label to show for it; repeat it for each choice.
#   --default      Comma-joined values of the choices; empty for none.
#
# Returns:
#   1 when cancelled, 2 without a terminal or for a wrong option.
#
# shellcheck disable=SC2034 # result_ref fills the caller's variable
ask_multi() {
    local _prompt="$1"
    local -n result_ref="$2"
    shift 2

    local -a ask_values=()
    local -a ask_labels=()
    local ask_default=""
    local -a _items=()
    local ask_number
    local ask_reply=""
    local ask_joined
    local _item

    __prompt_parse_choices ask_multi ask_values ask_labels ask_default "$@" || return $?

    IFS=, read -r -a _items <<< "$ask_default"

    for _item in "${_items[@]}"; do
        __prompt_find_value ask_multi ask_values "$_item" ask_number || return $?
        ask_reply+="${ask_reply:+ }$ask_number"
    done

    __prompt_has_terminal || return $?
    __prompt_print_list "$_prompt" "${ask_labels[@]}"

    while true; do
        __prompt_read ask_reply "Numbers, separated by spaces (empty for none): " -e -i "$ask_reply" || return $?

        if __prompt_join_values ask_values "$ask_reply" ask_joined; then
            break
        fi

        prompt_print "Enter numbers from 1 to ${#ask_values[@]}."
    done

    result_ref="$ask_joined"
}

##
# ask_secret <prompt> <result_name>
#
# Asks for one line without showing it, twice, until both are the same. The reply may be empty.
#
# Parameters:
#   prompt         Text to show.
#   result_name    Variable to fill.
#
# Returns:
#   1 when cancelled, 2 without a terminal.
#
# shellcheck disable=SC2034 # result_ref fills the caller's variable
ask_secret() {
    local _prompt="$1"
    local -n result_ref="$2"

    local ask_reply
    local ask_again

    __prompt_has_terminal || return $?

    while true; do
        __prompt_read ask_reply "$(__prompt_label "$_prompt")" -s || return $?
        __prompt_read ask_again "$(__prompt_label "$_prompt (again)")" -s || return $?

        if [[ "$ask_reply" == "$ask_again" ]]; then
            break
        fi

        prompt_print "The two entries differ. Try again."
    done

    result_ref="$ask_reply"
}

##
# ask_confirm <prompt> <result_name> [--default <1|0>]
#
# Asks a yes or no question until the reply is one of them. Enter takes the default. "No" is an answer: the status only
# tells whether there is one (D78).
#
# Parameters:
#   prompt         Text to show.
#   result_name    Variable to fill with 1 for yes or 0 for no.
#   --default      1 or 0; empty for none.
#
# Returns:
#   1 when cancelled, 2 without a terminal or for a wrong option.
#
# shellcheck disable=SC2034 # result_ref fills the caller's variable
ask_confirm() {
    local _prompt="$1"
    local -n result_ref="$2"
    shift 2

    local _default=""
    local _hint="[y/n]"
    local _answer=""
    local ask_reply

    while (( $# > 0 )); do
        __prompt_check_default ask_confirm "$@" || return $?
        _default="$2"
        shift 2

        case "$_default" in
            1) _hint="[Y/n]" ;;
            0) _hint="[y/N]" ;;
            "") _hint="[y/n]" ;;
            *)
                log_error "ask_confirm: --default must be 1 or 0"

                return 2
                ;;
        esac
    done

    __prompt_has_terminal || return $?

    while [[ -z "$_answer" ]]; do
        __prompt_read ask_reply "$_prompt $_hint " || return $?

        case "${ask_reply,,}" in
            y | yes) _answer=1 ;;
            n | no) _answer=0 ;;
            "") _answer="$_default" ;;
        esac

        if [[ -z "$_answer" ]]; then
            prompt_print "Enter y or n."
        fi
    done

    result_ref="$_answer"
}

##
# ask_word <prompt> <word>
#
# Asks the user to type a word, to confirm something that cannot be undone. Asks once.
#
# Parameters:
#   prompt    Text to show, which names the word.
#   word      The word, compared exactly.
#
# Returns:
#   1 when cancelled or another word is typed, 2 without a terminal.
#
ask_word() {
    local prompt="$1"
    local word="$2"

    local ask_reply

    __prompt_has_terminal || return $?
    __prompt_read ask_reply "$(__prompt_label "$prompt")" || return $?

    [[ "$ask_reply" == "$word" ]]
}

##
# prompt_print <text>
#
# Shows a line on the terminal, for what the user must see before the next prompt (D81). Never waits for a reply.
#
# Parameters:
#   text    Text to show, which may have several lines.
#
# Returns:
#   2 without a terminal.
#
prompt_print() {
    __prompt_has_terminal || return $?
    printf '%s\n' "$1" > /dev/tty
}

# Returns 2 when there is no terminal to read the reply from or to show the prompt on.
__prompt_has_terminal() {
    if [[ -t 0 ]] && { : > /dev/tty; } 2>/dev/null; then
        return 0
    fi

    return 2
}

# Prints a prompt followed by ": ", or only by a space when it ends with punctuation of its own.
__prompt_label() {
    if [[ "$1" == *[:?] ]]; then
        printf '%s ' "$1"
    else
        printf '%s: ' "$1"
    fi
}

# Prints a prompt and its numbered labels on the terminal: __prompt_print_list <prompt> <label>...
__prompt_print_list() {
    local prompt="$1"
    shift

    local number=0
    local label

    prompt_print "$prompt"

    for label in "$@"; do
        number=$(( number + 1 ))
        printf '%*d) %s\n' $(( ${##} + 2 )) "$number" "$label" > /dev/tty
    done
}

##
# __prompt_read <line_name> <prompt> [read option...]
#
# Reads one line from stdin. Bash shows the prompt and the line editor (-e) on stderr, so that goes to the terminal.
# Blanks around the line are dropped, except in the line editor and for a secret (-s).
#
# Returns:
#   1 when cancelled with Ctrl-D.
#
# shellcheck disable=SC2034 # line_ref fills the caller's variable
__prompt_read() {
    local -n line_ref="$1"
    local _prompt="$2"
    shift 2

    local _line=""
    local _status=0

    if (( $# > 0 )); then
        IFS= read -r "$@" -p "$_prompt" _line 2>/dev/tty || _status=1
    else
        IFS=$' \t' read -r -p "$_prompt" _line 2>/dev/tty || _status=1
    fi

    # Only the line editor ends the line itself in both cases.
    if [[ "${1:-}" == "-s" ]] || { (( _status )) && [[ "${1:-}" != "-e" ]]; }; then
        printf '\n' > /dev/tty
    fi

    if (( _status == 0 )); then
        line_ref="$_line"
    fi

    return "$_status"
}

# Checks that the next argument of a function is --default with a value, its only option besides --choice:
# __prompt_check_default <function> <arg>...
__prompt_check_default() {
    local function="$1"
    shift

    if [[ "$1" != "--default" || $# -lt 2 ]]; then
        log_error "$function: expected --default <value>"

        return 2
    fi
}

##
# __prompt_parse_choices <function> <values_name> <labels_name> <default_name> [arg...]
#
# Reads the options of ask_choice and ask_multi. Without --default, the default is not changed.
#
# Returns:
#   2 when an option is unknown or has no value, or there is no --choice.
#
# shellcheck disable=SC2034 # the namerefs fill the caller's arrays
__prompt_parse_choices() {
    local _function="$1"
    local -n values_ref="$2"
    local -n labels_ref="$3"
    local -n default_ref="$4"
    shift 4

    while (( $# > 0 )); do
        if [[ "$1" != "--choice" ]]; then
            __prompt_check_default "$_function" "$@" || return $?
            default_ref="$2"
            shift 2
            continue
        fi

        if (( $# < 3 )); then
            log_error "$_function: --choice needs a value and a label"

            return 2
        fi

        values_ref+=("$2")
        labels_ref+=("$3")
        shift 3
    done

    if (( ${#values_ref[@]} == 0 )); then
        log_error "$_function: --choice is required"

        return 2
    fi
}

##
# __prompt_find_value <function> <values_name> <value> <number_name>
#
# Finds the number of a default in the list, counted from 1.
#
# Returns:
#   2 when it is not in the list.
#
# shellcheck disable=SC2034,SC2178 # values_ref is a nameref, and number_ref fills the caller's variable
__prompt_find_value() {
    local _function="$1"
    local -n values_ref="$2"
    local _value="$3"
    local -n number_ref="$4"

    local _index

    for _index in "${!values_ref[@]}"; do
        if [[ "${values_ref[_index]}" == "$_value" ]]; then
            number_ref=$(( _index + 1 ))

            return 0
        fi
    done

    log_error "$_function: the default $_value is not among the choices"

    return 2
}

# Returns 1 unless the text is a number from 1 to a maximum: __prompt_is_number <text> <maximum>
__prompt_is_number() {
    [[ "$1" =~ ^[1-9][0-9]{0,8}$ ]] && (( $1 <= $2 ))
}

##
# __prompt_join_values <values_name> <numbers> <joined_name>
#
# Joins the values of space-separated numbers with commas, in the order of the list and each once.
#
# Returns:
#   1 when a number is not in the list.
#
# shellcheck disable=SC2034,SC2178 # values_ref is a nameref, and joined_ref fills the caller's variable
__prompt_join_values() {
    local -n values_ref="$1"
    local _numbers="$2"
    local -n joined_ref="$3"

    local -a _items=()
    local -A _chosen=()
    local _item
    local _index

    IFS=$' \t' read -r -a _items <<< "$_numbers"

    for _item in "${_items[@]}"; do
        __prompt_is_number "$_item" "${#values_ref[@]}" || return $?
        _chosen[$(( _item - 1 ))]=1
    done

    joined_ref=""

    for _index in "${!values_ref[@]}"; do
        if [[ -n "${_chosen[$_index]:-}" ]]; then
            joined_ref+="${joined_ref:+,}${values_ref[_index]}"
        fi
    done
}
