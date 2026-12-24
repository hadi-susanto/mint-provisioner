#!/usr/bin/env bash
set -euo pipefail

# mp questions: what mp install would ask, with the current defaults, as a table or as one --json document.

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/jq.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/category.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/module.sh"
# shellcheck source=lib/core/resolver.sh
source "$MP_LIB/core/resolver.sh"
# shellcheck source=lib/core/table.sh
source "$MP_LIB/core/table.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/hooks.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/questions.sh"
# shellcheck source=lib/core/answers.sh
source "$MP_LIB/core/answers.sh"

##
# __parse_args <options_name> <args_name> <sets_name> [arg...]
#
# Stores the switches in options[HELP] and options[JSON] (1 or 0), the file in options[FILE] (empty when not given),
# the targets in args and the --set values, which may repeat, in sets.
#
# Returns:
#   2 on an unknown option, --set-file, --answers given twice, or a value that is missing, empty or starts with -.
#
# shellcheck disable=SC2034,SC2153 # the namerefs fill the caller's arrays
__parse_args() {
    local -n options_ref="$1"
    local -n args_ref="$2"
    local -n sets_ref="$3"
    shift 3

    options_ref=(
        [HELP]=0
        [JSON]=0
        [FILE]=""
    )

    args_ref=()
    sets_ref=()

    while (( $# > 0 )); do
        case "$1" in
            -h | --help)
                options_ref[HELP]=1
                ;;
            --json)
                options_ref[JSON]=1
                ;;
            --answers | --set)
                if [[ "$1" == "--answers" && -n "${options_ref[FILE]}" ]]; then
                    log_error "Option $1 is given twice. Run 'mp help questions' for usage."

                    return 2
                fi

                if (( $# < 2 )) || [[ -z "$2" || "$2" == -* ]]; then
                    log_error "Option $1 needs a value. Run 'mp help questions' for usage."

                    return 2
                fi

                if [[ "$1" == "--answers" ]]; then
                    options_ref[FILE]="$2"
                else
                    sets_ref+=("$2")
                fi

                shift
                ;;
            --set-file)
                log_error "Option $1 is not used by 'mp questions', which never shows secrets."

                return 2
                ;;
            -*)
                log_error "Unknown option: $1. Run 'mp help questions' for usage."

                return 2
                ;;
            *)
                args_ref+=("$1")
                ;;
        esac

        shift
    done
}

