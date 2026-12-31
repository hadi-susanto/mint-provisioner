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
# shellcheck source=lib/dispatch/detect.sh
source "$MP_LIB/dispatch/detect.sh"

##
# __parse_args <options_name> [arg...]
#
# Stores the filters in options[CATEGORY], options[TAG] and options[VENDOR] (empty when not given), and the switches in
# options[HELP], options[PORCELAIN] and options[INSTALLED] (1 or 0).
#
# Returns:
#   2 on an unknown option or argument, a filter given twice, or a filter value that is missing, empty or starts with -.
#
# shellcheck disable=SC2034,SC2153 # options_ref fills the caller's array
__parse_args() {
    local -n options_ref="$1"
    shift

    local _key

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
                _key="${1#--}"
                _key="${_key^^}"

                if [[ -n "${options_ref[$_key]}" ]]; then
                    log_error "Option $1 is given twice. Run 'mp help list' for usage."

                    return 2
                fi

                if (( $# < 2 )) || [[ -z "$2" || "$2" == -* ]]; then
                    log_error "Option $1 needs a value. Run 'mp help list' for usage."

                    return 2
                fi

                options_ref["$_key"]="$2"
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
# shellcheck disable=SC2178 # options_ref is a nameref
__validate_options() {
    local -n options_ref="$1"

    local _category="${options_ref[CATEGORY]}"

    if [[ -n "$_category" ]] && ! category_exists "$_category"; then
        log_error "unknown category: $_category"

        return 2
    fi
}

# Returns 0 when a module passes every filter. Reads the MODULE_* arrays.
# shellcheck disable=SC2178 # options_ref is a nameref
__matches() {
    local -n options_ref="$1"
    local module_id="$2"

    local _category="${options_ref[CATEGORY]}"
    local _tag="${options_ref[TAG]}"
    local _vendor="${options_ref[VENDOR]}"

    [[ -z "$_category" || "${MODULE_CATEGORY[$module_id]}" == "$_category" ]] || return 1
    [[ -z "$_vendor" || "${MODULE_VENDOR[$module_id]}" == "$_vendor" ]] || return 1
    [[ -z "$_tag" || $'\n'"${MODULE_TAGS[$module_id]}"$'\n' == *$'\n'"$_tag"$'\n'* ]]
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
# shellcheck disable=SC2178 # ids_ref and all_ref are namerefs
__keep_installed() {
    local -n ids_ref="$1"
    local -n all_ref="$2"

    local -a keep_recorded
    local -a _kept=()
    local -A _is_recorded=()
    local -A _is_known=()
    local module_id
    local _detected
    local _failed=0

    registry_ids keep_recorded || return $?

    for module_id in "${all_ref[@]}"; do
        _is_known[$module_id]=1
    done

    for module_id in "${keep_recorded[@]}"; do
        _is_recorded[$module_id]=1

        if [[ -z "${_is_known[$module_id]:-}" ]]; then
            log_warn "[$module_id] is recorded as installed but is not in the catalog;" \
                "'mp remove $module_id' removes it"
        fi
    done

    for module_id in "${ids_ref[@]}"; do
        if [[ -z "${_is_recorded[$module_id]:-}" ]] && ! hook_exists "$module_id" installed.sh; then
            continue
        fi

        _detected=0
        detect_module "$module_id" || _detected=$?

        if (( _detected == 0 )); then
            _kept+=("$module_id")
        elif (( _detected > 1 )); then
            _failed=1
        fi
    done

    ids_ref=("${_kept[@]}")

    return "$_failed"
}

# Prints the --porcelain row of one module. Columns are only ever appended (D9); an empty one is - (D51).
__print_porcelain_row() {
    local module_id="$1"

    local vendor="${MODULE_VENDOR[$module_id]}"
    local tags="${MODULE_TAGS[$module_id]//$'\n'/,}"
    local aliases="${MODULE_ALIASES[$module_id]//$'\n'/,}"

    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$module_id" "${MODULE_CATEGORY[$module_id]}" "${MODULE_NAME[$module_id]}" "${vendor:--}" "${tags:--}" \
        "${aliases:--}" "${MODULE_SOURCE[$module_id]}" "${MODULE_STRATEGY[$module_id]}" \
        "${MODULE_DESCRIPTION[$module_id]}"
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
    local module_id
    local status=0

    __parse_args options "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$MP_CMD/help.sh" list
    fi

    # Listing the categories first makes a bad MP_CATEGORIES one error, not one per module.
    category_ids categories || return $?
    __validate_options options || return $?
    module_load_all valid invalid || return $?

    for module_id in "${valid[@]}"; do
        if __matches options "$module_id"; then
            matched+=("$module_id")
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
        for module_id in "${matched[@]}"; do
            __print_porcelain_row "$module_id"
        done
    else
        for module_id in "${matched[@]}"; do
            rows+=("$module_id"$'\t'"${MODULE_NAME[$module_id]}"$'\t'"${MODULE_CATEGORY[$module_id]}")
        done

        table_render rows
    fi

    return "$status"
}

main "$@"
