#!/usr/bin/env bash
#
# Calls the functions of a module's STRATEGY. This is the only library that knows which strategies exist, so commands
# never name one. A new strategy is a library in lib/strategy/ and one line in each `case` here.

if [[ -n "${__MP_DISPATCH_STRATEGY_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_DISPATCH_STRATEGY_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/module.sh
source "$MP_LIB/core/module.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/registry.sh"
# shellcheck source=lib/strategy/package.sh
source "$MP_LIB/strategy/package.sh"

##
# strategy_check <id> <strategy>
#
# Checks that a strategy exists already. Not needed any more once all of them do (04), because module_load refuses
# unknown ones.
#
# Parameters:
#   id          Module ID, for errors.
#   strategy    Value of STRATEGY, from module.conf or the registry.
#
# Returns:
#   1 when the strategy is not supported yet (logged).
#
strategy_check() {
    case "$2" in
        package) ;;
        *)
            log_error "[$1] strategy $2 is not supported yet"

            return 1
            ;;
    esac
}

##
# strategy_check_change <id> <registry_name>
#
# Checks that the catalog still installs a recorded module with the same strategy. Otherwise installing over it would
# replace the record of the old files, and mp could never remove them (D98).
#
# Parameters:
#   id               ID of a module that module_load_all or resolve_load has loaded.
#   registry_name    Associative array filled by registry_load.
#
# Returns:
#   1 when the strategy changed (logged with what to do).
#
strategy_check_change() {
    local module_id="$1"
    local -n registry_ref="$2"

    if [[ "${registry_ref[STRATEGY]}" != "${MODULE_STRATEGY[$module_id]}" ]]; then
        log_error "[$module_id] was installed with strategy ${registry_ref[STRATEGY]}, but the catalog now uses" \
            "${MODULE_STRATEGY[$module_id]}; run 'mp remove $module_id', then 'mp install $module_id'"

        return 1
    fi
}

##
# strategy_detect <id> <registry_name>
#
# Checks whether what the registry recorded for a module is still installed, with the strategy recorded there.
#
# Parameters:
#   id               Module ID, for errors.
#   registry_name    Associative array filled by registry_load.
#
# Returns:
#   1 when it is not installed.
#   2 when that cannot be found out, or the strategy is not supported yet (logged).
#
strategy_detect() {
    local module_id="$1"
    local -n registry_ref="$2"

    strategy_check "$module_id" "${registry_ref[STRATEGY]}" || return 2

    case "${registry_ref[STRATEGY]}" in
        package) package_detect "$module_id" "$2" ;;
    esac
}

##
# strategy_version <registry_name> <result_name>
#
# Finds the version of a recorded module that is installed now. APT updates packages without mp, so it can differ from
# the recorded one; every other strategy has only the recorded one.
#
# Parameters:
#   registry_name    Associative array filled by registry_load.
#   result_name      Variable to fill; empty when the version is not known.
#
# Returns:
#   1 when the version is not known.
#   2 when it cannot be found out (logged).
#
# shellcheck disable=SC2034,SC2128,SC2178 # result_ref fills the caller's variable
strategy_version() {
    local -n registry_ref="$1"
    local -n result_ref="$2"

    case "${registry_ref[STRATEGY]}" in
        package) package_version "$1" "$2" ;;
        *)
            result_ref="${registry_ref[VERSION]:-}"
            [[ -n "$result_ref" ]]
            ;;
    esac
}

##
# strategy_install <id> <config_name> <work_dir> <record_name>
#
# Installs a module with the strategy of its module.conf. After a failure, or when a later step of the module fails, the
# caller calls strategy_undo.
#
# Parameters:
#   id             Module ID.
#   config_name    Associative array filled by module_load, with the placeholders replaced.
#   work_dir       Work directory of the module.
#   record_name    Associative array that gets what the strategy records in the registry, such as VERSION.
#
# Returns:
#   1 when a step fails, or the strategy is not supported yet (logged).
#
strategy_install() {
    local module_id="$1"
    local -n config_ref="$2"

    strategy_check "$module_id" "${config_ref[STRATEGY]}" || return 1

    case "${config_ref[STRATEGY]}" in
        package) package_install "$module_id" "$2" "$3" "$4" ;;
    esac
}

