#!/usr/bin/env bash
set -euo pipefail

# mp questions: what mp install would ask, with the current defaults, as a table or as one --json document.

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/category.sh
source "$MP_LIB/core/category.sh"
# shellcheck source=lib/core/module.sh
source "$MP_LIB/core/module.sh"
# shellcheck source=lib/core/resolver.sh
source "$MP_LIB/core/resolver.sh"
# shellcheck source=lib/core/table.sh
source "$MP_LIB/core/table.sh"
# shellcheck source=lib/core/hooks.sh
source "$MP_LIB/core/hooks.sh"
# shellcheck source=lib/core/questions.sh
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
# shellcheck disable=SC2034 # the namerefs fill the caller's arrays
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
__validate_options() {
    local -n valid_args_ref="$1"

    if (( ${#valid_args_ref[@]} == 0 )); then
        log_error "No module given. Run 'mp help questions' for usage."

        return 2
    fi
}

##
# __load_targets <ids_name> <invalid_name> <loaded_name>
#
# Loads module.conf and the questions of each target, and checks the placeholders.
#
# Parameters:
#   ids_name        Indexed array of the targets.
#   invalid_name    Indexed array of the targets that resolve_targets found invalid.
#   loaded_name     Indexed array to fill with the targets that loaded, in the same order.
#
# Returns:
#   1 when a target did not load (logged).
#
# shellcheck disable=SC2034 # load_config is filled and read through namerefs
__load_targets() {
    local -n load_ids_ref="$1"
    local -n load_invalid_ref="$2"
    local -n load_done_ref="$3"

    local -A load_config
    local -A load_is_invalid=()
    local load_id
    local load_status=0

    load_done_ref=()

    for load_id in "${load_invalid_ref[@]}"; do
        load_is_invalid[$load_id]=1
    done

    for load_id in "${load_ids_ref[@]}"; do
        if [[ -n "${load_is_invalid[$load_id]:-}" ]] \
            || ! module_load "$load_id" load_config \
            || ! questions_load "$load_id" \
            || ! questions_check_placeholders "$load_id" load_config; then
            load_status=1
            continue
        fi

        load_done_ref+=("$load_id")
    done

    return "$load_status"
}

# Gets the choices of every choice and multi question of a module. Returns 1 when choices.sh fails (logged).
__fetch_choices() {
    local id="$1"

    local name

    while IFS= read -r name; do
        if [[ "${QUESTION_TYPE[$id.$name]:-}" == @(choice|multi) ]]; then
            questions_choices "$id" "$name" || return $?
        fi
    done <<< "${QUESTION_NAMES[$id]}"
}

# Removes each answer that choices.sh does not list any more, so no frontend preselects it (D69).
# shellcheck disable=SC2034 # problem is filled through a nameref, and its text could be a very long list
__drop_unlisted() {
    local id="$1"
    local -n drop_answers_ref="$2"

    local name
    local problem

    for name in "${!drop_answers_ref[@]}"; do
        # Every other rule was checked when the answer was found, so only the choices can refuse it here.
        if ! questions_check_answer "$id" "$name" "${drop_answers_ref[$name]}" problem; then
            log_warn "[$id] $name has no default: ${drop_answers_ref[$name]} is not among the choices any more"
            unset 'drop_answers_ref[$name]'
        fi
    done
}

# Adds one table row per question of a module.
__add_rows() {
    local id="$1"
    local -n row_answers_ref="$2"
    local -n rows_ref="$3"

    local name
    local default
    local row

    if [[ -z "${QUESTION_NAMES[$id]}" ]]; then
        return 0
    fi

    while IFS= read -r name; do
        # A tab would shift the columns.
        default="${row_answers_ref[$name]:-}"
        default="${default//[[:cntrl:]]/ }"
        printf -v row '%s\t%s\t%s\t%s\t%s' \
            "$id" "$name" "${QUESTION_TYPE[$id.$name]}" "${default:--}" "${QUESTION_PROMPT[$id.$name]}"
        rows_ref+=("$row")
    done <<< "${QUESTION_NAMES[$id]}"
}

# Prints "choices" and "default" records for __print_entry: kind, question name and value, each NUL-terminated.
__print_records() {
    local id="$1"
    local -n record_answers_ref="$2"

    local name

    if [[ -z "${QUESTION_NAMES[$id]}" ]]; then
        return 0
    fi

    while IFS= read -r name; do
        if [[ -n "${QUESTION_CHOICES[$id.$name]+set}" ]]; then
            printf '%s\0' choices "$name" "${QUESTION_CHOICES[$id.$name]}"
        fi

        if [[ -n "${record_answers_ref[$name]+set}" ]]; then
            printf '%s\0' default "$name" "${record_answers_ref[$name]}"
        fi
    done <<< "${QUESTION_NAMES[$id]}"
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
    local id="$1"
    local entry_answers_name="$2"

    local -a files=()

    if [[ -n "${QUESTION_NAMES[$id]}" ]]; then
        files=("$MP_MODULES/$id/questions.json")
    fi

    # shellcheck disable=SC2016 # a jq program, not a shell expansion
    jq -nc --arg id "$id" --rawfile records <(__print_records "$id" "$entry_answers_name") '
        # The records as { "choices": { NAME: text }, "default": { NAME: text } }.
        ($records | split("\u0000")) as $fields
        | (reduce range(0; ($fields | length) - 2; 3) as $index ({};
            .[$fields[$index]][$fields[$index + 1]] = $fields[$index + 2])) as $current

        # Answer text in the JSON type of the question.
        | def native($type):
            if $type == "number" then tonumber
            elif $type == "confirm" then . == "1"
            elif $type == "multi" then split(",")
            else . end;

        { id: $id, questions: [inputs | .questions[]
            | .type as $type
            | $current.choices[.name] as $choices
            | $current.default[.name] as $default
            | if has("choices") or $choices == null then .
                else .choices = [$choices | split("\n")[] | split("\t") | { value: .[0], label: .[1] }] end
            | if $default == null then del(.default) else .default = ($default | native($type)) end] }
    ' "${files[@]}" </dev/null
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
    local id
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

    if (( options[JSON] )) && ! command -v jq >/dev/null 2>&1; then
        log_error "jq is not installed; it is needed for --json"

        return 1
    fi

    trap hook_cleanup EXIT
    __load_targets ids invalid loaded || status=1

    # One answers file can serve many commands, so it may hold a target that did not load. A --set may not (D70).
    if [[ -n "${options[FILE]}" ]]; then
        answers_read_file "${options[FILE]}" loaded given || return $?
    fi

    for set_text in "${sets[@]}"; do
        answers_read_set "$set_text" ids given || return $?
    done

    for id in "${loaded[@]}"; do
        # The table does not show the choices, so it does not wait for choices.sh (D68).
        if (( options[JSON] )) && ! __fetch_choices "$id"; then
            status=1
            continue
        fi

        if ! answers_resolve "$id" given answers missing; then
            status=1
            continue
        fi

        if (( ! options[JSON] )); then
            __add_rows "$id" answers rows
            continue
        fi

        __drop_unlisted "$id" answers

        if ! entry="$(__print_entry "$id" answers)"; then
            log_error "[$id] questions.json: cannot read"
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
