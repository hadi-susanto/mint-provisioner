#!/usr/bin/env bash
#
# STRATEGY=git: a checkout of a Git repository, which is the module's install folder. Every version is a new checkout in
# the staging folder (D165). post-install.sh builds what the module needs.

if [[ -n "${__MP_STRATEGY_GIT_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_STRATEGY_GIT_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/integrate/desktop.sh"
# shellcheck source=/dev/null
source "$MP_LIB/integrate/link.sh"
# shellcheck source=/dev/null
source "$MP_LIB/integrate/tree.sh"
# shellcheck source=/dev/null
source "$MP_LIB/pkg/dpkg.sh"
# shellcheck source=/dev/null
source "$MP_LIB/pkg/git.sh"
# shellcheck source=/dev/null
source "$MP_LIB/strategy/entries.sh"

##
# git_check_install <id> <config_name>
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
git_check_install() {
    local module_id="$1"
    local -n config_ref="$2"

    local -a _packages=()
    local _failed=0

    if [[ -n "${config_ref[REQUIRES_PACKAGE]:-}" ]]; then
        mapfile -t _packages <<< "${config_ref[REQUIRES_PACKAGE]}"
        dpkg_require "$module_id" "${_packages[@]}" || _failed=1
    fi

    tree_check "$module_id" || _failed=1
    entries_check "$module_id" "$2" || _failed=1

    return "$_failed"
}

##
# git_install <id> <config_name> <work_dir> <record_name>
#
# Installs, upgrades or reinstalls the checkout. The old one stays until tree_commit, link_commit and desktop_commit,
# with everything that was built in it.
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
git_install() {
    local module_id="$1"
    local -n config_ref="$2"
    local _work_dir="$3"
    local -n record_ref="$4"

    local stage_path

    tree_stage "$module_id" "$_work_dir" stage_path || return 1
    git_checkout "$module_id" "${config_ref[REPOSITORY_URL]}" "${config_ref[REF]}" "$stage_path" || return 1
    entries_check_files "$module_id" "$2" "$stage_path" --before-hook || return 1
    link_prepare "$module_id" "$_work_dir" "$4" || return 1
    desktop_prepare "$module_id" "$_work_dir" "$4" || return 1
    tree_place "$module_id" "$_work_dir" "$4" || return 1
    entries_install "$module_id" "$2" "$_work_dir" "$4" || return 1
    record_ref[VERSION]="${config_ref[VERSION]}"
}

##
# git_detect <registry_name>
#
# Checks whether the recorded checkout exists. A link or the menu entry may be gone.
#
# Parameters:
#   registry_name    Associative array filled by registry_load.
#
# Returns:
#   1 when it does not exist.
#
git_detect() {
    local -n registry_ref="$1"

    [[ -n "${registry_ref[INSTALL_PATH]:-}" && -d "${registry_ref[INSTALL_PATH]}" ]]
}
