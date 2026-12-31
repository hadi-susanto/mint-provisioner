#!/usr/bin/env bash
#
# Versions of Python packages on pypi.org.

if [[ -n "${__MP_FETCH_PYPI_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_FETCH_PYPI_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/fetch/http.sh"

##
# pypi_latest_version <package> <result_name>
#
# Finds the latest version of a package: the one that its page on PyPI shows, which is a pre-release only when there is
# no other.
#
# Parameters:
#   package        Package name, without extras.
#   result_name    Variable to fill; empty after a failure.
#
# Returns:
#   1 when there is no such package, or its version cannot be found or is not valid (logged).
#
# shellcheck disable=SC2034 # version_ref fills the caller's variable
pypi_latest_version() {
    local _package="$1"
    local -n version_ref="$2"

    local LC_ALL=C
    local pypi_version

    version_ref=""
    http_get_json "https://pypi.org/pypi/$_package/json" \
        '(.info.version | strings | select(. != "")) // error("no version")' pypi_version || return 1

    # It becomes a part of an argument of pip.
    if [[ ! "$pypi_version" =~ ^[A-Za-z0-9][A-Za-z0-9.!+_-]*$ ]]; then
        log_error "PyPI has no valid version of $_package: $pypi_version"

        return 1
    fi

    version_ref="$pypi_version"
}
