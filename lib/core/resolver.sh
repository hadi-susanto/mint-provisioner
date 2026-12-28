#!/usr/bin/env bash
#
# Resolves command arguments to module IDs, and loads those modules. Only IDs and aliases resolve; anything else, a
# category name included, is "module not found" (D7).

if [[ -n "${__MP_CORE_RESOLVER_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_RESOLVER_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/id.sh"
# shellcheck source=lib/core/module.sh
source "$MP_LIB/core/module.sh"
# shellcheck source=lib/core/questions.sh
source "$MP_LIB/core/questions.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/registry.sh"

##
# resolve_targets <ids_name> <invalid_name> [--recorded] <arg>...
#
# Resolves each argument, an exact module ID or an alias of a valid module, to a module ID. An ID resolves even when
# its module is invalid; invalid_name then lists it, because loading it again does not always fail (alias collisions
# are only found across the catalog). Calls module_load_all, so every invalid module of the catalog is logged and the
# MODULE_* arrays stay filled for the caller. Every argument is checked before returning.
#
# Parameters:
#   ids_name        Indexed array to fill with the module IDs, in argument order, without duplicates.
#   invalid_name    Indexed array to fill with the IDs of ids_name whose module is invalid, in the same order.
#   --recorded      An argument that is a recorded ID resolves to itself, before any alias. A recorded module that left
#                   the catalog is found this way, and is not listed in invalid_name (D64).
#   arg             Module ID or alias.
#
# Returns:
#   1 when MP_MODULES is not set.
#   2 when any argument is not a module ID or alias (each logged as "module not found: <arg>").
#
# shellcheck disable=SC2034,SC2178 # the namerefs fill the caller's arrays; the module lists are filled by namerefs
resolve_targets() {
    local -n ids_ref="$1"
    local -n invalid_ref="$2"
    shift 2

    local -a resolve_valid
    local -a resolve_invalid
    local -a _aliases
    local -A _index=()
    local -A _seen=()
    local -A _is_invalid=()
    local _each
    local _alias
    local module_id
    local _recorded=0
    local _failed=0

    ids_ref=()
    invalid_ref=()

    if [[ "${1:-}" == "--recorded" ]]; then
        _recorded=1
        shift
    fi

    module_load_all resolve_valid resolve_invalid || return $?

    for _each in "${resolve_valid[@]}" "${resolve_invalid[@]}"; do
        _index[$_each]="$_each"
    done

    for _each in "${resolve_invalid[@]}"; do
        _is_invalid["$_each"]=1
    done

    for _each in "${resolve_valid[@]}"; do
        if [[ -z "${MODULE_ALIASES[$_each]}" ]]; then
            continue
        fi

        mapfile -t _aliases <<< "${MODULE_ALIASES[$_each]}"

        for _alias in "${_aliases[@]}"; do
            _index[$_alias]="$_each"
        done
    done

    for _each in "$@"; do
        if (( _recorded )) && registry_exists "$_each"; then
            _index[$_each]="$_each"
        fi

        # Every ID and alias is a valid ID, so anything else is not found; this also keeps "@" or "" out of the
        # subscripts.
        if ! id_is_valid "$_each" || [[ -z "${_index[$_each]+set}" ]]; then
            log_error "module not found: $_each"
            _failed=1
            continue
        fi

        module_id="${_index[$_each]}"

        if [[ -z "${_seen[$module_id]:-}" ]]; then
            _seen[$module_id]=1
            ids_ref+=("$module_id")

            if [[ -n "${_is_invalid[$module_id]:-}" ]]; then
                invalid_ref+=("$module_id")
            fi
        fi
    done

    if (( _failed )); then
        return 2
    fi
}

##
# resolve_recorded <ids_name> <invalid_name>
#
# Resolves every recorded module, for a command without arguments. One that left the catalog is left out with a warning.
# Calls resolve_targets, unless nothing is recorded.
#
# Parameters:
#   ids_name        Indexed array to fill with the module IDs, in byte order.
#   invalid_name    As for resolve_targets.
#
# Returns:
#   1 when MP_MODULES is not set or is not a folder, or there is no state directory.
#
# shellcheck disable=SC2034,SC2178 # the namerefs fill the caller's arrays
resolve_recorded() {
    local -n ids_ref="$1"
    local -n invalid_ref="$2"

    local -a resolve_catalog
    local -a resolve_records
    local -a _kept=()
    local -A _is_known=()
    local module_id

    ids_ref=()
    invalid_ref=()
    module_ids resolve_catalog || return $?
    registry_ids resolve_records || return $?

    for module_id in "${resolve_catalog[@]}"; do
        _is_known[$module_id]=1
    done

    for module_id in "${resolve_records[@]}"; do
        if [[ -n "${_is_known[$module_id]:-}" ]]; then
            _kept+=("$module_id")
        else
            log_warn "[$module_id] is recorded as installed but is not in the catalog;" \
                "'mp remove $module_id' removes it"
        fi
    done

    if (( ${#_kept[@]} > 0 )); then
        resolve_targets "$1" "$2" "${_kept[@]}"
    fi
}

##
# resolve_load <ids_name> <invalid_name> <loaded_name>
#
# Loads module.conf and the questions of each target, and checks the placeholders, so every later step can rely on them.
#
# Parameters:
#   ids_name        Indexed array filled by resolve_targets.
#   invalid_name    Indexed array filled by resolve_targets.
#   loaded_name     Indexed array to fill, reset first, with the targets that loaded, in the same order.
#
# Returns:
#   1 when a target did not load (logged).
#
# shellcheck disable=SC2034,SC2178 # resolve_config is filled and read through namerefs, and the others are namerefs
resolve_load() {
    local -n ids_ref="$1"
    local -n invalid_ref="$2"
    local -n loaded_ref="$3"

    local -A resolve_config
    local -A _is_invalid=()
    local module_id
    local _failed=0

    loaded_ref=()

    for module_id in "${invalid_ref[@]}"; do
        _is_invalid[$module_id]=1
    done

    for module_id in "${ids_ref[@]}"; do
        if [[ -n "${_is_invalid[$module_id]:-}" ]] \
            || ! module_load "$module_id" resolve_config \
            || ! questions_load "$module_id" \
            || ! questions_check_placeholders "$module_id" resolve_config; then
            _failed=1
            continue
        fi

        loaded_ref+=("$module_id")
    done

    return "$_failed"
}
