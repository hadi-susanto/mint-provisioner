#!/usr/bin/env bash
#
# STRATEGY=deb: a downloaded .deb file that APT installs, or the only one in a downloaded .zip file. Afterwards it is a
# package like any other, so detection, holds and removal are those of package.sh.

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
# shellcheck source=/dev/null
source "$MP_LIB/pkg/extract.sh"
# shellcheck source=/dev/null
source "$MP_LIB/strategy/package.sh"

##
# deb_check_file <id> <name>
#
# Checks the name of the file that deb_install would get. APT refuses one that does not end in .deb. A .zip file may hold
# one (D168), and needs unzip.
#
# Parameters:
#   id      Module ID, for errors.
#   name    File name.
#
# Returns:
#   1 when it cannot be installed (logged).
#
deb_check_file() {
    if [[ "$2" != *.@(deb|zip) ]]; then
        log_error "[$1] $2 is not a .deb or .zip file, so STRATEGY=deb cannot install it"

        return 1
    fi

    extract_require "$1" "$2"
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
#   work_dir       Work directory of the module, where a .zip file is unpacked.
#   record_name    Associative array that gets VERSION, that of the release, and PACKAGE. PACKAGE also names an earlier
#                  DEB_PACKAGE that is still installed (D77).
#
# Returns:
#   1 when a step fails, a .zip file does not hold exactly one .deb file, or that is another package than DEB_PACKAGE
#     (logged).
#
# shellcheck disable=SC2034,SC2178 # record_ref fills the caller's array
deb_install() {
    local module_id="$1"
    local -n config_ref="$2"
    local -n record_ref="$4"

    local -A deb_old=()
    local deb_file="${config_ref[DOWNLOAD_FILE]}"
    local _package

    # Read first: a broken entry must not stop the module after the system has changed.
    if registry_exists "$module_id"; then
        registry_load "$module_id" deb_old || return 1
    fi

    if [[ "$deb_file" == *.zip ]]; then
        __deb_unpack "$module_id" "$deb_file" "$3/.deb" deb_file || return 1
    fi

    if ! _package="$(dpkg-deb -f "$deb_file" Package)"; then
        log_error "[$module_id] ${deb_file##*/} is not a Debian package"

        return 1
    fi

    # Detection and removal would look for the wrong package.
    if [[ "$_package" != "${config_ref[DEB_PACKAGE]}" ]]; then
        log_error "[$module_id] ${deb_file##*/} holds the package $_package, not DEB_PACKAGE=${config_ref[DEB_PACKAGE]}"

        return 1
    fi

    # For the dependencies. The version comes from the file, so it stays the confirmed one (D120).
    apt_update_if_needed
    apt_install_file "$module_id" "$deb_file" || return 1

    record_ref[VERSION]="${config_ref[VERSION]}"
    record_ref[PACKAGE]="$_package"
    package_keep_old deb_old "$4"
}

##
# deb_has_version <registry_name> <version>
#
# Checks whether the installed package already has the version of a release. APT or the Update Manager can upgrade it
# without mp when the package brings its own APT source. dpkg may add an epoch and a Debian revision to the version.
#
# Parameters:
#   registry_name    Associative array filled by registry_load.
#   version          Version of the release.
#
# Returns:
#   1 when it has another version or is not installed.
#
deb_has_version() {
    local -n registry_ref="$1"
    local _version="$2"

    local deb_installed

    # The first package is that of the module; others are left from an earlier DEB_PACKAGE (D77).
    dpkg_version "${registry_ref[PACKAGE]%%$'\n'*}" deb_installed || return 1
    deb_installed="${deb_installed#*:}"

    [[ "$deb_installed" == "$_version" || "${deb_installed%-*}" == "$_version" ]]
}

##
# __deb_unpack <id> <file> <folder> <result_name>
#
# Unpacks a .zip file and finds the .deb file in it, also below its top. A link is not one.
#
# Parameters:
#   id             Module ID, for errors.
#   file           The .zip file.
#   folder         Folder to unpack into; an earlier one is deleted.
#   result_name    Variable to fill with the path of the .deb file.
#
# Returns:
#   1 when the file cannot be unpacked, or does not hold exactly one .deb file (logged).
#
# shellcheck disable=SC2034 # path_ref fills the caller's variable
__deb_unpack() {
    local module_id="$1"
    local _zip="$2"
    local _folder="$3"
    local -n path_ref="$4"

    local -a _found=()
    local _names=""

    if ! rm -rf -- "${_folder:?}"; then
        log_error "[$module_id] cannot delete $_folder"

        return 1
    fi

    extract_archive "$module_id" "$_zip" "$_folder" || return 1
    mapfile -d '' -t _found < <(find "$_folder" -type f -name '*.deb' -print0 | LC_ALL=C sort -z)

    if (( ${#_found[@]} != 1 )); then
        if (( ${#_found[@]} > 1 )); then
            printf -v _names '%s, ' "${_found[@]#"$_folder/"}"
        fi

        _names="${_names%, }"
        log_error "[$module_id] ${_zip##*/} must hold exactly one .deb file, but has ${_names:-none}"

        return 1
    fi

    path_ref="${_found[0]}"
}
