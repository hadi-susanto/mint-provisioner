#!/usr/bin/env bash
set -euo pipefail

# mp list: the modules of the catalog, as a table or as --porcelain rows.

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/category.sh
source "$MP_LIB/core/category.sh"
# shellcheck source=lib/core/module.sh
source "$MP_LIB/core/module.sh"
# shellcheck source=lib/core/table.sh
source "$MP_LIB/core/table.sh"
# shellcheck source=lib/core/registry.sh
source "$MP_LIB/core/registry.sh"
# shellcheck source=lib/core/hooks.sh
source "$MP_LIB/core/hooks.sh"
# shellcheck source=lib/dispatch/plan.sh
source "$MP_LIB/dispatch/plan.sh"

##
# __parse_args <options_name> [arg...]
#
# Stores the filters in options[CATEGORY], options[TAG] and options[VENDOR] (empty when not given), and the switches in
# options[HELP], options[PORCELAIN] and options[INSTALLED] (1 or 0).
#
# Returns:
#   2 on an unknown option or argument, a filter given twice, or a filter value that is missing, empty or starts with -.
#
# shellcheck disable=SC2034 # options_ref fills the caller's array
__parse_args() {
    local -n options_ref="$1"
    shift

    local key

    options_ref=(
        [HELP]=0
        [PORCELAIN]=0
        [INSTALLED]=0
        [CATEGORY]=""
        [TAG]=""
        [VENDOR]=""
    )

    while (( $# > 0 )); do
        case "$1" in
            -h | --help)
                options_ref[HELP]=1
                ;;
            --porcelain)
                options_ref[PORCELAIN]=1
                ;;
            --installed)
                options_ref[INSTALLED]=1
                ;;
            --category | --tag | --vendor)
                key="${1#--}"
                key="${key^^}"

                if [[ -n "${options_ref[$key]}" ]]; then
                    log_error "Option $1 is given twice. Run 'mp help list' for usage."

                    return 2
                fi

                if (( $# < 2 )) || [[ -z "$2" || "$2" == -* ]]; then
                    log_error "Option $1 needs a value. Run 'mp help list' for usage."

                    return 2
                fi

                options_ref["$key"]="$2"
                shift
                ;;
            -*)
                log_error "Unknown option: $1. Run 'mp help list' for usage."

                return 2
                ;;
            *)
                log_error "Unexpected argument: $1. Run 'mp help list' for usage."

                return 2
                ;;
        esac

        shift
    done
}

# Returns 2 when the category filter names no category. An unknown tag or vendor just matches nothing.
__validate_options() {
    local -n valid_options_ref="$1"

    local category="${valid_options_ref[CATEGORY]}"

    if [[ -n "$category" ]] && ! category_exists "$category"; then
        log_error "unknown category: $category"

        return 2
    fi
}

# Returns 0 when a module passes every filter. Reads the MODULE_* arrays.
__matches() {
    local -n match_options_ref="$1"
    local id="$2"

    local category="${match_options_ref[CATEGORY]}"
    local tag="${match_options_ref[TAG]}"
    local vendor="${match_options_ref[VENDOR]}"

    [[ -z "$category" || "${MODULE_CATEGORY[$id]}" == "$category" ]] || return 1
    [[ -z "$vendor" || "${MODULE_VENDOR[$id]}" == "$vendor" ]] || return 1
    [[ -z "$tag" || $'\n'"${MODULE_TAGS[$id]}"$'\n' == *$'\n'"$tag"$'\n'* ]]
}

##
# __keep_installed <matched_name> <all_name>
#
# Removes the modules that are not installed. Only those with a registry entry or an installed.sh are checked. A
# recorded module that left the catalog is a warning.
#
# Parameters:
#   matched_name    Indexed array of module IDs, changed in place.
#   all_name        Indexed array of every module ID of the catalog, valid or not.
#
# Returns:
#   1 when there is no state directory, or a module could not be checked (logged); that module is removed too.
#
__keep_installed() {
    local -n keep_ids_ref="$1"
    local -n keep_all_ref="$2"

    local -a recorded
    local -a kept=()
    local -A is_recorded=()
    local -A is_known=()
    local id
    local detected
    local failed=0

    registry_ids recorded || return $?

    for id in "${keep_all_ref[@]}"; do
        is_known[$id]=1
    done

    for id in "${recorded[@]}"; do
        is_recorded[$id]=1

        if [[ -z "${is_known[$id]:-}" ]]; then
            log_warn "[$id] is recorded as installed but is not in the catalog; 'mp remove $id' removes it"
        fi
    done

    for id in "${keep_ids_ref[@]}"; do
        if [[ -z "${is_recorded[$id]:-}" ]] && ! hook_exists "$id" installed.sh; then
            continue
        fi

        detected=0
        plan_detect "$id" || detected=$?

        if (( detected == 0 )); then
            kept+=("$id")
        elif (( detected > 1 )); then
            failed=1
        fi
    done

    keep_ids_ref=("${kept[@]}")

    return "$failed"
}

# Prints the --porcelain row of one module. Columns are only ever appended (D9); an empty one is - (D51).
__print_porcelain_row() {
    local id="$1"

    local vendor="${MODULE_VENDOR[$id]}"
    local tags="${MODULE_TAGS[$id]//$'\n'/,}"
    local aliases="${MODULE_ALIASES[$id]//$'\n'/,}"

    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$id" "${MODULE_CATEGORY[$id]}" "${MODULE_NAME[$id]}" "${vendor:--}" "${tags:--}" "${aliases:--}" \
        "${MODULE_SOURCE[$id]}" "${MODULE_STRATEGY[$id]}" "${MODULE_DESCRIPTION[$id]}"
}

# shellcheck disable=SC2034 # the arrays are filled and read through namerefs
main() {
    local -A options
    local -a categories
    local -a valid
    local -a invalid
    local -a all
    local -a matched=()
    local -a rows=($'ID\tNAME\tCATEGORY')
    local id
    local status=0

    __parse_args options "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$MP_CMD/help.sh" list
    fi

    # Listing the categories first makes a bad MP_CATEGORIES one error, not one per module.
    category_ids categories || return $?
    __validate_options options || return $?
    module_load_all valid invalid || return $?

    for id in "${valid[@]}"; do
        if __matches options "$id"; then
            matched+=("$id")
        fi
    done

    if (( ${#invalid[@]} > 0 )); then
        status=1
    fi

    if (( options[INSTALLED] )); then
        trap hook_cleanup EXIT
        all=("${valid[@]}" "${invalid[@]}")
        __keep_installed matched all || status=1
    fi

    if (( options[PORCELAIN] )); then
        for id in "${matched[@]}"; do
            __print_porcelain_row "$id"
        done
    else
        for id in "${matched[@]}"; do
            rows+=("$id"$'\t'"${MODULE_NAME[$id]}"$'\t'"${MODULE_CATEGORY[$id]}")
        done

        table_render rows
    fi

    return "$status"
}

main "$@"
