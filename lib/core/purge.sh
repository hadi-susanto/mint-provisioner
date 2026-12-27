#!/usr/bin/env bash
#
# The user's files that `mp remove --purge` deletes: the PURGE_PATH values of a module, relative to $HOME. The paths
# come from the reviewed catalog, so one inside $HOME is trusted; the checks keep a mistake from leaving $HOME (D92).
# Finding and deleting are separate, because only what the user confirmed may be deleted (D93).

if [[ -n "${__MP_CORE_PURGE_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_PURGE_LOADED=1

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"

##
# purge_find <id> <values> <paths_name>
#
# Finds the files and folders that match the purge paths of a module. Changes nothing.
#
# Parameters:
#   id            Module ID, for errors.
#   values        PURGE_PATH values, newline-joined, with the placeholders replaced; may be empty.
#   paths_name    Indexed array to fill, reset first, with the absolute path of each match, once.
#
# Returns:
#   1 when a path is refused or $HOME cannot be used. Every problem is logged.
#
# shellcheck disable=SC2034 # paths_ref fills the caller's array
purge_find() {
    local module_id="$1"
    local _values="$2"
    local -n paths_ref="$3"

    local purge_home
    local -a _matches
    local -A _seen=()
    local _value
    local _match
    local _problem
    local _failed=0

    paths_ref=()

    if [[ -z "$_values" ]]; then
        return 0
    fi

    __purge_find_home "$module_id" purge_home || return $?

    while IFS= read -r _value; do
        _problem="$(__purge_value_problem "$_value")"

        if [[ -n "$_problem" ]]; then
            log_error "[$module_id] refusing to purge \"$_value\": $_problem"
            _failed=1
            continue
        fi

        # rm -rf link/ would empty the folder that the link points to.
        while [[ "$_value" == */ ]]; do
            _value="${_value%/}"
        done

        mapfile -d '' -t _matches < <(__purge_expand "$purge_home" "$_value")

        for _match in "${_matches[@]}"; do
            _problem="$(__purge_match_problem "$purge_home" "$_match")"

            if [[ -n "$_problem" ]]; then
                log_error "[$module_id] refusing to purge \"$_value\": $_problem"
                _failed=1
            elif [[ -z "${_seen[$_match]:-}" ]]; then
                _seen[$_match]=1
                paths_ref+=("$purge_home/$_match")
            fi
        done
    done <<< "$_values"

    return "$_failed"
}

##
# purge_delete <id> <paths_name>
#
# Deletes paths that purge_find found, as the user and never with sudo. Each one is checked again, because its folder
# may have changed. A path that is gone is not an error, a symlink is deleted without its target, and another file
# system mounted inside a folder is not touched.
#
# Parameters:
#   id            Module ID, for messages.
#   paths_name    Indexed array filled by purge_find.
#
# Returns:
#   1 when a path is refused or cannot be deleted (logged). The others are deleted.
#
# shellcheck disable=SC2178 # paths_ref is a nameref
purge_delete() {
    local module_id="$1"
    local -n paths_ref="$2"

    local purge_home
    local _path
    local _problem
    local _failed=0

    if (( ${#paths_ref[@]} == 0 )); then
        return 0
    fi

    __purge_find_home "$module_id" purge_home || return $?

    for _path in "${paths_ref[@]}"; do
        if [[ ! -e "$_path" && ! -L "$_path" ]]; then
            continue
        fi

        _problem="it is not in $purge_home"

        if [[ "$_path" == "$purge_home"/* ]]; then
            _problem="$(__purge_match_problem "$purge_home" "${_path#"$purge_home"/}")"
        fi

        if [[ -n "$_problem" ]]; then
            log_error "[$module_id] refusing to delete $_path: $_problem"
            _failed=1
            continue
        fi

        log_info "[$module_id] deleting $_path"

        if ! rm -rf --one-file-system -- "${_path:?}"; then
            log_error "[$module_id] cannot delete $_path"
            _failed=1
        fi
    done

    return "$_failed"
}

# Fills a variable with $HOME, without symlinks: __purge_find_home <id> <result_name>. Returns 1 when it is not set, not
# an existing folder, or / (logged).
# shellcheck disable=SC2034 # result_ref fills the caller's variable
__purge_find_home() {
    local module_id="$1"
    local -n result_ref="$2"

    result_ref=""

    if [[ "${HOME:-}" != /* ]] || ! result_ref="$(realpath -e -- "$HOME" 2>/dev/null)" \
        || [[ "$result_ref" == "/" || ! -d "$result_ref" ]]; then
        log_error "[$module_id] cannot purge: HOME must be an existing folder other than /, not \"${HOME:-}\""

        return 1
    fi
}

# Prints why a PURGE_PATH value is refused, or nothing.
__purge_value_problem() {
    local value="$1"

    if [[ -z "$value" ]]; then
        printf 'it is empty'
    elif [[ "$value" == /* ]]; then
        printf 'it must be relative to the home folder'
    elif __purge_has_dots "$value"; then
        printf 'it must not contain . or .. as a folder'
    fi
}

# Prints why a match, relative to the home folder, is refused, or nothing: __purge_match_problem <home> <match>.
__purge_match_problem() {
    local home="$1"
    local match="$2"

    local folder

    # Before Bash 5.2, the glob .* matches . and .. too.
    if __purge_has_dots "$match"; then
        printf 'it matches %s' "$match"

        return 0
    fi

    folder="$home/$match"

    if ! folder="$(realpath -e -- "${folder%/*}" 2>/dev/null)" \
        || [[ "$folder" != "$home" && "$folder" != "$home"/* ]]; then
        printf '%s is outside the home folder' "$match"
    fi
}

# Returns 1 when no component of the path is . or ..
__purge_has_dots() {
    [[ "/$1/" == */./* || "/$1/" == */../* ]]
}

##
# __purge_expand <home> <value>
#
# Expands the globs of a value in the home folder. The subshell keeps the caller's options and folder as they are, and
# without IFS a space does not split the value.
#
# Output:
#   Prints each existing match, relative to the home folder and ended by a NUL.
#
__purge_expand() {
    local home="$1"
    local value="$2"

    local match

    (
        cd -- "$home" || exit 1
        set +f
        unset GLOBIGNORE
        shopt -s nullglob
        shopt -u dotglob failglob nocaseglob
        IFS=

        # shellcheck disable=SC2086 # the value is a glob
        for match in $value; do
            if [[ -e "$match" || -L "$match" ]]; then
                printf '%s\0' "$match"
            fi
        done
    )
}
