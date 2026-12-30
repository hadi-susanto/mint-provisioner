#!/usr/bin/env bash
#
# STRATEGY=binary: a release whose only download is the program itself (D131). It becomes the only file of the module's
# install folder, with a link in the bin folder.

if [[ -n "${__MP_STRATEGY_BINARY_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_STRATEGY_BINARY_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/schema.sh
source "$MP_LIB/core/schema.sh"
# shellcheck source=lib/integrate/link.sh
source "$MP_LIB/integrate/link.sh"
# shellcheck source=lib/integrate/tree.sh
source "$MP_LIB/integrate/tree.sh"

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
# Checks the name of the program, and that nothing which mp did not record has the place of its folder or its link.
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

    local _problem
    local _failed=0

    _problem="$(schema_bin_name_problem "${config_ref[BIN_NAME]}")"

    if [[ -n "$_problem" ]]; then
        log_error "[$module_id] BIN_NAME=${config_ref[BIN_NAME]} $_problem"

        return 1
    fi

    tree_check "$module_id" || _failed=1
    link_check "$module_id" "${config_ref[BIN_NAME]}" || _failed=1

    return "$_failed"
}

##
# binary_install <id> <config_name> <work_dir> <record_name>
#
# Installs, upgrades or reinstalls the program. The old version stays until tree_commit and link_commit.
#
# Parameters:
#   id             Module ID.
#   config_name    Associative array filled by module_load and source_download, with the placeholders replaced.
#   work_dir       Work directory of the module, for the notes of the undo.
#   record_name    Associative array that gets VERSION, INSTALL_PATH and LINK.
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
    local _name="${config_ref[BIN_NAME]}"

    tree_stage "$module_id" "$_work_dir" stage_path || return 1

    if ! install -m 755 -- "${config_ref[DOWNLOAD_FILE]}" "$stage_path/$_name"; then
        log_error "[$module_id] cannot copy the program to $stage_path"

        return 1
    fi

    link_prepare "$module_id" "$_work_dir" "$4" || return 1
    tree_place "$module_id" "$_work_dir" "$4" || return 1
    link_bin "$module_id" "${record_ref[INSTALL_PATH]}/$_name" "$_name" "$_work_dir" "$4" || return 1
    record_ref[VERSION]="${config_ref[VERSION]}"
}

##
# binary_detect <registry_name>
#
# Checks whether the recorded program exists. Its name is that of the recorded link, because BIN_NAME of the catalog may
# be another one by now. The link itself may be gone.
#
# Parameters:
#   registry_name    Associative array filled by registry_load.
#
# Returns:
#   1 when it does not exist.
#
binary_detect() {
    local -n registry_ref="$1"

    local _link="${registry_ref[LINK]:-}"
    local _file

    [[ -n "$_link" && -n "${registry_ref[INSTALL_PATH]:-}" ]] || return 1
    _link="${_link%%$'\n'*}"
    _file="${registry_ref[INSTALL_PATH]}/${_link##*/}"

    [[ -f "$_file" && -x "$_file" ]]
}
