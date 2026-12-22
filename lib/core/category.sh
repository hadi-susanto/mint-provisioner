#!/usr/bin/env bash
#
# Categories: one <id>.conf per category in MP_CATEGORIES, with NAME, DESCRIPTION and an optional ICON.

if [[ -n "${__MP_CORE_CATEGORY_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_CATEGORY_LOADED=1

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/conf.sh
source "$MP_LIB/core/conf.sh"
# shellcheck source=lib/core/id.sh
source "$MP_LIB/core/id.sh"

##
# category_ids <result_name>
#
# Lists the category IDs: regular files in MP_CATEGORIES named <id>.conf, where <id> matches the ID format, in byte
# order. Symlinks, dotfiles and other names are ignored, whatever the caller's glob options.
#
# Parameters:
#   result_name    Indexed array to fill, reset first.
#
# Returns:
#   1 when MP_CATEGORIES is not set or is not a folder (D52).
#
# shellcheck disable=SC2034 # category_ids_ref fills the caller's array
category_ids() {
    local -n category_ids_ref="$1"

    local LC_ALL=C
    local category_file
    local category_id

    category_ids_ref=()

    __category_dir_set || return $?

    for category_file in "$MP_CATEGORIES"/*.conf; do
        category_id="${category_file##*/}"
        category_id="${category_id%.conf}"

        if __category_is_file "$category_file" && id_is_valid "$category_id"; then
            category_ids_ref+=("$category_id")
        fi
    done
}

##
# category_load <id> <result_name>
#
# Parses MP_CATEGORIES/<id>.conf with the keys NAME and DESCRIPTION (required) and ICON (optional). The ID is checked
# first, so no argument can name a path outside the directory.
#
# Parameters:
#   id             Category ID.
#   result_name    Associative array to fill with the category's keys.
#
# Returns:
#   1 when MP_CATEGORIES is not set or is not a folder, the ID is invalid, the category has no regular file (symlinks are refused), or
#   the file is invalid or misses a required key.
#
# shellcheck disable=SC2034 # the key arrays are read through conf_read's namerefs
category_load() {
    local category_id="$1"
    local -n category_ref="$2"

    local LC_ALL=C
    local -a category_allowed=(NAME DESCRIPTION ICON)
    local -a category_repeatable=()
    local category_file
    local category_key
    local category_failed=0

    __category_dir_set || return $?

    if ! id_is_valid "$category_id"; then
        log_error "invalid category ID: $category_id"

        return 1
    fi

    category_file="$MP_CATEGORIES/$category_id.conf"

    if ! __category_is_file "$category_file"; then
        log_error "unknown category: $category_id"

        return 1
    fi

    conf_read "$category_file" category_ref category_allowed category_repeatable || return $?

    for category_key in NAME DESCRIPTION; do
        if [[ -z "${category_ref[$category_key]+set}" ]]; then
            log_error "$category_file: missing required key $category_key"
            category_failed=1
        fi
    done

    if (( category_failed )); then
        return 1
    fi
}

##
# category_exists <id>
#
# Checks that a category has a file: a valid ID, and MP_CATEGORIES/<id>.conf a regular file, not a symlink. The file
# is not parsed.
#
# Parameters:
#   id    Category ID.
#
# Returns:
#   1 when the category has no file, the ID is invalid, or MP_CATEGORIES is not set or is not a folder (logged).
#
category_exists() {
    local category_id="$1"

    __category_dir_set || return $?
    id_is_valid "$category_id" || return 1
    __category_is_file "$MP_CATEGORIES/$category_id.conf"
}

__category_dir_set() {
    if [[ -z "${MP_CATEGORIES:-}" ]]; then
        log_error "MP_CATEGORIES is not set"

        return 1
    fi

    if [[ ! -d "$MP_CATEGORIES" ]]; then
        log_error "MP_CATEGORIES is not a folder: $MP_CATEGORIES"

        return 1
    fi
}

__category_is_file() {
    local category_file="$1"

    [[ -f "$category_file" && ! -L "$category_file" ]]
}
