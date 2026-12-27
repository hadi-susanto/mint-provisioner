#!/usr/bin/env bash
#
# STRATEGY=package: software that APT installs from the native, ppa and apt sources.

if [[ -n "${__MP_STRATEGY_PACKAGE_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_STRATEGY_PACKAGE_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/registry.sh
source "$MP_LIB/core/registry.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/system.sh"
# shellcheck source=/dev/null
source "$MP_LIB/pkg/apt.sh"
# shellcheck source=/dev/null
source "$MP_LIB/pkg/apt-repo.sh"
# shellcheck source=lib/pkg/ppa.sh
source "$MP_LIB/pkg/ppa.sh"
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
# shellcheck disable=SC2034,SC2178 # result_ref fills the caller's variable
package_version() {
    local -n registry_ref="$1"
    local -n result_ref="$2"

    local _packages="${registry_ref[PACKAGE]:-}"

    result_ref=""
    [[ -n "$_packages" ]] || return 1

    dpkg_version "${_packages%%$'\n'*}" "$2"
}

##
# package_install <id> <config_name> <work_dir> <record_name>
#
# Adds the PPA or repository of a module, updates the package lists when needed, and installs the packages. After a
# failure, or when a later step of the module fails, the caller calls package_undo.
#
# Parameters:
#   id             Module ID.
#   config_name    Associative array filled by module_load, with the placeholders replaced.
#   work_dir       Work directory of the module.
#   record_name    Associative array that gets VERSION, PACKAGE, APT_SOURCE and APT_KEY for the registry. PACKAGE also
#                  names the packages of an earlier choice that are still installed (D77).
#
# Returns:
#   1 when a step fails (logged).
#
# shellcheck disable=SC2034,SC2178 # record_ref fills the caller's array
package_install() {
    local module_id="$1"
    local -n config_ref="$2"
    local _work_dir="$3"
    local -n record_ref="$4"

    local -A package_old=()
    local -a _packages=()
    local _package
    local package_found

    # Read first: a broken entry must not stop the module after the system has changed.
    if registry_exists "$module_id"; then
        registry_load "$module_id" package_old || return 1
    fi

    case "${config_ref[SOURCE]}" in
        ppa) ppa_add "$module_id" "${config_ref[PPA]}" "$_work_dir" "$4" || return 1 ;;
        apt) apt_repo_add "$module_id" "$2" "$_work_dir" "$4" || return 1 ;;
    esac

    apt_update_if_needed

    if [[ -n "${record_ref[APT_SOURCE]:-}" ]]; then
        apt_repo_check "$module_id" "${record_ref[APT_SOURCE]}" || return 1
    fi

    mapfile -t _packages <<< "${config_ref[PACKAGE]}"
    apt_install "$module_id" "${_packages[@]}" || return 1

    for _package in "${_packages[@]}"; do
        # APT also accepts the name of a virtual package, which detection would never find.
        if ! dpkg_version "$_package" package_found; then
            log_error "[$module_id] APT reported success, but the package $_package is not installed"

            return 1
        fi

        record_ref[VERSION]="${record_ref[VERSION]:-$package_found}"
    done

    record_ref[PACKAGE]="${config_ref[PACKAGE]}"
    __package_keep_old package_old "$4"
}

##
# package_undo <id> <work_dir>
#
# Puts back the PPA or repository that package_install added or replaced. Installed packages stay; the next install
# adopts them (D22).
#
# Parameters:
#   id          Module ID, for errors.
#   work_dir    The work directory given to package_install.
#
# Returns:
#   1 when a file cannot be put back (logged).
#
package_undo() {
    apt_repo_undo "$1" "$2"
}

##
# __package_keep_old <old_name> <record_name>
#
# Adds what an earlier install recorded and still exists: the packages, after the new ones, and the source file, when
# the new record has none.
#
# Returns:
#   1 when dpkg-query fails (logged).
#
# shellcheck disable=SC2178 # record_ref fills the caller's array
__package_keep_old() {
    local -n old_ref="$1"
    local -n record_ref="$2"

    local _package
    local _status
    local _source="${old_ref[APT_SOURCE]:-}"
    local _file

    while IFS= read -r _package; do
        if [[ -z "$_package" || $'\n'"${record_ref[PACKAGE]}"$'\n' == *$'\n'"$_package"$'\n'* ]]; then
            continue
        fi

        _status=0
        dpkg_installed "$_package" || _status=$?

        if (( _status > 1 )); then
            return 1
        fi

        if (( _status == 0 )); then
            record_ref[PACKAGE]+=$'\n'"$_package"
        fi
    done <<< "${old_ref[PACKAGE]:-}"

    if [[ -z "$_source" || -n "${record_ref[APT_SOURCE]:-}" ]]; then
        return 0
    fi

    _file="$(mp_system_path "$_source")" || return 1

    if [[ -e "$_file" ]]; then
        record_ref[APT_SOURCE]="$_source"
        record_ref[APT_KEY]="${old_ref[APT_KEY]:-}"
    fi
}
