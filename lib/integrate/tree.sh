#!/usr/bin/env bash
#
# The install folder of a module, <install dir>/<id>. A strategy fills a staging folder beside it, which then takes its
# place by renaming, so the old version stays complete until the new one is recorded (D103). What a run did is noted in
# the .tree folder of the module's work directory, for tree_undo and tree_commit.

if [[ -n "${__MP_INTEGRATE_TREE_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_INTEGRATE_TREE_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/paths.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/registry.sh"

##
# tree_check <id>
#
# Checks before the confirmation that the install folder of a module is free, or its own. Warns when MP_INSTALL_DIR names
# another folder than the one where the module is installed, because the module stays there (D130).
#
# Parameters:
#   id    Module ID.
#
# Returns:
#   1 when mp did not record the folder for this module, or the registry entry is broken (logged).
#
tree_check() {
    local module_id="$1"

    local recorded_dir
    local wanted_dir

    __tree_check_owner "$module_id" || return 1
    registry_install_dir "$module_id" recorded_dir || return 1
    wanted_dir="$(mp_install_dir)" || return 1

    if [[ "${recorded_dir%/}" != "${wanted_dir%/}" ]]; then
        log_warn "[$module_id] stays in $recorded_dir, although the install folder is $wanted_dir now; to move it, run" \
            "'mp remove $module_id', then 'mp install $module_id'"
    fi
}

##
# tree_stage <id> <work_dir> <result_name>
#
# Creates an empty staging folder for the new version. First repairs what a crash left behind: an old version without a
# current one is put back, and anything else is deleted.
#
# Parameters:
#   id             Module ID.
#   work_dir       Work directory of the module, for the notes of tree_undo and tree_commit.
#   result_name    Variable to fill with the path of the staging folder.
#
# Returns:
#   1 when a folder cannot be changed (logged).
#
# shellcheck disable=SC2034,SC2178 # result_ref fills the caller's variable
tree_stage() {
    local module_id="$1"
    local _notes="$2/.tree"
    local -n result_ref="$3"

    local stage_dir
    local _new
    local _old

    registry_install_dir "$module_id" stage_dir || return 1
    stage_dir="${stage_dir%/}"
    _new="$stage_dir/.$module_id.new"
    _old="$stage_dir/.$module_id.old"

    if ! mkdir -p -- "$stage_dir" "$_notes"; then
        log_error "[$module_id] cannot create $stage_dir"

        return 1
    fi

    if __tree_exists "$_old" && ! __tree_exists "$stage_dir/$module_id"; then
        log_warn "[$module_id] an earlier run was interrupted; its old version is put back"
        __tree_rename "$module_id" "$_old" "$stage_dir/$module_id" || return 1
    fi

    if ! rm -rf -- "${_old:?}" "${_new:?}" || ! printf '%s\n' "$stage_dir/$module_id" > "$_notes/path" \
        || ! mkdir -- "$_new"; then
        log_error "[$module_id] cannot prepare $_new"

        return 1
    fi

    result_ref="$_new"
}

##
# tree_place <id> <work_dir> <record_name>
#
# Puts the staging folder in place. The old version stays beside it until tree_commit.
#
# Parameters:
#   id             Module ID.
#   work_dir       The work directory given to tree_stage.
#   record_name    Associative array that gets INSTALL_PATH.
#
# Returns:
#   1 when mp did not record the existing folder for this module, or a folder cannot be renamed (logged).
#
# shellcheck disable=SC2034,SC2178 # record_ref fills the caller's array
tree_place() {
    local module_id="$1"
    local _notes="$2/.tree"
    local -n record_ref="$3"

    local _path
    local _dir

    # Again, because the confirmation may have waited for a long time.
    __tree_check_owner "$module_id" || return 1
    _path="$(< "$_notes/path")" || return 1
    _dir="${_path%/*}"

    # Before the first rename, so that tree_undo knows that there may be one.
    if ! : > "$_notes/placed"; then
        log_error "[$module_id] cannot write $_notes/placed"

        return 1
    fi

    if __tree_exists "$_path"; then
        __tree_rename "$module_id" "$_path" "$_dir/.$module_id.old" || return 1
    fi

    __tree_rename "$module_id" "$_dir/.$module_id.new" "$_path" || return 1
    record_ref[INSTALL_PATH]="$_path"
}

##
# tree_undo <id> <work_dir>
#
# Puts the old version back and deletes the new one, also when only a later step failed. The folders tell how far
# tree_place came:
#
#   Stopped                 <id>    .<id>.new    .<id>.old    Undo
#   before the renames      old     new          -            delete .new
#   between the renames     -       new          old          .old -> <id>, delete .new
#   after the renames       new     -            old          <id> -> .new, .old -> <id>, delete .new
#
# A first install has no old version, so only the new one is deleted. Does nothing when nothing was staged. An
# interrupted undo can run again.
#
# Parameters:
#   id          Module ID.
#   work_dir    The work directory given to tree_stage.
#
# Returns:
#   1 when a folder cannot be changed (logged).
#
tree_undo() {
    local module_id="$1"
    local notes="$2/.tree"

    local path
    local new
    local old

    [[ -f "$notes/path" ]] || return 0
    path="$(< "$notes/path")"
    new="${path%/*}/.$module_id.new"
    old="${path%/*}/.$module_id.old"

    # Without this note the run changed nothing, and an old version is that of another run.
    if [[ -f "$notes/placed" ]]; then
        if ! __tree_exists "$new" && __tree_exists "$path"; then
            __tree_rename "$module_id" "$path" "$new" || return 1
        fi

        if ! __tree_exists "$path" && __tree_exists "$old"; then
            __tree_rename "$module_id" "$old" "$path" || return 1
        fi

        # Before .new is deleted: with this note but without .new, a second undo would take the old version for the new.
        rm -f -- "$notes/placed" || return 1
    fi

    if ! rm -rf -- "${new:?}"; then
        log_error "[$module_id] cannot delete $new"

        return 1
    fi

    rm -f -- "$notes/path"
}

##
# tree_commit <id> <work_dir>
#
# Deletes the old version, once the new one is recorded. Does nothing when nothing was placed.
#
# Parameters:
#   id          Module ID.
#   work_dir    The work directory given to tree_stage.
#
# Returns:
#   1 when it cannot be deleted (logged).
#
tree_commit() {
    local module_id="$1"
    local notes="$2/.tree"

    local old

    [[ -f "$notes/placed" ]] || return 0
    old="$(< "$notes/path")"
    old="${old%/*}/.$module_id.old"

    if ! rm -rf -- "${old:?}"; then
        log_error "[$module_id] cannot delete $old"

        return 1
    fi
}

##
# tree_remove <id> <path>
#
# Deletes a recorded install folder, and what a crash may have left beside it. A folder that is gone is not an error.
#
# Parameters:
#   id      Module ID.
#   path    Recorded INSTALL_PATH.
#
# Returns:
#   1 when the path cannot be that of the module, or a folder cannot be deleted (logged).
#
tree_remove() {
    local module_id="$1"
    local path="$2"

    local dir="${path%/*}"

    registry_check_path "$module_id" "$path" || return 1

    if ! rm -rf -- "${path:?}" "$dir/.${module_id:?}.old" "$dir/.${module_id:?}.new"; then
        log_error "[$module_id] cannot delete $path"

        return 1
    fi
}

##
# tree_find_running <path> <result_name>
#
# Finds the programs that run from a folder: the processes of the user whose executable is in it. A working directory in
# the folder does not count, or an open terminal would. Neither does a script that an interpreter of the system runs.
#
# Parameters:
#   path           The folder. It may be gone.
#   result_name    Indexed array to fill, reset first, with "<name> (<process ID>)".
#
# shellcheck disable=SC2034,SC2178 # running_ref fills the caller's array
tree_find_running() {
    local -n running_ref="$2"

    local -a _lines=()
    local _folder
    local _line
    local _program

    running_ref=()

    # /proc has the path without symlinks.
    _folder="$(realpath -e -- "$1" 2>/dev/null)" || return 0

    # Each line is "/proc/<process ID> <executable>". That of another user cannot be read, and a process may end
    # meanwhile.
    mapfile -d '' -t _lines < <(find /proc/[0-9]* -maxdepth 1 -name exe -printf '%h %l\0' 2>/dev/null)

    for _line in "${_lines[@]}"; do
        _program="${_line#* }"

        if [[ "$_program" == "$_folder"/* ]]; then
            _program="${_program##*/}"
            _line="${_line%% *}"
            running_ref+=("${_program//[[:cntrl:]]/ } (${_line##*/})")
        fi
    done
}

##
# tree_check_running <id>
#
# Checks that no program runs from the recorded install folder of a module, so that it can be replaced (D133).
#
# Parameters:
#   id    Module ID.
#
# Returns:
#   1 when one does, or the registry entry is broken (logged).
#
tree_check_running() {
    local module_id="$1"

    local -A tree_registry=()
    local -a tree_running=()
    local programs

    if registry_exists "$module_id"; then
        registry_load "$module_id" tree_registry || return 1
    fi

    if [[ -z "${tree_registry[INSTALL_PATH]:-}" ]]; then
        return 0
    fi

    tree_find_running "${tree_registry[INSTALL_PATH]}" tree_running

    if (( ${#tree_running[@]} > 0 )); then
        printf -v programs '%s, ' "${tree_running[@]}"
        log_error "[$module_id] is running, so its files cannot be replaced; close it, then try again: ${programs%, }"

        return 1
    fi
}

# Checks that the install folder does not exist, or is recorded for this module. Returns 1 otherwise (logged).
__tree_check_owner() {
    local module_id="$1"

    local -A tree_registry=()
    local path

    if registry_exists "$module_id"; then
        registry_load "$module_id" tree_registry || return 1
    fi

    # A recorded folder is the module's own.
    if [[ -n "${tree_registry[INSTALL_PATH]:-}" ]]; then
        registry_check_path "$module_id" "${tree_registry[INSTALL_PATH]}"

        return $?
    fi

    path="$(mp_install_dir)" || return 1
    path="${path%/}/$module_id"

    if __tree_exists "$path"; then
        log_error "[$module_id] $path exists already, but mp did not record it; delete it when you do not need it, then" \
            "try again"

        return 1
    fi
}

##
# tree_is_inside <folder> <path>
#
# Checks that a path in a folder stays in it, also through the links that an archive may hold (D137).
#
# Parameters:
#   folder    Folder that exists.
#   path      Path relative to it, which need not exist.
#
# Returns:
#   1 when it does not.
#
tree_is_inside() {
    local folder
    local resolved

    folder="$(realpath -e -- "$1")" && resolved="$(realpath -m -- "$1/$2")" || return 1

    [[ "$resolved/" == "$folder"/* ]]
}

# Whether something has this path, also a link to nothing.
__tree_exists() {
    [[ -e "$1" || -L "$1" ]]
}

# Renames a folder: __tree_rename <id> <from> <to>. Returns 1 when that fails (logged).
__tree_rename() {
    if ! mv -T -- "$2" "$3"; then
        log_error "[$1] cannot rename $2 to $3"

        return 1
    fi
}
