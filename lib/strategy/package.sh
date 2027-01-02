#!/usr/bin/env bash
#
# STRATEGY=package: software that APT installs from the native, ppa and apt sources.

if [[ -n "${__MP_STRATEGY_PACKAGE_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_STRATEGY_PACKAGE_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/registry.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/system.sh"
# shellcheck source=/dev/null
source "$MP_LIB/pkg/apt.sh"
# shellcheck source=/dev/null
source "$MP_LIB/pkg/apt-repo.sh"
# shellcheck source=/dev/null
source "$MP_LIB/pkg/ppa.sh"
# shellcheck source=/dev/null
source "$MP_LIB/pkg/dpkg.sh"

# 1 when __package_hint_autoremove has given its hint.
declare -g __PACKAGE_HINTED=0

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
# Finds the version of a module that is installed now: that of its first recorded package that is installed. Only an
# installed.sh can find a module without one of its packages.
#
# Parameters:
#   registry_name    Associative array filled by registry_load.
#   result_name      Variable to fill; empty when no package is installed.
#
# Returns:
#   1 when no recorded package is installed.
#   2 when dpkg-query fails (logged).
#
# shellcheck disable=SC2034,SC2178 # result_ref fills the caller's variable
package_version() {
    local -n registry_ref="$1"
    local -n result_ref="$2"

    local -a _packages
    local _package
    local _status

    result_ref=""
    mapfile -t _packages <<< "${registry_ref[PACKAGE]:-}"

    for _package in "${_packages[@]}"; do
        [[ -n "$_package" ]] || continue
        _status=0
        dpkg_version "$_package" "$2" || _status=$?
        (( _status == 1 )) || return "$_status"
    done

    return 1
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
    package_keep_old package_old "$4"
}

##
# package_keep_old <old_name> <record_name>
#
# Adds what an earlier install recorded and still exists: the packages, after the new ones, and the source file, when
# the new record has none.
#
# Parameters:
#   old_name       Associative array filled by registry_load before the install, or empty.
#   record_name    Associative array of the new record, with PACKAGE; added to.
#
# Returns:
#   1 when dpkg-query fails (logged).
#
# shellcheck disable=SC2178 # record_ref fills the caller's array
package_keep_old() {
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

##
# package_upgrade <id> <config_name> <work_dir> <record_name>
#
# Upgrades the recorded packages of a module that are installed, from the repository as installed. Does not update the
# package lists: that could install another version than the one that the user confirmed (D120).
#
# Parameters:
#   id             ID of a recorded module.
#   config_name    Not used: the registry entry decides, not module.conf.
#   work_dir       Work directory of the module; not used.
#   record_name    Associative array that gets VERSION for the registry.
#
# Returns:
#   1 when a step fails, or the registry entry cannot be read (logged).
#
# shellcheck disable=SC2034,SC2178 # record_ref fills the caller's array
package_upgrade() {
    local module_id="$1"
    local -n record_ref="$4"

    local -A package_entry
    local -a package_names
    local package_found

    registry_load "$module_id" package_entry || return 1
    __package_list_installed "$module_id" package_entry package_names || return 1
    apt_upgrade "$module_id" "${package_names[@]}" || return 1

    if ! package_version package_entry package_found; then
        log_error "[$module_id] APT reported success, but no recorded package is installed"

        return 1
    fi

    record_ref[VERSION]="$package_found"
}

##
# package_held <registry_name>
#
# Checks whether a module is on hold: when any of its recorded packages is (D123).
#
# Parameters:
#   registry_name    Associative array filled by registry_load.
#
# Returns:
#   1 when no recorded package is on hold.
#
package_held() {
    local -a package_names

    __package_list_held "$1" package_names
    (( ${#package_names[@]} > 0 ))
}

##
# package_hold <id> <registry_name>
#
# Puts every recorded package of a module that is installed on hold, with sudo.
#
# Parameters:
#   id               Module ID, for errors.
#   registry_name    Associative array filled by registry_load.
#
# Returns:
#   1 when a step fails, or no recorded package is installed (logged).
#
package_hold() {
    local module_id="$1"

    local -a package_names

    __package_list_installed "$module_id" "$2" package_names || return 1
    apt_hold "$module_id" "${package_names[@]}"
}

##
# package_unhold <id> <registry_name>
#
# Ends the hold of every recorded package of a module that has one, with sudo.
#
# Parameters:
#   id               Module ID, for errors.
#   registry_name    Associative array filled by registry_load.
#
# Returns:
#   1 when apt-mark fails (logged).
#
package_unhold() {
    local -a package_names

    __package_list_held "$2" package_names
    apt_unhold "$1" "${package_names[@]}"
}

##
# package_check_install <id> <config_name>
#
# Checks that no package that package_install would have to change is on hold, because APT refuses that (D119). One that
# has the newest version already is adopted (D22). Uses the package lists on disk.
#
# Parameters:
#   id             Module ID, for errors.
#   config_name    Associative array filled by module_load, with the placeholders replaced.
#
# Returns:
#   1 when a package on hold would change, or that cannot be found out (logged).
#
package_check_install() {
    local module_id="$1"

    local -a package_names
    # shellcheck disable=SC2034 # filled and read through namerefs
    local -A package_latest
    local package_found
    local package
    local status
    local failed=0

    __package_list_held "$2" package_names

    if (( ${#package_names[@]} == 0 )); then
        return 0
    fi

    apt_candidates package_latest "${package_names[@]}" || return 1

    for package in "${package_names[@]}"; do
        status=0
        dpkg_version "$package" package_found || status=$?
        (( status <= 1 )) || return 1

        if (( status == 1 )) || dpkg_newer "${package_latest[$package]:-$package_found}" "$package_found"; then
            log_error "[$module_id] package $package is on hold, so APT would not install it; end the hold with:" \
                "sudo apt-mark unhold $package"
            failed=1
        fi
    done

    return "$failed"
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
# package_remove_plan <ids_name> <rows_name> [--purge]
#
# Fills what package_remove would do for each module, for the plan of mp remove. Changes nothing and needs no sudo.
#
# Parameters:
#   ids_name     Indexed array of recorded modules, all of them targets of this run: a package that only they use is
#                removed, also when several have it.
#   rows_name    Associative array to add to: newline-joined "<item><TAB><detail>" rows, keyed by module ID, and under
#                "-" the packages that APT removes besides, because they depend on the others.
#   --purge      Plans package_remove --purge.
#
# Returns:
#   1 when a registry entry cannot be read or APT cannot remove the packages (logged).
#   2 when an option is unknown.
#
# shellcheck disable=SC2034,SC2178 # the arrays are filled and read through namerefs
package_remove_plan() {
    local -n ids_ref="$1"
    local _ids_name="$1"
    local _rows_name="$2"
    shift 2

    local -a _purge_args=()
    local -A package_owners
    local -A package_registry
    local -A _is_installed=()
    local -a _packages
    local -a package_others
    local module_id
    local _package
    local _owners
    local _note=""

    if (( $# > 0 )); then
        __package_check_purge package_remove_plan "$@" || return $?
        _purge_args=(--purge)
        _note=", with its configuration files"
    fi

    __package_find_owners "$_ids_name" package_owners || return 1

    for module_id in "${ids_ref[@]}"; do
        registry_load "$module_id" package_registry || return 1
        mapfile -t _packages <<< "${package_registry[PACKAGE]:-}"

        for _package in "${_packages[@]}"; do
            if [[ -n "$_package" ]]; then
                __package_plan_one "$module_id" "$_package" package_owners "$_rows_name" "${_purge_args[@]}" || return 1
            fi

            # APT is asked only about installed packages, not about configuration files that are left.
            if [[ -n "$_package" && -z "${package_owners[$_package]:-}" ]] && dpkg_removable "$_package"; then
                _is_installed[$_package]=1
            fi
        done

        if [[ -z "${package_registry[APT_SOURCE]:-}" ]]; then
            continue
        fi

        _owners="${package_owners[${package_registry[APT_SOURCE]}]:-}"

        if [[ -n "$_owners" ]]; then
            __package_add_row "$_rows_name" "$module_id" "keep source" \
                "${package_registry[APT_SOURCE]} (used by $_owners)"
        else
            __package_add_row "$_rows_name" "$module_id" source "${package_registry[APT_SOURCE]}"
        fi

        _owners="${package_owners[${package_registry[APT_KEY]:--}]:-}"

        if [[ -n "$_owners" ]]; then
            __package_add_row "$_rows_name" "$module_id" "keep key" "${package_registry[APT_KEY]} (used by $_owners)"
        else
            __package_add_row "$_rows_name" "$module_id" key "${package_registry[APT_KEY]:-}"
        fi
    done

    # Once for all modules, or the packages of one would be listed as extra ones of another.
    apt_remove_preview "${ids_ref[*]}" package_others "${!_is_installed[@]}" || return 1

    for _package in "${package_others[@]}"; do
        _owners="${package_owners[$_package]:-}"
        __package_add_row "$_rows_name" - "also removed" \
            "$_package (depends on the packages above${_owners:+; used by $_owners})$_note"
    done
}

##
# package_remove <id> <registry_name> [--purge]
#
# Removes the recorded packages of a module, and its source and key. A package that another recorded module has too
# stays; the last one removes it. Work that is already done is not an error. The package lists are not updated: APT
# ignores those of a source that is gone (D97).
#
# Parameters:
#   id               Module ID.
#   registry_name    Associative array filled by registry_load.
#   --purge          Also deletes the configuration files of the packages, and those that an earlier removal left (D94).
#
# Returns:
#   1 when a step fails (logged).
#   2 when an option is unknown.
#
# shellcheck disable=SC2034 # package_self is read through a nameref
package_remove() {
    local module_id="$1"
    local -n registry_ref="$2"
    shift 2

    local -a _purge_args=()
    local -a package_self=("$module_id")
    local -A package_owners
    local -a _packages
    local -a _removable=()
    local _package
    local _source
    local _status

    if (( $# > 0 )); then
        __package_check_purge package_remove "$@" || return $?
        _purge_args=(--purge)
    fi

    __package_find_owners package_self package_owners || return 1
    mapfile -t _packages <<< "${registry_ref[PACKAGE]:-}"

    for _package in "${_packages[@]}"; do
        if [[ -z "$_package" ]]; then
            continue
        fi

        if [[ -n "${package_owners[$_package]:-}" ]]; then
            log_info "[$module_id] keeping the package $_package: used by ${package_owners[$_package]}"
            continue
        fi

        _status=0
        dpkg_removable "$_package" "${_purge_args[@]}" || _status=$?

        if (( _status > 1 )); then
            return 1
        fi

        if (( _status == 0 )); then
            _removable+=("$_package")
        fi
    done

    if (( ${#_removable[@]} > 0 )); then
        apt_remove "$module_id" "${_purge_args[@]}" "${_removable[@]}" || return 1
        __package_hint_autoremove
    fi

    _source="${registry_ref[APT_SOURCE]:-}"

    if [[ -z "$_source" ]]; then
        return 0
    fi

    if [[ -n "${package_owners[$_source]:-}" ]]; then
        log_info "[$module_id] keeping the APT source $_source: used by ${package_owners[$_source]}"

        return 0
    fi

    apt_repo_remove "$module_id" "$_source" "${registry_ref[APT_KEY]:-}"
}

##
# __package_plan_one <id> <package> <owners_name> <rows_name> [--purge]
#
# Adds the row of one recorded package.
#
# Returns:
#   1 when dpkg-query fails (logged).
#
# shellcheck disable=SC2178 # owners_ref is a nameref
__package_plan_one() {
    local module_id="$1"
    local _package="$2"
    local -n owners_ref="$3"
    local _rows_name="$4"
    shift 4

    local _status=0

    if [[ -n "${owners_ref[$_package]:-}" ]]; then
        __package_add_row "$_rows_name" "$module_id" "keep package" "$_package (used by ${owners_ref[$_package]})"

        return 0
    fi

    dpkg_removable "$_package" "$@" || _status=$?

    case "$_status" in
        0) __package_add_row "$_rows_name" "$module_id" package "$_package" ;;
        1) __package_add_row "$_rows_name" "$module_id" package "$_package (not installed any more)" ;;
        *) return 1 ;;
    esac
}

##
# __package_list_installed <id> <registry_name> <result_name>
#
# Fills an array with the recorded packages of a module that are installed.
#
# Returns:
#   1 when there is none, or dpkg-query fails (logged).
#
# shellcheck disable=SC2178 # result_ref fills the caller's array
__package_list_installed() {
    local module_id="$1"
    local -n registry_ref="$2"
    local -n result_ref="$3"

    local _package
    local _status

    result_ref=()

    while IFS= read -r _package; do
        [[ -n "$_package" ]] || continue
        _status=0
        dpkg_installed "$_package" || _status=$?
        (( _status <= 1 )) || return 1

        if (( _status == 0 )); then
            result_ref+=("$_package")
        fi
    done <<< "${registry_ref[PACKAGE]:-}"

    if (( ${#result_ref[@]} == 0 )); then
        log_error "[$module_id] none of the recorded packages is installed"

        return 1
    fi
}

# Fills an array with the packages under PACKAGE that are on hold: __package_list_held <values_name> <result_name>.
# shellcheck disable=SC2178 # result_ref fills the caller's array
__package_list_held() {
    local -n values_ref="$1"
    local -n result_ref="$2"

    local _package

    result_ref=()

    while IFS= read -r _package; do
        if [[ -n "$_package" ]] && dpkg_held "$_package"; then
            result_ref+=("$_package")
        fi
    done <<< "${values_ref[PACKAGE]:-}"
}

# Adds a plan row: __package_add_row <rows_name> <key> <item> <detail>.
# shellcheck disable=SC2034,SC2178 # rows_ref changes the caller's array
__package_add_row() {
    local -n rows_ref="$1"
    local _key="$2"

    rows_ref["$_key"]+="$3"$'\t'"$4"$'\n'
}

# Returns 2 when the options of a function are not just --purge (logged): __package_check_purge <function> [arg...].
__package_check_purge() {
    local function="$1"
    shift

    if [[ "$*" != "--purge" ]]; then
        log_error "$function: unknown option $*"

        return 2
    fi
}

##
# __package_find_owners <ids_name> <owners_name>
#
# Finds which recorded modules other than the given ones have a package or an APT key.
#
# Parameters:
#   ids_name       Indexed array of module IDs to leave out.
#   owners_name    Associative array to fill, reset first: module IDs separated by ", ", keyed by package name and by
#                  the paths of the source file and the key.
#
# Returns:
#   1 when an entry cannot be read, because a shared package could then be removed (logged).
#
# shellcheck disable=SC2034,SC2178 # owners_ref fills the caller's array
__package_find_owners() {
    local -n ids_ref="$1"
    local -n owners_ref="$2"

    local -a owner_ids
    local -A owner_registry
    local -A _is_left_out=()
    local module_id
    local _thing
    local _failed=0

    owners_ref=()

    for module_id in "${ids_ref[@]}"; do
        _is_left_out[$module_id]=1
    done

    registry_ids owner_ids || return $?

    for module_id in "${owner_ids[@]}"; do
        if [[ -n "${_is_left_out[$module_id]:-}" ]]; then
            continue
        fi

        if ! registry_load "$module_id" owner_registry; then
            log_error "[$module_id] its registry entry is broken, so mp cannot tell which packages it uses"
            _failed=1
            continue
        fi

        while IFS= read -r _thing; do
            if [[ -n "$_thing" ]]; then
                owners_ref["$_thing"]+="${owners_ref[$_thing]:+, }$module_id"
            fi
        done <<< "${owner_registry[PACKAGE]:-}"$'\n'"${owner_registry[APT_SOURCE]:-}"$'\n'"${owner_registry[APT_KEY]:-}"
    done

    return "$_failed"
}

# Tells once per run that APT keeps the dependencies of removed packages (D96).
__package_hint_autoremove() {
    if (( ! __PACKAGE_HINTED )); then
        __PACKAGE_HINTED=1
        log_info "APT keeps dependencies that nothing needs any more; remove them with: sudo apt-get autoremove"
    fi
}
