#!/usr/bin/env bash
#
# The commands and the menu entry of a module with an install folder: BIN and DESKTOP_* of module.conf, for every
# strategy that has one (D149). They may name files that only post-install.sh creates.

if [[ -n "${__MP_STRATEGY_ENTRIES_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_STRATEGY_ENTRIES_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/hooks.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/integrate/desktop.sh"
# shellcheck source=/dev/null
source "$MP_LIB/integrate/link.sh"
# shellcheck source=/dev/null
source "$MP_LIB/integrate/tree.sh"

##
# entries_check <id> <config_name>
#
# Checks before the confirmation that nothing which mp did not record has the place of a link or of the menu entry.
#
# Parameters:
#   id             Module ID.
#   config_name    Associative array filled by module_load, with the placeholders replaced.
#
# Returns:
#   1 when something is in the way (logged). Every link is checked.
#
entries_check() {
    local module_id="$1"
    local -n config_ref="$2"

    local -a entries_paths=()
    local -a entries_names=()
    local _name
    local _failed=0

    __entries_split "$2" entries_paths entries_names

    for _name in "${entries_names[@]}"; do
        link_check "$module_id" "$_name" || _failed=1
    done

    if [[ -n "${config_ref[DESKTOP_EXEC]:-}" ]]; then
        desktop_check "$module_id" || _failed=1
    fi

    return "$_failed"
}

##
# entries_check_files <id> <config_name> <folder> [--before-hook]
#
# Checks that the files of BIN, DESKTOP_EXEC and DESKTOP_ICON exist in a folder, and makes the programs executable: a
# .zip file may hold no modes.
#
# Parameters:
#   id               Module ID.
#   config_name      Associative array filled by module_load, with the placeholders replaced.
#   folder           Install folder, or the staging folder of the new version.
#   --before-hook    Accepts a missing file when the module has a post-install.sh, which may create it.
#
# Returns:
#   1 when a file is missing, is outside the folder (D137), or cannot be changed (logged). Every file is checked.
#   2 when an option is unknown.
#
entries_check_files() {
    local module_id="$1"
    local -n config_ref="$2"
    local _config_name="$2"
    local _folder="$3"
    shift 3

    local -a entries_paths=()
    local -a entries_names=()
    local -a _files=()
    local _key
    local _file
    local _may_miss=0
    local _failed=0

    while (( $# > 0 )); do
        case "$1" in
            --before-hook)
                if hook_exists "$module_id" post-install.sh; then
                    _may_miss=1
                fi
                ;;
            *)
                log_error "entries_check_files: unknown option $1"

                return 2
                ;;
        esac

        shift
    done

    __entries_split "$_config_name" entries_paths entries_names
    _files=("${entries_paths[@]/#/BIN=}")

    for _key in DESKTOP_EXEC DESKTOP_ICON; do
        if [[ -n "${config_ref[$_key]:-}" ]]; then
            _files+=("$_key=${config_ref[$_key]}")
        fi
    done

    for _file in "${_files[@]}"; do
        _key="${_file%%=*}"
        _file="${_file#*=}"

        if (( _may_miss )) && [[ ! -e "$_folder/$_file" ]] && tree_is_inside "$_folder" "$_file"; then
            continue
        fi

        if [[ ! -f "$_folder/$_file" ]] || ! tree_is_inside "$_folder" "$_file"; then
            log_error "[$module_id] the new version has no file $_key=$_file"
            _failed=1
        elif [[ "$_key" != "DESKTOP_ICON" ]] && ! chmod a+x -- "$_folder/$_file"; then
            log_error "[$module_id] cannot make $_file executable"
            _failed=1
        fi
    done

    return "$_failed"
}

##
# entries_install <id> <config_name> <work_dir> <record_name>
#
# Creates the links and the menu entry, also to files that do not exist yet. The strategy has called link_prepare and
# desktop_prepare before, whether the module has any or not: those of the old version have to go.
#
# Parameters:
#   id             Module ID.
#   config_name    Associative array filled by module_load, with the placeholders replaced.
#   work_dir       Work directory of the module, for the notes of the undo.
#   record_name    Associative array with INSTALL_PATH. It gets LINK and DESKTOP.
#
# Returns:
#   1 when one cannot be created (logged).
#
# shellcheck disable=SC2178 # record_ref is a nameref
entries_install() {
    local module_id="$1"
    local -n config_ref="$2"
    local _work_dir="$3"
    local -n record_ref="$4"

    local -a entries_paths=()
    local -a entries_names=()
    local _index

    __entries_split "$2" entries_paths entries_names

    for _index in "${!entries_paths[@]}"; do
        link_bin "$module_id" "${record_ref[INSTALL_PATH]}/${entries_paths[_index]}" "${entries_names[_index]}" \
            "$_work_dir" "$4" || return 1
    done

    if [[ -n "${config_ref[DESKTOP_EXEC]:-}" ]]; then
        desktop_install "$module_id" "$2" "$_work_dir" "$4" || return 1
    fi
}

# Finds the commands of a module: __entries_split <config_name> <paths_name> <names_name>. The arrays get the path of
# each in the install folder, and the name of its link: that after the colon, else that of the file.
# shellcheck disable=SC2034 # paths_ref and names_ref fill the caller's arrays
__entries_split() {
    local -n config_ref="$1"
    local -n paths_ref="$2"
    local -n names_ref="$3"

    local _line
    local _link

    while IFS= read -r _line; do
        if [[ -n "$_line" ]]; then
            _link="${_line#*:}"
            paths_ref+=("${_line%%:*}")
            names_ref+=("${_link##*/}")
        fi
    done <<< "${config_ref[BIN]:-}"
}
