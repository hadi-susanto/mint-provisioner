#!/usr/bin/env bash
#
# STRATEGY=binary: a release whose asset is the program itself (D131). It becomes the only file of the module's install
# folder, unless post-install.sh adds more (D147). The first BIN names it (D155).

if [[ -n "${__MP_STRATEGY_BINARY_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_STRATEGY_BINARY_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/schema.sh"
# shellcheck source=/dev/null
source "$MP_LIB/integrate/desktop.sh"
# shellcheck source=/dev/null
source "$MP_LIB/integrate/link.sh"
# shellcheck source=/dev/null
source "$MP_LIB/integrate/tree.sh"
# shellcheck source=/dev/null
source "$MP_LIB/strategy/entries.sh"

##
# binary_check_file <id> <name>
#
# Checks the name of the file that binary_install would get. An archive, a package or a compressed file would be
# installed as the program.
#
# Parameters:
#   id      Module ID, for errors.
#   name    File name.
#
# Returns:
#   1 when the file is not a program (logged).
#
binary_check_file() {
    case "$2" in
        *.tar | *.tar.* | *.tgz | *.txz | *.tbz2 | *.zip | *.7z | *.gz | *.xz | *.bz2 | *.zst | *.deb | *.rpm)
            log_error "[$1] $2 is not a program, so STRATEGY=binary cannot install it"

            return 1
            ;;
    esac
}

##
# binary_check_install <id> <config_name>
#
# Checks the name of the program, and that nothing which mp did not record has the place of its folder, a link or the
# menu entry.
#
# Parameters:
#   id             Module ID.
#   config_name    Associative array filled by module_load, with the placeholders replaced.
#
# Returns:
#   1 when the module cannot be installed (logged). Every check runs, unless the name is not valid.
#
binary_check_install() {
    local module_id="$1"
    local -n config_ref="$2"

    local _name
    local _problem
    local _failed=0

    _name="$(schema_bin_program "${config_ref[BIN]}")"
    _problem="$(schema_bin_program_problem "$_name")"

    if [[ -n "$_problem" ]]; then
        log_error "[$module_id] the program BIN=$_name $_problem"

        return 1
    fi

    tree_check "$module_id" || _failed=1
    entries_check "$module_id" "$2" || _failed=1

    return "$_failed"
}

##
# binary_install <id> <config_name> <work_dir> <record_name>
#
# Installs, upgrades or reinstalls the program. The old version stays until tree_commit, link_commit and
# desktop_commit.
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
binary_install() {
    local module_id="$1"
    local -n config_ref="$2"
    local _work_dir="$3"
    local -n record_ref="$4"

    local stage_path
    local _name

    _name="$(schema_bin_program "${config_ref[BIN]}")"
    tree_stage "$module_id" "$_work_dir" stage_path || return 1

    if ! install -m 755 -- "${config_ref[DOWNLOAD_FILE]}" "$stage_path/$_name"; then
        log_error "[$module_id] cannot copy the program to $stage_path"

        return 1
    fi

    entries_check_files "$module_id" "$2" "$stage_path" --before-hook || return 1
    link_prepare "$module_id" "$_work_dir" "$4" || return 1
    desktop_prepare "$module_id" "$_work_dir" "$4" || return 1
    tree_place "$module_id" "$_work_dir" "$4" || return 1
    entries_install "$module_id" "$2" "$_work_dir" "$4" || return 1
    record_ref[VERSION]="${config_ref[VERSION]}"
}

##
# binary_detect <registry_name>
#
# Checks whether the recorded install folder exists. The registry does not have the name of the program: the first link
# may be that of a wrapper.
#
# Parameters:
#   registry_name    Associative array filled by registry_load.
#
# Returns:
#   1 when it does not exist.
#
binary_detect() {
    local -n registry_ref="$1"

    [[ -n "${registry_ref[INSTALL_PATH]:-}" && -d "${registry_ref[INSTALL_PATH]}" ]]
}
