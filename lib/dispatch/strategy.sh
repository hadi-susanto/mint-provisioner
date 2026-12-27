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
# strategy_undo <id> <work_dir>
#
# Puts back what strategy_install changed, as far as the strategy can. Does nothing for a strategy that is not supported
# yet, because strategy_install changed nothing then.
#
# Parameters:
#   id          ID of a module that module_load_all or resolve_load has loaded.
#   work_dir    The work directory given to strategy_install.
#
# Returns:
#   1 when something cannot be put back (logged).
#
strategy_undo() {
    case "${MODULE_STRATEGY[$1]:-}" in
        package) package_undo "$1" "$2" ;;
    esac
}
