#!/usr/bin/env bash
set -euo pipefail

# mp plan: what mp install would do with the same arguments, as a table or as --porcelain rows.

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/category.sh"
# shellcheck source=lib/core/resolver.sh
source "$MP_LIB/core/resolver.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/hooks.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/answers.sh"
# shellcheck source=lib/dispatch/plan.sh
source "$MP_LIB/dispatch/plan.sh"

##
# __parse_args <options_name> <args_name> <sets_name> <secrets_name> [arg...]
#
# Stores the switches in options[HELP], options[FORCE] and options[PORCELAIN] (1 or 0), the file in options[FILE] (empty
# when not given), the targets in args, and the --set and --set-file values, which may repeat, in sets and secrets.
#
# Returns:
#   2 on an unknown option, --answers given twice, or a value that is missing, empty or starts with -.
#
# shellcheck disable=SC2034,SC2153 # the namerefs fill the caller's arrays
__parse_args() {
    local -n options_ref="$1"
    local -n args_ref="$2"
    local -n sets_ref="$3"
    local -n secrets_ref="$4"
    shift 4

    options_ref=(
        [HELP]=0
        [FORCE]=0
        [PORCELAIN]=0
        [FILE]=""
    )

    args_ref=()
    sets_ref=()
    secrets_ref=()

    while (( $# > 0 )); do
        case "$1" in
            -h | --help)
                options_ref[HELP]=1
                ;;
            --force)
                options_ref[FORCE]=1
                ;;
            --porcelain)
                options_ref[PORCELAIN]=1
                ;;
            --answers | --set | --set-file)
                if [[ "$1" == "--answers" && -n "${options_ref[FILE]}" ]]; then
                    log_error "Option $1 is given twice. Run 'mp help plan' for usage."

                    return 2
                fi

                if (( $# < 2 )) || [[ -z "$2" || "$2" == -* ]]; then
                    log_error "Option $1 needs a value. Run 'mp help plan' for usage."

                    return 2
                fi

                case "$1" in
                    --answers) options_ref[FILE]="$2" ;;
                    --set) sets_ref+=("$2") ;;
                    --set-file) secrets_ref+=("$2") ;;
                esac

                shift
                ;;
            -*)
                log_error "Unknown option: $1. Run 'mp help plan' for usage."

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
        log_error "No module given. Run 'mp help plan' for usage."

        return 2
    fi
}

# shellcheck disable=SC2034 # the arrays are filled and read through namerefs
main() {
    local -A options
    local -a args
    local -a sets
    local -a secrets
    local -a categories
    local -a ids
    local -a invalid
    local -a loaded
    local -A given=()
    local -a build_args=()
    local -a print_args=()
    local text
    local status=0

    __parse_args options args sets secrets "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$MP_CMD/help.sh" plan
    fi

    __validate_options args || return $?

    # Listing the categories first makes a bad MP_CATEGORIES one error, not one per module.
    category_ids categories || return $?
    resolve_targets ids invalid "${args[@]}" || return $?
    trap hook_cleanup EXIT
    resolve_load ids invalid loaded || status=1

    # One answers file can serve many commands, so it may hold a target that did not load. The options may not (D70).
    if [[ -n "${options[FILE]}" ]]; then
        answers_read_file "${options[FILE]}" loaded given || return $?
    fi

    for text in "${sets[@]}"; do
        answers_read_set "$text" ids given || return $?
    done

    for text in "${secrets[@]}"; do
        answers_read_secret "$text" ids given || return $?
    done

    if (( options[FORCE] )); then
        build_args+=(--force)
    fi

    if (( options[PORCELAIN] )); then
        print_args+=(--porcelain)
    fi

    plan_build loaded given "${build_args[@]}" || status=1
    plan_print "${print_args[@]}" || status=1

    return "$status"
}

main "$@"