# Returns 2 when there is no target.
# shellcheck disable=SC2178 # args_ref is a nameref
__validate_options() {
    local -n args_ref="$1"

    if (( ${#args_ref[@]} == 0 )); then
        log_error "No module given. Run 'mp help questions' for usage."

        return 2
    fi
}

# Gets the choices of every choice and multi question of a module. Returns 1 when choices.sh fails (logged).
__fetch_choices() {
    local module_id="$1"

    local name

    while IFS= read -r name; do
        if [[ "${QUESTION_TYPE[$module_id.$name]:-}" == @(choice|multi) ]]; then
            questions_choices "$module_id" "$name" || return $?
        fi
    done <<< "${QUESTION_NAMES[$module_id]}"
}

# Removes each answer that choices.sh does not list any more, so no frontend preselects it (D69).
# shellcheck disable=SC2034 # drop_problem is filled through a nameref, and its text could be a very long list
__drop_unlisted() {
    local module_id="$1"
    local -n answers_ref="$2"

    local _name
    local drop_problem

    for _name in "${!answers_ref[@]}"; do
        # Every other rule was checked when the answer was found, so only the choices can refuse it here.
        if ! questions_check_answer "$module_id" "$_name" "${answers_ref[$_name]}" drop_problem; then
            log_warn "[$module_id] $_name has no default: ${answers_ref[$_name]} is not among the choices any more"
            unset 'answers_ref[$_name]'
        fi
    done
}

# Adds one table row per question of a module.
__add_rows() {
    local module_id="$1"
    local -n answers_ref="$2"
    local -n rows_ref="$3"

    local _name
    local _default
    local _row

    if [[ -z "${QUESTION_NAMES[$module_id]}" ]]; then
        return 0
    fi

    while IFS= read -r _name; do
        # A tab would shift the columns.
        _default="${answers_ref[$_name]:-}"
        _default="${_default//[[:cntrl:]]/ }"
        printf -v _row '%s\t%s\t%s\t%s\t%s' \
            "$module_id" "$_name" "${QUESTION_TYPE[$module_id.$_name]}" "${_default:--}" \
            "${QUESTION_PROMPT[$module_id.$_name]}"
        rows_ref+=("$_row")
    done <<< "${QUESTION_NAMES[$module_id]}"
}

# Prints "choices" and "default" records for __print_entry: kind, question name and value, each NUL-terminated.
__print_records() {
    local module_id="$1"
    local -n answers_ref="$2"

    local _name

    if [[ -z "${QUESTION_NAMES[$module_id]}" ]]; then
        return 0
    fi

    while IFS= read -r _name; do
        if [[ -n "${QUESTION_CHOICES[$module_id.$_name]+set}" ]]; then
            printf '%s\0' choices "$_name" "${QUESTION_CHOICES[$module_id.$_name]}"
        fi

        if [[ -n "${answers_ref[$_name]+set}" ]]; then
            printf '%s\0' default "$_name" "${answers_ref[$_name]}"
        fi
    done <<< "${QUESTION_NAMES[$module_id]}"
}

##
# __print_entry <id> <answers_name>
#
# Prints the --json entry of one module on one line: its questions as written in questions.json (D71), with the choices
# from choices.sh and the current defaults.
#
# Parameters:
#   id              Module ID, loaded with questions_load.
#   answers_name    Associative array filled by answers_resolve.
#
# Returns:
#   The status of jq when it fails.
#
__print_entry() {
    local module_id="$1"
    local _answers_name="$2"

    local -a _files=()

    if [[ -n "${QUESTION_NAMES[$module_id]}" ]]; then
        _files=("$MP_MODULES/$module_id/questions.json")
    fi

    jq -L "$MP_LIB/jq" -nc --arg id "$module_id" --rawfile records <(__print_records "$module_id" "$_answers_name") \
        -f "$MP_LIB/jq/questions-entry.jq" "${_files[@]}" </dev/null
}

# shellcheck disable=SC2034 # the arrays are filled and read through namerefs
main() {
    local -A options
    local -a args
    local -a sets
    local -a categories
    local -a ids
    local -a invalid
    local -a loaded
    local -A given=()
    local -A answers
    local -a missing
    local -a entries=()
    local -a rows=($'ID\tQUESTION\tTYPE\tDEFAULT\tPROMPT')
    local entry
    local module_id
    local set_text
    local status=0

    __parse_args options args sets "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$MP_CMD/help.sh" questions
    fi

    __validate_options args || return $?

    # Listing the categories first makes a bad MP_CATEGORIES one error, not one per module.
    category_ids categories || return $?
    resolve_targets ids invalid "${args[@]}" || return $?

    if (( options[JSON] )); then
        jq_require --json || return $?
    fi

    trap hook_cleanup EXIT
    resolve_load ids invalid loaded || status=1

    # One answers file can serve many commands, so it may hold a target that did not load. A --set may not (D70).
    if [[ -n "${options[FILE]}" ]]; then
        answers_read_file "${options[FILE]}" loaded given || return $?
    fi

    for set_text in "${sets[@]}"; do
        answers_read_set "$set_text" ids given || return $?
    done

    for module_id in "${loaded[@]}"; do
        # The table does not show the choices, so it does not wait for choices.sh (D68).
        if (( options[JSON] )) && ! __fetch_choices "$module_id"; then
            status=1
            continue
        fi

        if ! answers_resolve "$module_id" given answers missing; then
            status=1
            continue
        fi

        if (( ! options[JSON] )); then
            __add_rows "$module_id" answers rows
            continue
        fi

        __drop_unlisted "$module_id" answers

        if ! entry="$(__print_entry "$module_id" answers)"; then
            log_error "[$module_id] questions.json: cannot read"
            status=1
            continue
        fi

        entries+=("$entry")
    done

    if (( options[JSON] )); then
        printf '%s\n' "${entries[@]}" | jq -M -s '{ modules: . }' || return 1
    else
        table_render rows
    fi

    return "$status"
}

main "$@"
