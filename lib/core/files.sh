#!/usr/bin/env bash
#
# Files that the hooks of a module create outside its install folder. A hook notes a file with mp_record_file before it
# creates it, in the .files folder of the module's work directory: mp needs the note for the undo, also after Ctrl-C in
# the middle of the hook (D151). A path in the home folder is changed as the user, any other with sudo.

if [[ -n "${__MP_CORE_FILES_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_FILES_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/registry.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/system.sh"

##
# files_note <id> <work_dir> <path>
#
# Notes a file that a hook is about to create or to write again. Called in the process of the hook, by mp_record_file.
#
# Parameters:
#   id          Module ID.
#   work_dir    Work directory of the module.
#   path        Path of the file; a system path without MP_SYSTEM_ROOT.
#
# Returns:
#   1 when something is there that mp did not record for this module (logged as a warning): it is not the module's, so
#     the hook must not change it (D150).
#   2 when the path is not valid, nobody can tell what is there, or it cannot be noted (logged).
#
files_note() {
    local module_id="$1"
    local work_dir="$2"
    local path="$3"

    local notes="$work_dir/.files"
    local -A files_registry=()
    local target

    files_check_path "$module_id" "$path" || return 2
    target="$(__files_target "$path")" || return 2

    if ! __files_can_look "$target"; then
        log_error "[$module_id] cannot look into the folder of $path"

        return 2
    fi

    if [[ -d "$target" && ! -L "$target" ]]; then
        log_error "[$module_id] $path is a folder, not a file"

        return 2
    fi

    if [[ -f "$notes/written" ]] && __files_has "$(< "$notes/written")" "$path"; then
        return 0
    fi

    if registry_exists "$module_id"; then
        registry_load "$module_id" files_registry || return 2
    fi

    if [[ -e "$target" || -L "$target" ]] && ! __files_has "${files_registry[FILE]:-}" "$path"; then
        log_warn "[$module_id] $path exists already, but mp did not create it for this module, so it is not changed"

        return 1
    fi

    if ! mkdir -p -- "$notes" || ! printf '%s\n' "$path" >> "$notes/written"; then
        log_error "[$module_id] cannot write $notes/written"

        return 2
    fi
}

##
# files_undo <id> <work_dir>
#
# Deletes the noted files that the registry entry of the module does not have. One that it has keeps what the hook
# wrote. Can run again after an interruption (D132), and does nothing when nothing was noted.
#
# Parameters:
#   id          Module ID.
#   work_dir    Work directory of the module.
#
# Returns:
#   1 when a file cannot be deleted, or the registry entry is broken (logged).
#
files_undo() {
    local module_id="$1"
    local notes="$2/.files"

    local -A files_registry=()
    local -a paths=()
    local path
    local failed=0

    [[ -f "$notes/written" ]] || return 0
    mapfile -t paths < "$notes/written"

    if registry_exists "$module_id"; then
        registry_load "$module_id" files_registry || return 1
    fi

    for path in "${paths[@]}"; do
        if ! __files_has "${files_registry[FILE]:-}" "$path"; then
            files_remove "$module_id" "$path" || failed=1
        fi
    done

    if (( failed )); then
        return 1
    fi

    rm -f -- "$notes/written"
}

##
# files_record <id> <work_dir> <record_name>
#
# Finds the files that belong to the module now: the recorded and the noted ones that exist. A recorded one stays, also
# when no hook named it again, or nothing would delete it later.
#
# Parameters:
#   id             Module ID.
#   work_dir       Work directory of the module.
#   record_name    Associative array of the new entry. It gets FILE, or loses it when there is no file.
#
# Returns:
#   1 when the registry entry is broken (logged).
#
# shellcheck disable=SC2034,SC2178 # record_ref fills the caller's array
files_record() {
    local module_id="$1"
    local _notes="$2/.files"
    local -n record_ref="$3"

    local -A files_registry=()
    local -a _paths=()
    local -a _noted=()
    local _path
    local _target
    local _found=""

    if registry_exists "$module_id"; then
        registry_load "$module_id" files_registry || return 1
    fi

    if [[ -n "${files_registry[FILE]:-}" ]]; then
        mapfile -t _paths <<< "${files_registry[FILE]}"
    fi

    if [[ -f "$_notes/written" ]]; then
        mapfile -t _noted < "$_notes/written"
    fi

    for _path in "${_paths[@]}" "${_noted[@]}"; do
        _target="$(__files_target "$_path")" || return 1

        if __files_may_exist "$_target" && ! __files_has "$_found" "$_path"; then
            _found+="${_found:+$'\n'}$_path"
        fi
    done

    unset 'record_ref[FILE]'

    if [[ -n "$_found" ]]; then
        record_ref[FILE]="$_found"
    fi
}

##
# files_check_path <id> <path>
#
# Checks the path of a file, from a hook or a registry entry that may be damaged.
#
# Parameters:
#   id      Module ID, for errors.
#   path    Path of one file.
#
# Returns:
#   1 when it is not absolute, has a component that is empty, "." or "..", or could not be recorded (logged).
#
files_check_path() {
    local LC_ALL=C

    if [[ "$2" != /* || "$2/" == *//* || "$2/" == */@(.|..)/* || "$2" == *[[:cntrl:]]* \
        || ( "$2" == *\"* && "$2" == *\'* ) ]]; then
        log_error "[$1] not a valid path of a file: ${2//[[:cntrl:]]/?}"

        return 1
    fi
}

##
# files_remove <id> <path>
#
# Deletes a file that a hook created. One that is gone is not an error. A folder that has its path by now is not from
# mp, so it stays, with a warning.
#
# Parameters:
#   id      Module ID.
#   path    Recorded or noted path.
#
# Returns:
#   1 when the path is not valid, or the file cannot be deleted (logged).
#
files_remove() {
    local module_id="$1"
    local path="$2"

    local target

    files_check_path "$module_id" "$path" || return 1
    target="$(__files_target "$path")" || return 1
    __files_may_exist "$target" || return 0

    if [[ -d "$target" && ! -L "$target" ]]; then
        log_warn "[$module_id] $path is a folder by now, so it stays"

        return 0
    fi

    if files_needs_sudo "$path"; then
        system_remove "$path"

        return $?
    fi

    if ! rm -f -- "${target:?}"; then
        log_error "[$module_id] cannot delete $path"

        return 1
    fi
}

##
# files_needs_sudo <path>
#
# Parameters:
#   path    Recorded or noted path.
#
# Returns:
#   1 when the file is in the home folder, so the user can delete it.
#
files_needs_sudo() {
    [[ -z "${HOME:-}" || "$1" != "${HOME%/}"/* ]]
}

# Prints where a file is: a system path gets the prefix MP_SYSTEM_ROOT.
__files_target() {
    if files_needs_sudo "$1"; then
        mp_system_path "$1"
    else
        printf '%s\n' "$1"
    fi
}

# Whether the user can tell what is at a path: the closest folder above it that exists must be open to them.
__files_can_look() {
    local dir="${1%/*}"

    while [[ -n "$dir" && ! -d "$dir" ]]; do
        dir="${dir%/*}"
    done

    [[ -x "${dir:-/}" ]]
}

# Whether something is at a path, or may be, because the user cannot look into its folder.
__files_may_exist() {
    [[ -e "$1" || -L "$1" ]] || ! __files_can_look "$1"
}

# Whether newline-joined paths hold a path: __files_has <paths> <path>.
__files_has() {
    [[ $'\n'"$1"$'\n' == *$'\n'"$2"$'\n'* ]]
}
