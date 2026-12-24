#!/usr/bin/env bash
set -euo pipefail

# mp info: the module.conf and the questions of each target, as labelled lines or as --porcelain rows.

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/category.sh
source "$MP_LIB/core/category.sh"
# shellcheck source=lib/core/module.sh
source "$MP_LIB/core/module.sh"
# shellcheck source=lib/core/schema.sh
source "$MP_LIB/core/schema.sh"
# shellcheck source=lib/core/resolver.sh
source "$MP_LIB/core/resolver.sh"
# shellcheck source=lib/core/questions.sh
source "$MP_LIB/core/questions.sh"

# The common keys in display order, with their labels. The source and strategy keys follow, labelled with their own
# names. CATEGORY, which shows the category's name, is handled on its own.
readonly -a __INFO_KEYS=(NAME DESCRIPTION CATEGORY VENDOR HOMEPAGE ALIAS TAG CLI SOURCE STRATEGY UPDATE PURGE_PATH)
declare -rA __INFO_LABELS=(
    [NAME]="Name"
    [DESCRIPTION]="Description"
    [CATEGORY]="Category"
    [VENDOR]="Vendor"
    [HOMEPAGE]="Homepage"
    [ALIAS]="Aliases"
    [TAG]="Tags"
    [CLI]="CLI"
    [SOURCE]="Source"
    [STRATEGY]="Strategy"
    [UPDATE]="Update"
    [PURGE_PATH]="Purge paths"
)

##
# __parse_args <options_name> <args_name> [arg...]
#
# Stores the switches in options[HELP] and options[PORCELAIN] (1 or 0) and the targets in args.
#
# Returns:
#   2 on an unknown option.
#
# shellcheck disable=SC2034 # options_ref and args_ref fill the caller's arrays
__parse_args() {
    local -n options_ref="$1"
    local -n args_ref="$2"
    shift 2

    local arg

    options_ref=(
        [HELP]=0
        [PORCELAIN]=0
    )

    args_ref=()

    for arg in "$@"; do
        case "$arg" in
            -h | --help)
                options_ref[HELP]=1
                ;;
            --porcelain)
                options_ref[PORCELAIN]=1
                ;;
            -*)
                log_error "Unknown option: $arg. Run 'mp help info' for usage."

                return 2
                ;;
            *)
                args_ref+=("$arg")
                ;;
        esac
    done
}

# Returns 2 when there is no target.
__validate_options() {
    local -n valid_args_ref="$1"

    if (( ${#valid_args_ref[@]} == 0 )); then
        log_error "No module given. Run 'mp help info' for usage."

        return 2
    fi
}

# Prints the --porcelain rows of one module: id, key and value, keys in schema order, one row per value; then one
# QUESTION row per question.
__print_porcelain() {
    local id="$1"
    local -n porcelain_conf_ref="$2"

    local -a values
    local key
    local value

    schema_keys "${porcelain_conf_ref[SOURCE]}" "${porcelain_conf_ref[STRATEGY]}" || return $?

    for key in "${SCHEMA_ALLOWED[@]}"; do
        if [[ -z "${porcelain_conf_ref[$key]+set}" ]]; then
            continue
        fi

        mapfile -t values <<< "${porcelain_conf_ref[$key]}"

        for value in "${values[@]}"; do
            printf '%s\t%s\t%s\n' "$id" "$key" "$value"
        done
    done

    if [[ -n "${QUESTION_NAMES[$id]}" ]]; then
        while IFS= read -r value; do
            printf '%s\tQUESTION\t%s\n' "$id" "$value"
        done <<< "${QUESTION_NAMES[$id]}"
    fi
}

##
# __print_block <id> <conf_name>
#
# Prints one module as "Label: value" lines with aligned labels. Repeatable values are joined with ", " and absent keys
# are left out. A module with questions ends with their names and types.
#
# Returns:
#   1 when the category file does not load (logged); the category is then shown by its ID alone.
#
__print_block() {
    local id="$1"
    local -n block_conf_ref="$2"

    local -A category
    local -A shown=()
    local -a labels=("ID")
    local -a values=("$id")
    local -a ordered
    local key
    local label
    local value
    local index
    local width=0
    local status=0

    schema_keys "${block_conf_ref[SOURCE]}" "${block_conf_ref[STRATEGY]}" || return $?

    ordered=("${__INFO_KEYS[@]}")

    for key in "${__INFO_KEYS[@]}"; do
        shown[$key]=1
    done

    for key in "${SCHEMA_ALLOWED[@]}"; do
        if [[ -z "${shown[$key]:-}" ]]; then
            ordered+=("$key")
        fi
    done

    for key in "${ordered[@]}"; do
        if [[ -z "${block_conf_ref[$key]+set}" ]]; then
            continue
        fi

        value="${block_conf_ref[$key]//$'\n'/, }"

        if [[ "$key" == "CATEGORY" ]]; then
            if category_load "$value" category; then
                value="${category[NAME]} ($value)"
            else
                status=1
            fi
        fi

        labels+=("${__INFO_LABELS[$key]:-$key}")
        values+=("$value")
    done

    if [[ -n "${QUESTION_NAMES[$id]}" ]]; then
        value=""

        while IFS= read -r key; do
            value+="${value:+, }$key (${QUESTION_TYPE[$id.$key]})"
        done <<< "${QUESTION_NAMES[$id]}"

        labels+=("Questions")
        values+=("$value")
    fi

    for label in "${labels[@]}"; do
        if (( ${#label} > width )); then
            width=${#label}
        fi
    done

    for index in "${!labels[@]}"; do
        printf '%-*s %s\n' $(( width + 1 )) "${labels[index]}:" "${values[index]}"
    done

    return "$status"
}

# shellcheck disable=SC2034 # the arrays are filled and read through namerefs
main() {
    local -A options
    local -a args
    local -a categories
    local -a ids
    local -a invalid
    local -A is_invalid=()
    local -A conf
    local id
    local printed=0
    local status=0

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$MP_CMD/help.sh" info
    fi

    __validate_options args || return $?

    # Listing the categories first makes a bad MP_CATEGORIES one error, not one per module.
    category_ids categories || return $?
    resolve_targets ids invalid "${args[@]}" || return $?

    for id in "${invalid[@]}"; do
        is_invalid[$id]=1
    done

    for id in "${ids[@]}"; do
        if [[ -n "${is_invalid[$id]:-}" ]] || ! module_load "$id" conf || ! questions_load "$id"; then
            status=1
            continue
        fi

        if (( options[PORCELAIN] )); then
            __print_porcelain "$id" conf || status=1
            continue
        fi

        if (( printed )); then
            printf '\n'
        fi

        __print_block "$id" conf || status=1
        printed=1
    done

    return "$status"
}

main "$@"
