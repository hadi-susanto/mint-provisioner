#!/usr/bin/env bash
#
# The menu entry of a module, mp-<id>.desktop in the applications folder of the user (D30). What a run did is noted in
# the .desktop folder of the module's work directory, for desktop_undo and desktop_commit. A hook may change the entry
# after desktop_install, so nothing here depends on its content.

if [[ -n "${__MP_INTEGRATE_DESKTOP_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_INTEGRATE_DESKTOP_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/paths.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/registry.sh"

##
# desktop_check <id>
#
# Checks that the entry can be written: nothing has its path, or a file that is recorded for this module.
#
# Parameters:
#   id    Module ID.
#
# Returns:
#   1 when something else is there, or the registry entry is broken (logged).
#
desktop_check() {
    local module_id="$1"

    local -A desktop_registry=()
    local path

    path="$(__desktop_path "$module_id")" || return 1

    if [[ ! -e "$path" && ! -L "$path" ]]; then
        return 0
    fi

    if registry_exists "$module_id"; then
        registry_load "$module_id" desktop_registry || return 1
    fi

    if [[ "${desktop_registry[DESKTOP]:-}" != "$path" || ! -f "$path" || -L "$path" ]]; then
        log_error "[$module_id] $path exists already, but it is not a menu entry that mp made for this module; delete it" \
            "when you do not need it, then try again"

        return 1
    fi
}

##
# desktop_check_path <id> <path>
#
# Checks a recorded DESKTOP, so a damaged entry cannot name a file that is not the module's.
#
# Parameters:
#   id      Module ID.
#   path    Value of DESKTOP.
#
# Returns:
#   1 when it is not an absolute path that ends in /mp-<id>.desktop (logged).
#
desktop_check_path() {
    if [[ "$2" != /*/"mp-$1.desktop" ]]; then
        log_error "[$1] the recorded DESKTOP is not a menu entry of this module: $2"

        return 1
    fi
}

##
# desktop_prepare <id> <work_dir> <record_name>
#
# Starts the menu entry of a new version, also of one that has none. Call it once before desktop_install.
#
# Parameters:
#   id             Module ID.
#   work_dir       Work directory of the module, for the notes of desktop_undo and desktop_commit.
#   record_name    Associative array of the new entry. It loses DESKTOP: an upgrade starts with a copy of the old entry.
#
# Returns:
#   1 when the registry entry is broken, or the notes cannot be written (logged).
#
# shellcheck disable=SC2034,SC2178 # record_ref is the caller's array
desktop_prepare() {
    local module_id="$1"
    local _notes="$2/.desktop"
    local -n record_ref="$3"

    local -A desktop_registry=()

    if registry_exists "$module_id"; then
        registry_load "$module_id" desktop_registry || return 1
    fi

    if ! mkdir -p -- "$_notes" || ! rm -f -- "$_notes/written" "$_notes/replaced" \
        || ! printf '%s\n' "${desktop_registry[DESKTOP]:-}" > "$_notes/recorded"; then
        log_error "[$module_id] cannot write $_notes"

        return 1
    fi

    unset 'record_ref[DESKTOP]'
}

##
# desktop_install <id> <config_name> <work_dir> <record_name>
#
# Writes the menu entry. The one that it replaces is kept for desktop_undo.
#
# Parameters:
#   id             Module ID.
#   config_name    Associative array filled by module_load, with the placeholders replaced: NAME, DESCRIPTION, and
#                  DESKTOP_EXEC, DESKTOP_ARG, DESKTOP_ICON, DESKTOP_CATEGORIES, DESKTOP_WM_CLASS and DESKTOP_TERMINAL.
#   work_dir       The work directory given to desktop_prepare.
#   record_name    Associative array with INSTALL_PATH, which the program and the icon are relative to. It gets DESKTOP.
#
# Returns:
#   1 when desktop_check refuses the entry, or it cannot be written (logged).
#
# shellcheck disable=SC2034,SC2178 # record_ref fills the caller's array
desktop_install() {
    local module_id="$1"
    local _config_name="$2"
    local _notes="$3/.desktop"
    local -n record_ref="$4"

    local _path

    # Again, because the confirmation may have waited for a long time.
    desktop_check "$module_id" || return 1
    _path="$(__desktop_path "$module_id")" || return 1

    # Noted before the change, so that desktop_undo knows that there may be one.
    if ! mkdir -p -- "${_path%/*}" || ! __desktop_save "$_path" "$_notes/replaced" \
        || ! __desktop_print "$_config_name" "${record_ref[INSTALL_PATH]}" > "$_notes/new" \
        || ! printf '%s\n' "$_path" > "$_notes/written" || ! install -m 644 -T -- "$_notes/new" "$_path"; then
        log_error "[$module_id] cannot write the menu entry $_path"

        return 1
    fi

    record_ref[DESKTOP]="$_path"
}

##
# desktop_undo <id> <work_dir>
#
# Deletes the entry that desktop_install wrote, or puts back the one that it replaced. Can run again after an
# interruption, and does nothing when there is nothing to undo.
#
# Parameters:
#   id          Module ID.
#   work_dir    The work directory given to desktop_prepare.
#
# Returns:
#   1 when the entry cannot be changed (logged).
#
desktop_undo() {
    local module_id="$1"
    local notes="$2/.desktop"

    local path
    local failed=0

    [[ -f "$notes/written" ]] || return 0
    path="$(< "$notes/written")"

    if [[ -f "$notes/replaced" ]]; then
        cp -pT -- "$notes/replaced" "$path" || failed=1
    else
        rm -f -- "$path" || failed=1
    fi

    if (( failed )); then
        log_error "[$module_id] cannot put back the menu entry $path"

        return 1
    fi

    rm -f -- "$notes/written"
}

##
# desktop_commit <id> <work_dir>
#
# Deletes the recorded entry when the new version did not write it again, once that version is recorded.
#
# Parameters:
#   id          Module ID.
#   work_dir    The work directory given to desktop_prepare.
#
# Returns:
#   1 when it cannot be deleted (logged).
#
desktop_commit() {
    local module_id="$1"
    local notes="$2/.desktop"

    local recorded
    local written=""

    [[ -f "$notes/recorded" ]] || return 0
    recorded="$(< "$notes/recorded")"

    if [[ -f "$notes/written" ]]; then
        written="$(< "$notes/written")"
    fi

    if [[ -n "$recorded" && "$recorded" != "$written" ]]; then
        desktop_remove "$module_id" "$recorded"
    fi
}

##
# desktop_remove <id> <path>
#
# Deletes a recorded menu entry. One that is gone is not an error.
#
# Parameters:
#   id      Module ID.
#   path    Recorded DESKTOP.
#
# Returns:
#   1 when the path cannot be that of the module, or the file cannot be deleted (logged).
#
desktop_remove() {
    local module_id="$1"
    local path="$2"

    desktop_check_path "$module_id" "$path" || return 1

    if ! rm -f -- "${path:?}"; then
        log_error "[$module_id] cannot delete $path"

        return 1
    fi
}

# Prints the path of a module's entry.
__desktop_path() {
    local dir

    dir="$(mp_applications_dir)" || return 1

    printf '%s/mp-%s.desktop\n' "$dir" "$1"
}

# Copies an entry that will be replaced, if there is one: __desktop_save <path> <copy>.
__desktop_save() {
    if [[ -f "$1" ]]; then
        cp -pT -- "$1" "$2"
    fi
}

# Prints the content of an entry: __desktop_print <config_name> <install_path>.
__desktop_print() {
    local -n config_ref="$1"
    local _install_path="$2"

    local _exec
    local _arg
    local _terminal=false

    _exec="$(__desktop_quote "$_install_path/${config_ref[DESKTOP_EXEC]}")"

    if [[ -n "${config_ref[DESKTOP_ARG]:-}" ]]; then
        while IFS= read -r _arg; do
            # A field code must not be quoted.
            if [[ "$_arg" != %[fFuU] ]]; then
                _arg="$(__desktop_quote "$_arg")"
            fi

            _exec+=" $_arg"
        done <<< "${config_ref[DESKTOP_ARG]}"
    fi

    printf '%s\n' "[Desktop Entry]" "Type=Application"
    __desktop_print_key Name "${config_ref[NAME]}"
    __desktop_print_key Comment "${config_ref[DESCRIPTION]}"
    __desktop_print_key Exec "$_exec"

    if [[ -n "${config_ref[DESKTOP_ICON]:-}" ]]; then
        __desktop_print_key Icon "$_install_path/${config_ref[DESKTOP_ICON]}"
    fi

    if [[ "${config_ref[DESKTOP_TERMINAL]:-}" == "1" ]]; then
        _terminal=true
    fi

    __desktop_print_key Terminal "$_terminal"
    __desktop_print_key Categories "${config_ref[DESKTOP_CATEGORIES]:-}"
    __desktop_print_key StartupWMClass "${config_ref[DESKTOP_WM_CLASS]:-}"
}

# Prints a line of an entry, or nothing without a value. A backslash starts an escape sequence in every value.
__desktop_print_key() {
    if [[ -n "$2" ]]; then
        printf '%s=%s\n' "$1" "${2//\\/\\\\}"
    fi
}

# Prints one argument of Exec, quoted when it needs to be. The backslashes are for the quotes alone; __desktop_print_key
# escapes them again.
# shellcheck disable=SC1003 # a backslash, not an escaped quote
__desktop_quote() {
    local LC_ALL=C
    local text="${1//%/%%}"
    local char

    if [[ ! "$text" =~ [^A-Za-z0-9_./:=@%+,-] ]]; then
        printf '%s' "$text"

        return 0
    fi

    for char in '\' '"' '`' '$'; do
        text="${text//"$char"/"\\$char"}"
    done

    printf '"%s"' "$text"
}
