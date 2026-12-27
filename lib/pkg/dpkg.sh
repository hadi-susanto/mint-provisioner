#!/usr/bin/env bash
#
# What dpkg knows about installed packages. Read-only.

if [[ -n "${__MP_PKG_DPKG_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_PKG_DPKG_LOADED=1

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"

##
# dpkg_version <package> <result_name>
#
# Finds the installed version of a package. A package on hold is installed; one that was removed but kept its
# configuration files is not.
#
# Parameters:
#   package        Package name.
#   result_name    Variable to fill; empty when the package is not installed.
#
# Returns:
#   1 when the package is not installed.
#   2 when dpkg-query fails (logged).
#
# shellcheck disable=SC2034 # result_ref fills the caller's variable
dpkg_version() {
    local _package="$1"
    local -n result_ref="$2"

    local dpkg_rows
    local _line

    result_ref=""
    __dpkg_query "$_package" dpkg_rows || return $?

    while IFS= read -r _line; do
        if [[ "$_line" == installed$'\t'* ]]; then
            result_ref="${_line#*$'\t'}"

            return 0
        fi
    done <<< "$dpkg_rows"

    return 1
}

##
# dpkg_installed <package>
#
# Parameters:
#   package    Package name.
#
# Returns:
#   1 when the package is not installed.
#   2 when dpkg-query fails (logged).
#
dpkg_installed() {
    # shellcheck disable=SC2034 # only the status matters
    local unused

    dpkg_version "$1" unused
}

##
# dpkg_removable <package> [--purge]
#
# Checks whether dpkg has anything of a package to remove. Unlike dpkg_installed, this includes a package that is only
# half-installed, for example after a failed update.
#
# Parameters:
#   package    Package name.
#   --purge    Also succeed when only the configuration files are left (D94).
#
# Returns:
#   1 when there is nothing to remove.
#   2 when an option is unknown or dpkg-query fails (logged).
#
dpkg_removable() {
    local package="$1"
    shift

    local purge=0
    local rows
    local row

    if (( $# > 0 )); then
        if [[ "$1" != "--purge" || $# -ne 1 ]]; then
            log_error "dpkg_removable: unknown option $*"

            return 2
        fi

        purge=1
    fi

    __dpkg_query "$package" rows || return $?

    while IFS= read -r row; do
        case "${row%%$'\t'*}" in
            "" | not-installed) ;;
            config-files) (( ! purge )) || return 0 ;;
            *) return 0 ;;
        esac
    done <<< "$rows"

    return 1
}

# Fills a variable with one "<state><TAB><version>" line per architecture that dpkg knows the package for, or with
# nothing: __dpkg_query <package> <result_name>. Returns 2 when dpkg-query fails (logged).
# shellcheck disable=SC2034,SC2178 # result_ref fills the caller's variable
__dpkg_query() {
    local _package="$1"
    local -n result_ref="$2"

    local _status=0

    # Not ${Status}: it starts with "hold" instead of "install" for a package on hold.
    result_ref="$(dpkg-query -W -f='${db:Status-Status}\t${Version}\n' -- "$_package" 2>/dev/null)" || _status=$?

    # 1 means that dpkg does not know the package.
    if (( _status > 1 )); then
        log_error "dpkg-query failed with status $_status for package $_package"

        return 2
    fi
}
