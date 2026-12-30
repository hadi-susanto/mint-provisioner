#!/usr/bin/env bash
#
# STRATEGY=deb: a downloaded .deb file that APT installs. Afterwards it is a package like any other, so detection, holds
# and removal are those of package.sh.

if [[ -n "${__MP_STRATEGY_DEB_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_STRATEGY_DEB_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/registry.sh"
# shellcheck source=/dev/null
source "$MP_LIB/pkg/apt.sh"
# shellcheck source=/dev/null
source "$MP_LIB/pkg/dpkg.sh"
# shellcheck source=lib/strategy/package.sh
source "$MP_LIB/strategy/package.sh"

##
# deb_check_file <id> <name>
#
# Checks the name of the file that deb_install would get. APT refuses one that does not end in .deb.
#
# Parameters:
#   id      Module ID, for errors.
#   name    File name.
#
# Returns:
#   1 when APT would refuse it (logged).
#
deb_check_file() {
    if [[ "$2" != *.deb ]]; then
        log_error "[$1] $2 is not a .deb file, so STRATEGY=deb cannot install it"

        return 1
    fi
}

##
# deb_check_install <id> <config_name>
#
# Checks that the package is not on hold, because APT would refuse to change it. The version in the file is not known
# before the download, so it does not matter that the package may have it already (D128).
#
# Parameters:
#   id             Module ID, for errors.
#   config_name    Associative array filled by module_load, with the placeholders replaced.
#
# Returns:
#   1 when the package is on hold (logged).
#
deb_check_install() {
    local module_id="$1"
    local -n config_ref="$2"

    if dpkg_held "${config_ref[DEB_PACKAGE]}"; then
        log_error "[$module_id] package ${config_ref[DEB_PACKAGE]} is on hold, so APT would not install it; end the" \
            "hold with: sudo apt-mark unhold ${config_ref[DEB_PACKAGE]}"

        return 1
    fi
}

##
# deb_install <id> <config_name> <work_dir> <record_name>
#
# Installs or upgrades the package with the downloaded file. The release that is installed already changes nothing
# (D127).
#
# Parameters:
#   id             Module ID.
#   config_name    Associative array filled by module_load and source_download, with the placeholders replaced.
#   work_dir       Work directory of the module; not used.
#   record_name    Associative array that gets VERSION, that of the release, and PACKAGE. PACKAGE also names an earlier
#                  DEB_PACKAGE that is still installed (D77).
#
# Returns:
#   1 when a step fails, or the file holds another package than DEB_PACKAGE (logged).
#
# shellcheck disable=SC2034,SC2178 # record_ref fills the caller's array
deb_install() {
    local module_id="$1"
    local -n config_ref="$2"
    local -n record_ref="$4"

    local -A deb_old=()
    local _file="${config_ref[DOWNLOAD_FILE]}"
    local _package

    # Read first: a broken entry must not stop the module after the system has changed.
    if registry_exists "$module_id"; then
        registry_load "$module_id" deb_old || return 1
    fi

    if ! _package="$(dpkg-deb -f "$_file" Package)"; then
        log_error "[$module_id] ${_file##*/} is not a Debian package"

        return 1
    fi

    # Detection and removal would look for the wrong package.
    if [[ "$_package" != "${config_ref[DEB_PACKAGE]}" ]]; then
        log_error "[$module_id] ${_file##*/} holds the package $_package, not DEB_PACKAGE=${config_ref[DEB_PACKAGE]}"

        return 1
    fi

    # For the dependencies. The version comes from the file, so it stays the confirmed one (D120).
    apt_update_if_needed
    apt_install_file "$module_id" "$_file" || return 1

    record_ref[VERSION]="${config_ref[VERSION]}"
    record_ref[PACKAGE]="$_package"
    package_keep_old deb_old "$4"
}
