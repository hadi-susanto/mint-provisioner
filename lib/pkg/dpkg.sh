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

    local _output
    local _line
    local _status=0

    result_ref=""

    # Not ${Status}: it starts with "hold" instead of "install" for a package on hold.
    _output="$(dpkg-query -W -f='${db:Status-Status}\t${Version}\n' -- "$_package" 2>/dev/null)" \
        || _status=$?

    # 1 means that dpkg does not know the package.
    if (( _status > 1 )); then
        log_error "dpkg-query failed with status $_status for package $_package"

        return 2
    fi

    # One line per architecture that dpkg knows the package for.
    while IFS= read -r _line; do
        if [[ "$_line" == installed$'\t'* ]]; then
            result_ref="${_line#*$'\t'}"

            return 0
        fi
    done <<< "$_output"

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
