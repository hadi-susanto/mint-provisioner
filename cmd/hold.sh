#!/usr/bin/env bash
set -euo pipefail

# mp hold and mp unhold: keep modules at their version, or end that. The router gives the action as the first argument.
# Both use only the registry, so a module that left the catalog or is broken there works too. Every target is checked
# before anything changes (D89). There is no confirmation, because the other command takes the change back.

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/category.sh
source "$MP_LIB/core/category.sh"
# shellcheck source=lib/core/resolver.sh
source "$MP_LIB/core/resolver.sh"
# shellcheck source=lib/core/registry.sh
source "$MP_LIB/core/registry.sh"
# shellcheck source=lib/core/hooks.sh
source "$MP_LIB/core/hooks.sh"
# shellcheck source=lib/core/lock.sh
source "$MP_LIB/core/lock.sh"
# shellcheck source=lib/core/sudo.sh
source "$MP_LIB/core/sudo.sh"
# shellcheck source=lib/core/report.sh
source "$MP_LIB/core/report.sh"
# shellcheck source=lib/dispatch/strategy.sh
source "$MP_LIB/dispatch/strategy.sh"
# shellcheck source=lib/dispatch/detect.sh
source "$MP_LIB/dispatch/detect.sh"
# shellcheck source=lib/dispatch/source.sh
source "$MP_LIB/dispatch/source.sh"

##
# __parse_args <options_name> <args_name> <hold|unhold> [arg...]
#
# Stores the action in options[CMD], the switch in options[HELP] (1 or 0), and the targets in args.
#
# Returns:
#   2 on an unknown action or option.
#
# shellcheck disable=SC2034 # the namerefs fill the caller's arrays
__parse_args() {
    local -n options_ref="$1"
    local -n args_ref="$2"
    shift 2

    options_ref=(
        [CMD]="${1:-}"
        [HELP]=0
    )

    args_ref=()

    if [[ "${options_ref[CMD]}" != @(hold|unhold) ]]; then
        log_error "hold.sh: expected hold or unhold"

        return 2
    fi

    shift

    while (( $# > 0 )); do
        case "$1" in
            -h | --help)
                options_ref[HELP]=1
                ;;
            -*)
                log_error "Unknown option: $1. Run 'mp help ${options_ref[CMD]}' for usage."

                return 2
                ;;
            *)
                args_ref+=("$1")
                ;;
        esac

        shift
    done
}

# Returns 2 when there is no target: __validate_options <options_name> <args_name>.
# shellcheck disable=SC2178 # the parameters are namerefs
__validate_options() {
    local -n options_ref="$1"
    local -n args_ref="$2"

    if (( ${#args_ref[@]} == 0 )); then
        log_error "No module given. Run 'mp help ${options_ref[CMD]}' for usage."

        return 2
    fi
}

# Runs from the EXIT trap.
__cleanup() {
    trap '' INT
    sudo_stop
    hook_cleanup
}

##
# __check_module <action> <id> <registry_name>
#
# Reads the registry entry of a module. For hold, the module must also be installed; unhold accepts one that is not
# (D124).
#
# Returns:
#   1 when the action is not possible (logged).
#
__check_module() {
    local action="$1"
    local module_id="$2"

    local missing_text
    local status=0

    if registry_exists "$module_id"; then
        registry_load "$module_id" "$3" || return 1

        # The registry entry is enough to end a hold (D124).
        if [[ "$action" == "unhold" ]]; then
            return 0
        fi

        detect_module "$module_id" || status=$?

        case "$status" in
            0) return 0 ;;
            1) ;; # Not installed any more: explained below.
            *) return 1 ;;
        esac
    fi

    if source_explain_missing "$module_id" missing_text; then
        log_error "[$module_id] $missing_text"
    fi

    return 1
}

##
# __check_targets <action> <ids_name> <changes_name>
#
# Checks every target, and keeps those that are not in the wanted state yet.
#
# Returns:
#   1 when a target has a problem (logged).
#
# shellcheck disable=SC2034,SC2178 # the arrays are filled and read through namerefs
__check_targets() {
    local _action="$1"
    local -n ids_ref="$2"
    local -n changes_ref="$3"

    local -A target_registry
    local module_id
    local _held
    local _failed=0

    changes_ref=()

    for module_id in "${ids_ref[@]}"; do
        if ! __check_module "$_action" "$module_id" target_registry; then
            _failed=1
            continue
        fi

        _held=0

        if strategy_held target_registry; then
            _held=1
        fi

        if [[ "$_action" == "hold" ]] && (( _held )); then
            log_info "[$module_id] is on hold already"
        elif [[ "$_action" == "unhold" ]] && (( ! _held )); then
            log_info "[$module_id] is not on hold"
        else
            changes_ref+=("$module_id")
        fi
    done

    return "$_failed"
}

# Checks whether the recorded strategy of a module needs sudo. Returns 1 when none does: __needs_sudo <id>...
__needs_sudo() {
    # shellcheck disable=SC2034 # filled through a nameref
    local -A registry
    local module_id

    for module_id in "$@"; do
        # A broken entry is reported when the module is changed.
        if registry_load "$module_id" registry 2>/dev/null && strategy_needs_sudo "${registry[STRATEGY]}"; then
            return 0
        fi
    done

    return 1
}

##
# __change_all <action> <id>...
#
# Changes the modules in the order of the arguments and prints the summary. One that fails does not stop the others.
#
# Returns:
#   1 when a module failed.
#
__change_all() {
    local action="$1"
    shift

    # shellcheck disable=SC2034 # filled and read through namerefs
    local -A registry
    local module_id
    local status
    local result="on hold"

    if [[ "$action" == "unhold" ]]; then
        result="not on hold any more"
    fi

    for module_id in "$@"; do
        # Read again, now that no other run can change it.
        if ! registry_load "$module_id" registry; then
            report_add "$module_id" FAILED --message "registry"
            continue
        fi

        status=0

        case "$action" in
            hold) strategy_hold "$module_id" registry || status=$? ;;
            unhold) strategy_unhold "$module_id" registry || status=$? ;;
        esac

        if (( status == 0 )); then
            report_add "$module_id" OK --message "$result"
        else
            report_add "$module_id" FAILED --message "$action"
        fi
    done

    report_print
}

# shellcheck disable=SC2034,SC2119 # the arrays are filled and read through namerefs, and sudo_start needs no arguments
main() {
    local -A options
    local -a args
    local -a categories
    local -a ids
    local -a invalid
    local -a changes

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$MP_CMD/help.sh" "${options[CMD]}"
    fi

    __validate_options options args || return $?
    sudo_refuse_root || return $?

    # Listing the categories first makes a bad MP_CATEGORIES one error, not one per module.
    category_ids categories || return $?
    resolve_targets ids invalid --recorded "${args[@]}" || return $?
    trap __cleanup EXIT

    # Without this trap, Bash goes on with the next module when a program turns Ctrl-C into a normal exit status. It
    # ignores further signals first: one that arrives before the EXIT trap starts would end mp without a cleanup.
    trap 'trap "" INT; exit 130' INT

    if ! __check_targets "${options[CMD]}" ids changes; then
        log_error "nothing was changed"

        return 1
    fi

    if (( ${#changes[@]} == 0 )); then
        return 0
    fi

    lock_acquire || return $?

    if __needs_sudo "${changes[@]}"; then
        sudo_start || return $?
    fi

    __change_all "${options[CMD]}" "${changes[@]}"
}

main "$@"
