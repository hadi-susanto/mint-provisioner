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
# shellcheck disable=SC2034 # dpkg_version_ref fills the caller's variable
dpkg_version() {
    local dpkg_package="$1"
    local -n dpkg_version_ref="$2"

    local dpkg_output
    local dpkg_line
    local dpkg_status=0

    dpkg_version_ref=""

    # Not ${Status}: it starts with "hold" instead of "install" for a package on hold.
    dpkg_output="$(dpkg-query -W -f='${db:Status-Status}\t${Version}\n' -- "$dpkg_package" 2>/dev/null)" \
        || dpkg_status=$?

    # 1 means that dpkg does not know the package.
    if (( dpkg_status > 1 )); then
        log_error "dpkg-query failed with status $dpkg_status for package $dpkg_package"

        return 2
    fi

    # One line per architecture that dpkg knows the package for.
    while IFS= read -r dpkg_line; do
        if [[ "$dpkg_line" == installed$'\t'* ]]; then
            dpkg_version_ref="${dpkg_line#*$'\t'}"

            return 0
        fi
    done <<< "$dpkg_output"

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
    local dpkg_unused

    dpkg_version "$1" dpkg_unused
}
