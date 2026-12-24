#!/usr/bin/env bash
#
# Resolves command arguments to module IDs, and loads those modules. Only IDs and aliases resolve; anything else, a
# category name included, is "module not found" (D7).

if [[ -n "${__MP_CORE_RESOLVER_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_RESOLVER_LOADED=1

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/id.sh
source "$MP_LIB/core/id.sh"
# shellcheck source=lib/core/module.sh
source "$MP_LIB/core/module.sh"
# shellcheck source=lib/core/questions.sh
source "$MP_LIB/core/questions.sh"

##
# resolve_targets <ids_name> <invalid_name> <arg>...
#
# Resolves each argument, an exact module ID or an alias of a valid module, to a module ID. An ID resolves even when
# its module is invalid; invalid_name then lists it, because loading it again does not always fail (alias collisions
# are only found across the catalog). Calls module_load_all, so every invalid module of the catalog is logged and the
# MODULE_* arrays stay filled for the caller. Every argument is checked before returning.
#
# Parameters:
#   ids_name        Indexed array to fill with the module IDs, in argument order, without duplicates.
#   invalid_name    Indexed array to fill with the IDs of ids_name whose module is invalid, in the same order.
#   arg             Module ID or alias.
#
# Returns:
#   1 when MP_MODULES is not set.
#   2 when any argument is not a module ID or alias (each logged as "module not found: <arg>").
#
# shellcheck disable=SC2034 # the namerefs fill the caller's arrays; the module lists are filled by namerefs
resolve_targets() {
    local -n resolve_ids_ref="$1"
    local -n resolve_bad_ref="$2"
    shift 2

    local -a resolve_valid
    local -a resolve_invalid
    local -a resolve_aliases
    local -A resolve_index=()
    local -A resolve_seen=()
    local -A resolve_is_invalid=()
    local resolve_each
    local resolve_alias
    local resolve_target
    local resolve_failed=0

    resolve_ids_ref=()
    resolve_bad_ref=()

    module_load_all resolve_valid resolve_invalid || return $?

    for resolve_each in "${resolve_valid[@]}" "${resolve_invalid[@]}"; do
        resolve_index[$resolve_each]="$resolve_each"
    done

    for resolve_each in "${resolve_invalid[@]}"; do
        resolve_is_invalid["$resolve_each"]=1
    done

    for resolve_each in "${resolve_valid[@]}"; do
        if [[ -z "${MODULE_ALIASES[$resolve_each]}" ]]; then
            continue
        fi

        mapfile -t resolve_aliases <<< "${MODULE_ALIASES[$resolve_each]}"

        for resolve_alias in "${resolve_aliases[@]}"; do
            resolve_index[$resolve_alias]="$resolve_each"
        done
    done

    for resolve_each in "$@"; do
        # Every ID and alias is a valid ID, so anything else is not found; this also keeps "@" or "" out of the
        # subscripts.
        if ! id_is_valid "$resolve_each" || [[ -z "${resolve_index[$resolve_each]+set}" ]]; then
            log_error "module not found: $resolve_each"
            resolve_failed=1
            continue
        fi

        resolve_target="${resolve_index[$resolve_each]}"

        if [[ -z "${resolve_seen[$resolve_target]:-}" ]]; then
            resolve_seen[$resolve_target]=1
            resolve_ids_ref+=("$resolve_target")

            if [[ -n "${resolve_is_invalid[$resolve_target]:-}" ]]; then
                resolve_bad_ref+=("$resolve_target")
            fi
        fi
    done

    if (( resolve_failed )); then
        return 2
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
    local -n resolve_ids_ref="$1"
    local -n resolve_bad_ref="$2"
    local -n resolve_loaded_ref="$3"

    local -A resolve_config
    local -A resolve_is_invalid=()
    local resolve_each
    local resolve_failed=0

    resolve_loaded_ref=()

    for resolve_each in "${resolve_bad_ref[@]}"; do
        resolve_is_invalid[$resolve_each]=1
    done

    for resolve_each in "${resolve_ids_ref[@]}"; do
        if [[ -n "${resolve_is_invalid[$resolve_each]:-}" ]] \
            || ! module_load "$resolve_each" resolve_config \
            || ! questions_load "$resolve_each" \
            || ! questions_check_placeholders "$resolve_each" resolve_config; then
            resolve_failed=1
            continue
        fi

        resolve_loaded_ref+=("$resolve_each")
    done

    return "$resolve_failed"
}
