#!/usr/bin/env bash
#
# STRATEGY=package: software that APT installs from the native, ppa and apt sources.

if [[ -n "${__MP_STRATEGY_PACKAGE_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_STRATEGY_PACKAGE_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/pkg/dpkg.sh
source "$MP_LIB/pkg/dpkg.sh"

##
# package_detect <id> <registry_name>
#
# Checks whether every recorded package of a module is still installed. The record decides, not module.conf, so a
# changed answer or catalog entry does not matter (D22).
#
# Parameters:
#   id               Module ID, for errors.
#   registry_name    Associative array filled by registry_load.
#
# Returns:
#   1 when a package is not installed.
#   2 when no package is recorded or dpkg-query fails (logged).
#
package_detect() {
    local module_id="$1"
    local -n registry_ref="$2"

    local _package

    if [[ -z "${registry_ref[PACKAGE]:-}" ]]; then
        log_error "[$module_id] the registry entry has no PACKAGE"

        return 2
    fi

    while IFS= read -r _package; do
        dpkg_installed "$_package" || return $?
    done <<< "${registry_ref[PACKAGE]}"
}

##
# package_version <registry_name> <result_name>
#
# Finds the version of a module that is installed now: that of its first recorded package, as recorded in VERSION.
#
# Parameters:
#   registry_name    Associative array filled by registry_load.
#   result_name      Variable to fill; empty when the package is not installed.
#
# Returns:
#   1 when the package is not installed or none is recorded.
#   2 when dpkg-query fails (logged).
#
# shellcheck disable=SC2034 # result_ref fills the caller's variable
package_version() {
    local -n registry_ref="$1"
    local -n result_ref="$2"

    local _packages="${registry_ref[PACKAGE]:-}"

    result_ref=""
    [[ -n "$_packages" ]] || return 1

    dpkg_version "${_packages%%$'\n'*}" "$2"
}