##
# strategy_upgrade <id> <registry_name> <work_dir> <record_name>
#
# Upgrades a recorded module with the strategy recorded in the registry; strategy_check_change has made sure that the
# catalog has the same one. After a failure, or when a later step of the module fails, the caller calls strategy_undo.
#
# Parameters:
#   id               Module ID.
#   registry_name    Associative array filled by registry_load.
#   work_dir         Work directory of the module.
#   record_name      Associative array that gets what the strategy records again, such as VERSION. It must not be the
#                    one of registry_name.
#
# Returns:
#   1 when a step fails, or the strategy is not supported yet (logged).
#
strategy_upgrade() {
    local module_id="$1"
    local -n registry_ref="$2"

    strategy_check "$module_id" "${registry_ref[STRATEGY]}" || return 1

    case "${registry_ref[STRATEGY]}" in
        package) package_upgrade "$module_id" "$2" "$3" "$4" ;;
    esac
}

##
# strategy_undo <id> <work_dir>
#
# Puts back what strategy_install or strategy_upgrade changed, as far as the strategy can. Does nothing for a strategy
# that is not supported yet, because nothing was changed then.
#
# Parameters:
#   id          ID of a module that module_load_all or resolve_load has loaded.
#   work_dir    The work directory given to strategy_install or strategy_upgrade.
#
# Returns:
#   1 when something cannot be put back (logged).
#
strategy_undo() {
    case "${MODULE_STRATEGY[$1]:-}" in
        package) package_undo "$1" "$2" ;;
    esac
}

##
# strategy_remove_plan <ids_name> <rows_name> [--purge]
#
# Fills what strategy_remove would do for each module, with the strategy recorded in the registry. Changes nothing.
#
# Parameters:
#   ids_name     Indexed array of recorded modules, all targets of this run.
#   rows_name    Associative array to fill, reset first: newline-joined "<item><TAB><detail>" rows, keyed by module ID.
#                Under "-" those that belong to no single module. A module that failed has no key.
#   --purge      Plans strategy_remove --purge.
#
# Returns:
#   1 when a module cannot be removed (logged). Every module is checked.
#   2 when an option is unknown.
#
# shellcheck disable=SC2034,SC2178 # rows_ref fills the caller's array, and the others are read through namerefs
strategy_remove_plan() {
    local -n ids_ref="$1"
    local -n rows_ref="$2"
    local _rows_name="$2"
    shift 2

    local -A plan_entry
    local -a plan_packages=()
    local module_id
    local _failed=0

    rows_ref=()

    for module_id in "${ids_ref[@]}"; do
        if ! registry_load "$module_id" plan_entry \
            || ! strategy_check "$module_id" "${plan_entry[STRATEGY]}"; then
            _failed=1
            continue
        fi

        rows_ref["$module_id"]=""

        case "${plan_entry[STRATEGY]}" in
            package) plan_packages+=("$module_id") ;;
        esac
    done

    if (( ${#plan_packages[@]} > 0 )); then
        package_remove_plan plan_packages "$_rows_name" "$@" || _failed=$?
    fi

    return "$_failed"
}

##
# strategy_remove <id> <registry_name> [--purge]
#
# Removes what the registry recorded for a module, with the strategy recorded there: the catalog may have another one by
# now, or no such module. Work that is already done is not an error.
#
# Parameters:
#   id               Module ID.
#   registry_name    Associative array filled by registry_load.
#   --purge          Also deletes the system configuration of the software.
#
# Returns:
#   1 when a step fails, or the strategy is not supported yet (logged).
#   2 when an option is unknown.
#
strategy_remove() {
    local module_id="$1"
    local -n registry_ref="$2"

    strategy_check "$module_id" "${registry_ref[STRATEGY]}" || return 1

    case "${registry_ref[STRATEGY]}" in
        package) package_remove "$module_id" "$2" "${@:3}" ;;
    esac
}
