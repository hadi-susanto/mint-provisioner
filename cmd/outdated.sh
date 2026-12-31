#!/usr/bin/env bash
set -euo pipefail

# mp outdated: the installed and the latest version of recorded modules, as a table or as --porcelain rows of the
# outdated ones.

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/category.sh
source "$MP_LIB/core/category.sh"
# shellcheck source=lib/core/resolver.sh
source "$MP_LIB/core/resolver.sh"
# shellcheck source=lib/core/table.sh
source "$MP_LIB/core/table.sh"
# shellcheck source=lib/core/hooks.sh
source "$MP_LIB/core/hooks.sh"
# shellcheck source=lib/dispatch/source.sh
source "$MP_LIB/dispatch/source.sh"

##
# __parse_args <options_name> <args_name> [arg...]
#
# Stores the switches in options[HELP] and options[PORCELAIN] (1 or 0), the number of lookups at the same time in
# options[JOBS] (empty for the default), and the targets in args.
#
# Returns:
#   2 on an unknown option, or a number that is not valid.
#
# shellcheck disable=SC2034,SC2153 # options_ref and args_ref fill the caller's arrays
__parse_args() {
    local -n options_ref="$1"
    local -n args_ref="$2"
    shift 2

    options_ref=(
        [HELP]=0
        [PORCELAIN]=0
        [JOBS]=""
    )

    args_ref=()

    while (( $# > 0 )); do
        case "$1" in
            -h | --help)
                options_ref[HELP]=1
                ;;
            --porcelain)
                options_ref[PORCELAIN]=1
                ;;
            --jobs)
                if [[ ! "${2:-}" =~ ^[1-9][0-9]?$ ]] || (( $2 > SOURCE_MAX_JOBS )); then
                    log_error "--jobs needs a number from 1 to $SOURCE_MAX_JOBS. Run 'mp help outdated' for usage."

                    return 2
                fi

                options_ref[JOBS]="$2"
                shift
                ;;
            -*)
                log_error "Unknown option: $1. Run 'mp help outdated' for usage."

                return 2
                ;;
            *)
                args_ref+=("$1")
                ;;
        esac

        shift
    done
}

# Prints one id<TAB>installed<TAB>latest row per outdated module. New columns are only ever appended (D9).
__print_porcelain() {
    local module_id

    for module_id in "$@"; do
        if [[ "${SOURCE_STATE[$module_id]:-}" == "outdated" ]]; then
            printf '%s\t%s\t%s\n' "$module_id" "${SOURCE_INSTALLED[$module_id]}" "${SOURCE_LATEST[$module_id]}"
        fi
    done
}

# Prints the table of the installed modules; nothing when there are none. A module without a state did not load.
__print_table() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a rows=($'ID\tINSTALLED\tLATEST\tSTATE')
    local module_id
    local installed
    local latest
    local state

    for module_id in "$@"; do
        installed="${SOURCE_INSTALLED[$module_id]:-}"
        latest="${SOURCE_LATEST[$module_id]:-}"
        state="${SOURCE_STATE[$module_id]:-error}"

        if [[ "$state" != "missing" ]]; then
            rows+=("$module_id"$'\t'"${installed:--}"$'\t'"${latest:--}"$'\t'"$state")
        fi
    done

    if (( ${#rows[@]} > 1 )); then
        table_render rows
    fi
}

# shellcheck disable=SC2034 # the arrays are filled and read through namerefs
main() {
    local -A options
    local -a args
    local -a categories
    local -a ids
    local -a invalid
    local -a valid=()
    local -A is_invalid=()
    local -a find_args=()
    local module_id
    local missing_text
    local status=0

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$MP_CMD/help.sh" outdated
    fi

    # Listing the categories first makes a bad MP_CATEGORIES one error, not one per module.
    category_ids categories || return $?

    if (( ${#args[@]} > 0 )); then
        resolve_targets ids invalid "${args[@]}" || return $?
    else
        resolve_recorded ids invalid || return $?
    fi

    if (( ${#ids[@]} == 0 )); then
        log_info "no module is installed with mp"

        return 0
    fi

    trap 'source_cleanup; hook_cleanup' EXIT

    # Without this trap, Bash goes on with the next module when a program turns Ctrl-C into a normal exit status. It
    # ignores further signals first: one that arrives before the EXIT trap starts would end mp without a cleanup.
    trap 'trap "" INT; exit 130' INT

    # Their problems are logged already.
    for module_id in "${invalid[@]}"; do
        is_invalid[$module_id]=1
        status=1
    done

    for module_id in "${ids[@]}"; do
        if [[ -z "${is_invalid[$module_id]:-}" ]]; then
            valid+=("$module_id")
        fi
    done

    if [[ -n "${options[JOBS]}" ]]; then
        find_args=(--jobs "${options[JOBS]}")
    fi

    source_find_states valid "${find_args[@]}" || status=1

    for module_id in "${valid[@]}"; do
        if [[ "${SOURCE_STATE[$module_id]}" != "missing" ]]; then
            continue
        fi

        if source_explain_missing "$module_id" missing_text; then
            log_warn "[$module_id] $missing_text"
        else
            status=1
        fi
    done

    if (( options[PORCELAIN] )); then
        __print_porcelain "${ids[@]}"
    else
        __print_table "${ids[@]}"
    fi

    return "$status"
}

main "$@"
