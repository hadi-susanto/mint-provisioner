#!/usr/bin/env bash
#
# Links in the bin folder to the commands of a module. What a run did is noted in the .link folder of the module's work
# directory, for link_undo and link_commit.

if [[ -n "${__MP_INTEGRATE_LINK_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_INTEGRATE_LINK_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/paths.sh"
# shellcheck source=lib/core/registry.sh
source "$MP_LIB/core/registry.sh"

# 1 once this run has warned about PATH.
declare -g __LINK_PATH_CHECKED=0

##
# link_check <id> <name>
#
# Checks that a link can be created: nothing has its path, or a link that is recorded for this module and still points
# into its install folder.
#
# Parameters:
#   id      Module ID.
#   name    Name of the link.
#
# Returns:
#   1 when something else is there, or the registry entry is broken (logged).
#
link_check() {
    local module_id="$1"
    local name="$2"

    local -A link_registry=()
    local path

    path="$(mp_bin_dir)" || return 1
    path="${path%/}/$name"

    if [[ ! -e "$path" && ! -L "$path" ]]; then
        return 0
    fi

    if registry_exists "$module_id"; then
        registry_load "$module_id" link_registry || return 1
    fi

    if [[ $'\n'"${link_registry[LINK]:-}"$'\n' != *$'\n'"$path"$'\n'* ]] \
        || ! __link_points_into "$path" "${link_registry[INSTALL_PATH]:-}"; then
        log_error "[$module_id] $path exists already, but it is not a link that mp made for this module; delete it when" \
            "you do not need it, then try again"

        return 1
    fi
}

##
# link_prepare <id> <work_dir> <record_name>
#
# Starts the links of a new version. Call it once before link_bin.
#
# Parameters:
#   id             Module ID.
#   work_dir       Work directory of the module, for the notes of link_undo and link_commit.
#   record_name    Associative array of the new entry. It loses LINK: an upgrade starts with a copy of the old entry, and
#                  a link that the new version does not have would stay in it.
#
# Returns:
#   1 when the registry entry is broken, or the notes cannot be written (logged).
#
# shellcheck disable=SC2034,SC2178 # record_ref is the caller's array
link_prepare() {
    local module_id="$1"
    local _notes="$2/.link"
    local -n record_ref="$3"

    local -A link_registry=()

    if registry_exists "$module_id"; then
        registry_load "$module_id" link_registry || return 1
    fi

    if ! mkdir -p -- "$_notes/replaced" || ! printf '%s\n' "${link_registry[INSTALL_PATH]:-}" > "$_notes/path" \
        || ! printf '%s\n' "${link_registry[LINK]:-}" > "$_notes/recorded" || ! : > "$_notes/written"; then
        log_error "[$module_id] cannot write $_notes"

        return 1
    fi

    unset 'record_ref[LINK]'
}

##
# link_bin <id> <target> <name> <work_dir> <record_name>
#
# Links a command into the bin folder, which is created when needed. Warns once per run when that is not on PATH.
#
# Parameters:
#   id             Module ID.
#   target         Absolute path of the command.
#   name           Name of the link.
#   work_dir       The work directory given to link_prepare.
#   record_name    Associative array that gets the link, in LINK.
#
# Returns:
#   1 when link_check refuses the link, or it cannot be created (logged).
#
# shellcheck disable=SC2034,SC2178 # record_ref fills the caller's array
link_bin() {
    local module_id="$1"
    local _target="$2"
    local _name="$3"
    local _notes="$4/.link"
    local -n record_ref="$5"

    local _dir
    local _path
    local _created=0

    # Again, because the confirmation may have waited for a long time.
    link_check "$module_id" "$_name" || return 1
    _dir="$(mp_bin_dir)" || return 1
    _path="${_dir%/}/$_name"

    if [[ ! -d "$_dir" ]]; then
        _created=1
    fi

    # Noted before the change, so that link_undo knows that there may be one.
    if ! mkdir -p -- "$_dir" || ! __link_save "$_path" "$_notes/replaced/$_name" \
        || ! printf '%s\n' "$_path" >> "$_notes/written" || ! ln -sfnT -- "$_target" "$_path"; then
        log_error "[$module_id] cannot create the link $_path"

        return 1
    fi

    record_ref[LINK]+="${record_ref[LINK]:+$'\n'}$_path"
    __link_check_path "$_dir" "$_created"
}

##
# link_undo <id> <work_dir>
#
# Deletes the links that link_bin created and restores those it replaced. Can run again after an interruption, and does
# nothing when there is nothing to undo.
#
# Parameters:
#   id          Module ID.
#   work_dir    The work directory given to link_prepare.
#
# Returns:
#   1 when a link cannot be changed (logged).
#
link_undo() {
    local module_id="$1"
    local notes="$2/.link"

    local -a paths=()
    local path
    local saved
    local failed=0

    [[ -f "$notes/written" ]] || return 0
    mapfile -t paths < "$notes/written"

    for path in "${paths[@]}"; do
        saved="$notes/replaced/${path##*/}"

        if [[ -L "$saved" ]]; then
            ln -sfnT -- "$(readlink -- "$saved")" "$path" || failed=1
        else
            rm -f -- "$path" || failed=1
        fi
    done

    if (( failed )); then
        log_error "[$module_id] cannot put back every link"

        return 1
    fi

    rm -f -- "$notes/written"
}

##
# link_commit <id> <work_dir>
#
# Deletes the recorded links that the new version does not have any more, once it is recorded.
#
# Parameters:
#   id          Module ID.
#   work_dir    The work directory given to link_prepare.
#
# Returns:
#   1 when a link cannot be deleted (logged).
#
link_commit() {
    local module_id="$1"
    local notes="$2/.link"

    local -a paths=()
    local written
    local path
    local failed=0

    [[ -f "$notes/written" ]] || return 0
    mapfile -t paths < "$notes/recorded"
    written="$(< "$notes/written")"

    for path in "${paths[@]}"; do
        if [[ -n "$path" && $'\n'"$written"$'\n' != *$'\n'"$path"$'\n'* ]]; then
            link_remove "$module_id" "$path" "$(< "$notes/path")" || failed=1
        fi
    done

    return "$failed"
}

##
# link_remove <id> <path> <install_path>
#
# Deletes a recorded link. Anything else that has its path by now is not from mp, so it stays, with a warning.
#
# Parameters:
#   id              Module ID.
#   path            Recorded LINK.
#   install_path    Recorded INSTALL_PATH. It may be gone already.
#
# Returns:
#   1 when the link cannot be deleted (logged).
#
link_remove() {
    local module_id="$1"
    local path="$2"
    local install_path="$3"

    if [[ ! -e "$path" && ! -L "$path" ]]; then
        return 0
    fi

    if ! __link_points_into "$path" "$install_path"; then
        log_warn "[$module_id] $path is not the link that mp made, so it stays"

        return 0
    fi

    if ! rm -f -- "${path:?}"; then
        log_error "[$module_id] cannot delete $path"

        return 1
    fi
}

# Whether a path is a link into a folder. Compares the text of the link, because the folder may be gone. Returns 1 when
# it is not: __link_points_into <path> <folder>.
__link_points_into() {
    [[ -n "$2" && -L "$1" && "$(readlink -- "$1")" == "$2"/* ]]
}

# Copies a link that will be replaced, if there is one: __link_save <path> <copy>.
__link_save() {
    if [[ -L "$1" ]]; then
        ln -sfnT -- "$(readlink -- "$1")" "$2"
    fi
}

# Warns when the bin folder is not on PATH: __link_check_path <folder> <created>.
__link_check_path() {
    local dir="${1%/}"
    local created="$2"

    if (( __LINK_PATH_CHECKED )); then
        return 0
    fi

    __LINK_PATH_CHECKED=1

    if [[ ":$PATH:" == *":$dir:"* || ":$PATH:" == *":$dir/:"* ]]; then
        return 0
    fi

    # The stock ~/.profile adds this folder, but only when it exists at login.
    if (( created )) && [[ "$dir" == "${HOME:-}/.local/bin" ]]; then
        log_warn "$dir is new, so its commands are found only after you log out and in again"
    else
        log_warn "$dir is not on PATH, so its commands are not found by name; add it to PATH"
    fi
}
