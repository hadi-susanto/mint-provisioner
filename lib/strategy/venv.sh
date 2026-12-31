#!/usr/bin/env bash
#
# STRATEGY=venv: a Python application that pip installs into a virtual environment, which is the module's install folder
# (D156). SOURCE finds the version, and what pip has to install for it.

if [[ -n "${__MP_STRATEGY_VENV_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_STRATEGY_VENV_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/system.sh"
# shellcheck source=/dev/null
source "$MP_LIB/integrate/desktop.sh"
# shellcheck source=/dev/null
source "$MP_LIB/integrate/link.sh"
# shellcheck source=/dev/null
source "$MP_LIB/integrate/tree.sh"
# shellcheck source=/dev/null
source "$MP_LIB/pkg/dpkg.sh"
# shellcheck source=/dev/null
source "$MP_LIB/strategy/entries.sh"

# Not the first python3 on PATH, which may be that of a version manager and disappear (D160).
readonly __VENV_PYTHON=/usr/bin/python3

##
# venv_check_install <id> <config_name>
#
# Checks that the packages which the module needs are installed, and that nothing which mp did not record has the place
# of its folder, a link or the menu entry.
#
# Parameters:
#   id             Module ID.
#   config_name    Associative array filled by module_load, with the placeholders replaced.
#
# Returns:
#   1 when the module cannot be installed (logged). Every check runs.
#
venv_check_install() {
    local module_id="$1"
    local -n config_ref="$2"

    local -a required_packages=(python3-venv)
    local _failed=0

    if [[ -n "${config_ref[REQUIRES_PACKAGE]:-}" ]]; then
        mapfile -t -O 1 required_packages <<< "${config_ref[REQUIRES_PACKAGE]}"
    fi

    dpkg_require "$module_id" "${required_packages[@]}" || _failed=1
    tree_check "$module_id" || _failed=1
    entries_check "$module_id" "$2" || _failed=1

    return "$_failed"
}

##
# venv_install <id> <config_name> <work_dir> <record_name>
#
# Installs, upgrades or reinstalls the application. The environment is built where it stays, because its commands hold
# its path (D157): the old one is moved aside first, and stays until tree_commit, link_commit and desktop_commit.
#
# Parameters:
#   id             Module ID.
#   config_name    Associative array filled by module_load and source_download, with the placeholders replaced.
#   work_dir       Work directory of the module, for the notes of the undo.
#   record_name    Associative array that gets VERSION, INSTALL_PATH, LINK and DESKTOP.
#
# Returns:
#   1 when a step fails (logged).
#
# shellcheck disable=SC2034,SC2178 # record_ref fills the caller's array
venv_install() {
    local module_id="$1"
    local -n config_ref="$2"
    local _work_dir="$3"
    local -n record_ref="$4"

    local stage_path

    tree_stage "$module_id" "$_work_dir" stage_path || return 1
    link_prepare "$module_id" "$_work_dir" "$4" || return 1
    desktop_prepare "$module_id" "$_work_dir" "$4" || return 1
    tree_place "$module_id" "$_work_dir" "$4" || return 1
    __venv_build "$module_id" "$2" "${record_ref[INSTALL_PATH]}" || return 1
    entries_check_files "$module_id" "$2" "${record_ref[INSTALL_PATH]}" --before-hook || return 1
    entries_install "$module_id" "$2" "$_work_dir" "$4" || return 1
    record_ref[VERSION]="${config_ref[VERSION]}"
}

##
# venv_detect <registry_name>
#
# Checks whether the recorded environment exists, and was built for the Python that the system has now. A new release of
# Python does not find the packages in it, so mp install has to build it again (D160).
#
# Parameters:
#   registry_name    Associative array filled by registry_load.
#
# Returns:
#   1 when it does not exist, or was built for another Python.
#
venv_detect() {
    local -n registry_ref="$1"

    local _python

    [[ -n "${registry_ref[INSTALL_PATH]:-}" ]] || return 1
    _python="$(mp_system_path "$__VENV_PYTHON")" || return 1

    # The name of the program has the release, such as python3.12, and so does the folder of the packages.
    _python="$(realpath -e -- "$_python" 2>/dev/null)" || return 1

    [[ -d "${registry_ref[INSTALL_PATH]}/lib/${_python##*/}" ]]
}

# Creates the environment in an empty folder and installs the packages: __venv_build <id> <config_name> <folder>.
# Returns 1 when that fails (logged; Python and pip say why).
__venv_build() {
    local module_id="$1"
    local -n config_ref="$2"
    local _folder="$3"

    local -a _packages=()
    local _python

    # The first package is the application, whose version and address are in REQUIREMENT (D158).
    mapfile -t _packages <<< "${config_ref[PIP_PACKAGE]}"
    _python="$(mp_system_path "$__VENV_PYTHON")" || return 1

    if ! __venv_run "$_python" -I -m venv "$_folder"; then
        log_error "[$module_id] cannot create a virtual environment in $_folder"

        return 1
    fi

    if ! __venv_run "$_folder/bin/python" -I -m pip install --no-input --disable-pip-version-check \
        "${config_ref[REQUIREMENT]}" "${_packages[@]:1}"; then
        log_error "[$module_id] pip cannot install ${config_ref[REQUIREMENT]}"

        return 1
    fi
}

# Runs Python without what the user set for other programs. pip.conf counts, because it may name a mirror; only its
# "user" would make pip fail here. Neither pip nor the git that it runs may ask.
__venv_run() {
    env -u PYTHONPATH -u PYTHONHOME PIP_USER=0 GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=true "$@" </dev/null >&2
}
