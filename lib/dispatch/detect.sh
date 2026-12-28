#!/usr/bin/env bash
#
# Whether a module is installed. Apart from plan.sh, so that source.sh can use it too.

if [[ -n "${__MP_DISPATCH_DETECT_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_DISPATCH_DETECT_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/registry.sh"
# shellcheck source=lib/core/hooks.sh
source "$MP_LIB/core/hooks.sh"
# shellcheck source=lib/dispatch/strategy.sh
source "$MP_LIB/dispatch/strategy.sh"

##
# detect_module <id>
#
# Checks whether a module is installed: by its installed.sh when it has one, else by its registry entry and the
# strategy recorded there. Call it in the shell whose EXIT trap runs hook_cleanup.
#
# Parameters:
#   id    Module ID.
#
# Returns:
#   1 when the module is not installed.
#   2 when that cannot be found out (logged).
#
detect_module() {
    local module_id="$1"

    # shellcheck disable=SC2034 # filled and read through namerefs
    local -A registry

    if hook_exists "$module_id" installed.sh; then
        __detect_run_installed "$module_id"

        return $?
    fi

    registry_exists "$module_id" || return 1
    registry_load "$module_id" registry || return 2

    strategy_detect "$module_id" registry
}

# Runs installed.sh and returns 0, 1 or 2 as detect_module does. It gets no answers, because reading them needs jq
# (D74), and its output goes to stderr, because stdout may be --porcelain.
__detect_run_installed() {
    local module_id="$1"

    # shellcheck disable=SC2034 # filled and read through namerefs
    local -A env
    local status=0

    hook_env "$module_id" detect env || return 2
    hook_run "$module_id" installed.sh env >&2 || status=$?

    if (( status > 1 )); then
        log_error "[$module_id] installed.sh failed with status $status"

        return 2
    fi

    return "$status"
}
