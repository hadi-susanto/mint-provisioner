#!/usr/bin/env bash
#
# STRATEGY=archive: a downloaded archive whose content becomes the install folder of the module, with links to its
# commands and a menu entry. Everything that can fail because of the archive happens in the staging folder.

if [[ -n "${__MP_STRATEGY_ARCHIVE_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_STRATEGY_ARCHIVE_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/integrate/desktop.sh
source "$MP_LIB/integrate/desktop.sh"
# shellcheck source=lib/integrate/link.sh
source "$MP_LIB/integrate/link.sh"
# shellcheck source=lib/integrate/tree.sh
source "$MP_LIB/integrate/tree.sh"

##
# archive_check_file <id> <name>
#
# Checks that the program which extracts a file is installed: unzip for a .zip file. Every other file goes to tar, which
# finds out itself whether it is an archive (D136).
#
# Parameters:
#   id      Module ID, for errors.
#   name    File name.
#
# Returns:
#   1 when unzip is needed but missing (logged with how to install it).
#
archive_check_file() {
    if [[ "$2" == *.zip ]] && ! command -v unzip >/dev/null 2>&1; then
        log_error "[$1] unzip is not installed; install it with: sudo apt-get install unzip"

        return 1
    fi
}

##
# archive_check_install <id> <config_name>
#
# Checks that nothing which mp did not record has the place of the install folder, a link or the menu entry, and that
# the program is not running, unless the module allows that.
#
# Parameters:
#   id             Module ID.
#   config_name    Associative array filled by module_load, with the placeholders replaced.
#
# Returns:
#   1 when the module cannot be installed (logged). Every check runs.
#
archive_check_install() {
    local module_id="$1"
    local -n config_ref="$2"

    local -a archive_bins=()
    local -a archive_names=()
    local _name
    local _failed=0

    tree_check "$module_id" || _failed=1
    __archive_split_bins "${config_ref[BIN]:-}" archive_bins archive_names

    for _name in "${archive_names[@]}"; do
        link_check "$module_id" "$_name" || _failed=1
    done

    if [[ -n "${config_ref[DESKTOP_EXEC]:-}" ]]; then
        desktop_check "$module_id" || _failed=1
    fi

    __archive_check_running "$module_id" "$2" || _failed=1

    return "$_failed"
}

##
# archive_install <id> <config_name> <work_dir> <record_name>
#
# Installs, upgrades or reinstalls the content of the archive. The old version stays until tree_commit, link_commit and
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
archive_install() {
    local module_id="$1"
    local -n config_ref="$2"
    local _work_dir="$3"
    local -n record_ref="$4"

    local -a archive_bins=()
    local -a archive_names=()
    local stage_path
    local _index

    __archive_split_bins "${config_ref[BIN]:-}" archive_bins archive_names
    tree_stage "$module_id" "$_work_dir" stage_path || return 1
    log_info "[$module_id] extracting ${config_ref[DOWNLOAD_FILE]##*/}"
    __archive_extract "$module_id" "${config_ref[DOWNLOAD_FILE]}" "$stage_path/.mp-extract" || return 1
    __archive_move_root "$module_id" "${config_ref[ARCHIVE_ROOT]:-}" "$stage_path" || return 1
    __archive_check_files "$module_id" "$2" "$stage_path" "${archive_bins[@]}" || return 1
    __archive_keep "$module_id" "${config_ref[KEEP_PATH]:-}" "${stage_path%/*}/$module_id" "$stage_path" || return 1

    # Again, because the program may have been started since.
    __archive_check_running "$module_id" "$2" || return 1
    link_prepare "$module_id" "$_work_dir" "$4" || return 1
    desktop_prepare "$module_id" "$_work_dir" "$4" || return 1
    tree_place "$module_id" "$_work_dir" "$4" || return 1

    for _index in "${!archive_bins[@]}"; do
        link_bin "$module_id" "${record_ref[INSTALL_PATH]}/${archive_bins[_index]}" "${archive_names[_index]}" \
            "$_work_dir" "$4" || return 1
    done

    if [[ -n "${config_ref[DESKTOP_EXEC]:-}" ]]; then
        desktop_install "$module_id" "$2" "$_work_dir" "$4" || return 1
    fi

    record_ref[VERSION]="${config_ref[VERSION]}"
}

##
# archive_detect <registry_name>
#
# Checks whether the recorded install folder exists. A link or the menu entry may be gone.
#
# Parameters:
#   registry_name    Associative array filled by registry_load.
#
# Returns:
#   1 when it does not exist.
#
archive_detect() {
    local -n registry_ref="$1"

    [[ -n "${registry_ref[INSTALL_PATH]:-}" && -d "${registry_ref[INSTALL_PATH]}" ]]
}

# Splits the BIN lines: __archive_split_bins <lines> <paths_name> <names_name>. The arrays get the path of each command
# in the install folder, and the name of its link: that after the colon, else that of the file.
# shellcheck disable=SC2034 # paths_ref and names_ref fill the caller's arrays
__archive_split_bins() {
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
    done <<< "$1"
}

# Checks that the program is not running, unless the module allows an upgrade then (D134):
# __archive_check_running <id> <config_name>. Returns 1 when it is (logged).
__archive_check_running() {
    local -n config_ref="$2"

    if [[ "${config_ref[UPGRADE_WHILE_RUNNING]:-}" != "1" ]]; then
        tree_check_running "$1"
    fi
}

# Extracts an archive into a new folder: __archive_extract <id> <file> <folder>. Returns 1 when that fails, or the
# archive is empty (logged).
__archive_extract() {
    local module_id="$1"
    local file="$2"
    local folder="$3"

    # Without --force-local, tar takes a path with a colon for a file on another host.
    local -a command=(tar --force-local -xf "$file" -C "$folder")

    if [[ "$file" == *.zip ]]; then
        command=(unzip -qo "$file" -d "$folder")
    fi

    if ! mkdir -- "$folder" || ! "${command[@]}" </dev/null >&2; then
        log_error "[$module_id] cannot extract ${file##*/}"

        return 1
    fi

    # A folder that the user cannot write to could not be moved, upgraded or removed later.
    if ! chmod -R u+rwX -- "$folder"; then
        log_error "[$module_id] cannot change the files in $folder"

        return 1
    fi

    # tar accepts some small files that are no archives.
    if [[ -z "$(find "$folder" -mindepth 1 -maxdepth 1 -print -quit)" ]]; then
        log_error "[$module_id] ${file##*/} is empty, or not an archive"

        return 1
    fi
}

##
# __archive_move_root <id> <archive_root> <stage_path>
#
# Moves the content of the root from .mp-extract into the staging folder, and deletes the rest.
#
# Returns:
#   1 when the archive has no such root, or its files cannot be moved (logged).
#
__archive_move_root() {
    local module_id="$1"
    local archive_root="$2"
    local stage_path="$3"

    local extracted="$stage_path/.mp-extract"
    local root="$extracted"
    local -a entries=()

    if [[ "$archive_root" == "*" ]]; then
        mapfile -d '' -t entries < <(find "$extracted" -mindepth 1 -maxdepth 1 -print0)

        # A link to a folder is not one.
        if (( ${#entries[@]} != 1 )) || [[ ! -d "${entries[0]}" || -L "${entries[0]}" ]]; then
            log_error "[$module_id] ARCHIVE_ROOT=* needs an archive with a single folder at the top, but this one has" \
                "${#entries[@]} entries there"

            return 1
        fi

        root="${entries[0]}"
    elif [[ -n "$archive_root" ]]; then
        root="$extracted/$archive_root"

        if [[ ! -d "$root" ]] || ! __archive_is_inside "$extracted" "$archive_root"; then
            log_error "[$module_id] the archive has no folder ARCHIVE_ROOT=$archive_root"

            return 1
        fi
    fi

    # The archive may have set the mode of the folder.
    if ! find "$root/" -mindepth 1 -maxdepth 1 -exec mv -t "$stage_path" -- {} + || ! rm -rf -- "${extracted:?}" \
        || ! chmod 755 -- "$stage_path"; then
        log_error "[$module_id] cannot move the extracted files to $stage_path"

        return 1
    fi
}

##
# __archive_check_files <id> <config_name> <stage_path> [<bin>...]
#
# Checks that the files of BIN, DESKTOP_EXEC and DESKTOP_ICON exist, and makes the programs executable: a .zip file may
# hold no modes.
#
# Returns:
#   1 when a file is missing or cannot be changed (logged). Every file is checked.
#
__archive_check_files() {
    local module_id="$1"
    local -n config_ref="$2"
    local _stage_path="$3"
    shift 3

    local -a _programs=("${@/#/BIN=}")
    local _program
    local _file
    local _failed=0

    if [[ -n "${config_ref[DESKTOP_EXEC]:-}" ]]; then
        _programs+=("DESKTOP_EXEC=${config_ref[DESKTOP_EXEC]}")
    fi

    for _program in "${_programs[@]}"; do
        _file="${_program#*=}"

        if ! __archive_is_file "$_stage_path" "$_file"; then
            log_error "[$module_id] the archive has no file $_program"
            _failed=1
        elif ! chmod a+x -- "$_stage_path/$_file"; then
            log_error "[$module_id] cannot make $_file executable"
            _failed=1
        fi
    done

    _file="${config_ref[DESKTOP_ICON]:-}"

    if [[ -n "$_file" ]] && ! __archive_is_file "$_stage_path" "$_file"; then
        log_error "[$module_id] the archive has no file DESKTOP_ICON=$_file"
        _failed=1
    fi

    return "$_failed"
}

##
# __archive_keep <id> <kept> <old_path> <stage_path>
#
# Copies the KEEP_PATH paths, newline-joined, from the old folder. Each replaces what the new version has there; one
# that the old folder does not have is skipped. A path that is a link itself is copied as a link.
#
# Returns:
#   1 when a path leaves one of the folders or cannot be copied (logged).
#
__archive_keep() {
    local module_id="$1"
    local kept="$2"
    local old_path="$3"
    local stage_path="$4"

    local path
    local parent

    while IFS= read -r path; do
        path="${path%/}"

        if [[ -z "$path" || ( ! -e "$old_path/$path" && ! -L "$old_path/$path" ) ]]; then
            continue
        fi

        parent="$(dirname -- "$path")"

        if [[ "${path##*/}" == @(.|..) ]] || ! __archive_is_inside "$old_path" "$parent" \
            || ! __archive_is_inside "$stage_path" "$parent"; then
            log_error "[$module_id] KEEP_PATH=$path leaves the install folder"

            return 1
        fi

        if ! mkdir -p -- "$stage_path/$parent" || ! rm -rf -- "${stage_path:?}/${path:?}" \
            || ! cp -aT -- "$old_path/$path" "$stage_path/$path"; then
            log_error "[$module_id] cannot keep $path of the installed version"

            return 1
        fi
    done <<< "$kept"
}

# Whether a path in a folder is a file of that folder: __archive_is_file <folder> <path>.
__archive_is_file() {
    [[ -f "$1/$2" ]] && __archive_is_inside "$1" "$2"
}

# Whether a path in a folder stays in it, also through the links that an archive may hold (D137):
# __archive_is_inside <folder> <path>. The path need not exist.
__archive_is_inside() {
    local folder
    local resolved

    folder="$(realpath -e -- "$1")" && resolved="$(realpath -m -- "$1/$2")" || return 1

    [[ "$resolved/" == "$folder"/* ]]
}
