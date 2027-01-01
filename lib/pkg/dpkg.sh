#!/usr/bin/env bash
#
# What dpkg knows about installed packages. Read-only.

if [[ -n "${__MP_PKG_DPKG_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_PKG_DPKG_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"

# What dpkg_load keeps, keyed by package: the rows of __dpkg_query, and what the user wants for each architecture.
declare -gA __DPKG_ROWS=()
declare -gA __DPKG_WANTED=()

##
# dpkg_load <package>...
#
# Asks dpkg-query about many packages at once, and keeps the result for the other functions until dpkg_forget (D113).
# Call dpkg_forget before anything changes packages. A package with an architecture, such as wine:i386, is not kept, so
# the other functions ask for it on their own.
#
# Parameters:
#   package    Package name; it may be unknown to dpkg.
#
# Returns:
#   2 when dpkg-query fails (logged); nothing is kept then.
#
dpkg_load() {
    local rows
    local package
    local wanted
    local row
    local status=0

    dpkg_forget

    if (( $# == 0 )); then
        return 0
    fi

    rows="$(dpkg-query -W -f='${Package}\t${db:Status-Want}\t${db:Status-Status}\t${Version}\n' -- "$@" 2>/dev/null)" \
        || status=$?

    # 1 means that dpkg does not know some of the packages; the others are still printed.
    if (( status > 1 )); then
        log_error "dpkg-query failed with status $status"

        return 2
    fi

    for package in "$@"; do
        if [[ "$package" != *:* ]]; then
            __DPKG_ROWS[$package]=""
            __DPKG_WANTED[$package]=""
        fi
    done

    # row gets the last two columns, "<state><TAB><version>", as __dpkg_query returns them.
    while IFS=$'\t' read -r package wanted row; do
        if [[ -n "$package" && -n "${__DPKG_ROWS[$package]+set}" ]]; then
            __DPKG_ROWS[$package]+="${__DPKG_ROWS[$package]:+$'\n'}$row"
            __DPKG_WANTED[$package]+="${__DPKG_WANTED[$package]:+$'\n'}$wanted"
        fi
    done <<< "$rows"
}

##
# dpkg_forget
#
# Drops what dpkg_load kept.
#
dpkg_forget() {
    __DPKG_ROWS=()
    __DPKG_WANTED=()
}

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
# dpkg_require <id> <package>...
#
# Checks that packages are installed. mp never installs what a module needs on its own (D37, D159).
#
# Parameters:
#   id         Module ID, for errors.
#   package    Package name.
#
# Returns:
#   1 when a package is missing (logged with the command that installs all of them).
#   2 when dpkg-query fails (logged).
#
dpkg_require() {
    local module_id="$1"
    shift

    local -a missing=()
    local package
    local status

    for package in "$@"; do
        status=0
        dpkg_installed "$package" || status=$?

        case "$status" in
            0) ;;
            1) missing+=("$package") ;;
            *) return 2 ;;
        esac
    done

    if (( ${#missing[@]} > 0 )); then
        log_error "[$module_id] needs more packages; install them with: sudo apt-get install ${missing[*]}"

        return 1
    fi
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

##
# dpkg_held <package>
#
# Checks whether the user put a package on hold (apt-mark hold). apt-get -y refuses to upgrade it then.
#
# Parameters:
#   package    Package name.
#
# Returns:
#   1 when the package is not on hold, or dpkg does not know it.
#
dpkg_held() {
    local package="$1"

    local wanted

    if [[ -n "${__DPKG_WANTED[$package]+set}" ]]; then
        wanted="${__DPKG_WANTED[$package]}"
    else
        wanted="$(dpkg-query -W -f='${db:Status-Want}\n' -- "$package" 2>/dev/null)" || return 1
    fi

    [[ $'\n'"$wanted"$'\n' == *$'\nhold\n'* ]]
}

##
# dpkg_newer <version> <than>
#
# Compares two versions as dpkg does.
#
# Parameters:
#   version    Version that may be newer.
#   than       Version to compare it with.
#
# Returns:
#   1 when it is not newer.
#
dpkg_newer() {
    [[ "$1" != "$2" ]] && dpkg --compare-versions "$1" gt "$2"
}

# Fills a variable with one "<state><TAB><version>" line per architecture that dpkg knows the package for, or with
# nothing: __dpkg_query <package> <result_name>. Returns 2 when dpkg-query fails (logged).
# shellcheck disable=SC2034,SC2178 # result_ref fills the caller's variable
__dpkg_query() {
    local _package="$1"
    local -n result_ref="$2"

    local _status=0

    if [[ -n "${__DPKG_ROWS[$_package]+set}" ]]; then
        result_ref="${__DPKG_ROWS[$_package]}"

        return 0
    fi

    # Not ${Status}: it starts with "hold" instead of "install" for a package on hold.
    result_ref="$(dpkg-query -W -f='${db:Status-Status}\t${Version}\n' -- "$_package" 2>/dev/null)" || _status=$?

    # 1 means that dpkg does not know the package.
    if (( _status > 1 )); then
        log_error "dpkg-query failed with status $_status for package $_package"

        return 2
    fi
}
