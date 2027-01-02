#!/usr/bin/env bash
#
# Unpacks downloaded archives: unzip for a .zip file, and tar for every other one.

if [[ -n "${__MP_PKG_EXTRACT_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_PKG_EXTRACT_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"

##
# extract_require <id> <name>
#
# Checks that the program which unpacks a file is installed: unzip for a .zip file. Every other file goes to tar, which
# finds out itself whether it is an archive (D136).
#
# Parameters:
#   id      Module ID, for errors.
#   name    File name.
#
# Returns:
#   1 when unzip is needed but missing (logged with how to install it).
#
extract_require() {
    if [[ "$2" == *.zip ]] && ! command -v unzip >/dev/null 2>&1; then
        log_error "[$1] unzip is not installed; install it with: sudo apt-get install unzip"

        return 1
    fi
}

##
# extract_archive <id> <file> <folder>
#
# Unpacks an archive into a new folder. The user can read and change everything in it afterwards.
#
# Parameters:
#   id        Module ID, for errors.
#   file      Absolute path of the archive.
#   folder    Folder to create.
#
# Returns:
#   1 when the folder exists, the file cannot be unpacked, or there is nothing in it (logged).
#
extract_archive() {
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
