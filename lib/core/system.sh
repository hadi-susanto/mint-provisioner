#!/usr/bin/env bash
#
# The system that mp runs on: its Ubuntu release, its architecture and its files. Every path under /etc, /usr, /opt or
# /var that mp reads or writes itself goes through this library, so tests can redirect it with MP_SYSTEM_ROOT (D13).
# Callers pass and record real paths; only this library adds the prefix.

if [[ -n "${__MP_CORE_SYSTEM_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_SYSTEM_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"

# What dpkg said in this run, or empty.
declare -g __SYSTEM_ARCHITECTURE=""

##
# mp_system_path <path>
#
# Parameters:
#   path    Absolute path on the user's system, such as /etc/apt/keyrings/mp-vscode.gpg.
#
# Output:
#   Prints the path to use, prefixed with MP_SYSTEM_ROOT (empty for users).
#
# Returns:
#   1 when the path is not absolute.
#
mp_system_path() {
    local path="$1"

    if [[ "$path" != /* ]]; then
        log_error "system path must be absolute: $path"

        return 1
    fi

    printf '%s\n' "${MP_SYSTEM_ROOT:-}$path"
}

##
# ubuntu_codename <result_name>
#
# Finds the codename of the Ubuntu release, such as noble. On Linux Mint it is that of the Ubuntu release that Mint is
# based on: Mint's own codename is unknown to PPAs and most repositories.
#
# Parameters:
#   result_name    Variable to fill; empty when the codename is not known.
#
# Returns:
#   1 when /etc/os-release has no valid UBUNTU_CODENAME (logged).
#
# shellcheck disable=SC2034 # result_ref fills the caller's variable
ubuntu_codename() {
    local -n result_ref="$1"

    local _file
    local _line

    result_ref=""
    _file="$(mp_system_path /etc/os-release)" || return $?

    if [[ -r "$_file" ]]; then
        while IFS= read -r _line || [[ -n "$_line" ]]; do
            if [[ "$_line" =~ ^UBUNTU_CODENAME=[\"\']?([a-z]+)[\"\']?$ ]]; then
                result_ref="${BASH_REMATCH[1]}"

                return 0
            fi
        done < "$_file"
    fi

    log_error "cannot find the Ubuntu release: /etc/os-release has no UBUNTU_CODENAME"

    return 1
}

##
# ubuntu_version <result_name>
#
# Finds the version of the Ubuntu release, such as 24.04. On Linux Mint it is that of the Ubuntu release that Mint is
# based on, from /etc/upstream-release/lsb-release: VERSION_ID in /etc/os-release is Mint's own.
#
# Parameters:
#   result_name    Variable to fill; empty when the version is not known.
#
# Returns:
#   1 when neither file has a valid version of Ubuntu (logged).
#
# shellcheck disable=SC2034 # result_ref fills the caller's variable
ubuntu_version() {
    local -n result_ref="$1"

    local _upstream
    local _release
    local _line
    local _is_ubuntu=0
    local _version=""

    result_ref=""
    _upstream="$(mp_system_path /etc/upstream-release/lsb-release)" || return $?
    _release="$(mp_system_path /etc/os-release)" || return $?

    if [[ -r "$_upstream" ]]; then
        while IFS= read -r _line || [[ -n "$_line" ]]; do
            if [[ "$_line" =~ ^DISTRIB_RELEASE=[\"\']?([0-9]+\.[0-9]+)[\"\']?$ ]]; then
                result_ref="${BASH_REMATCH[1]}"

                return 0
            fi
        done < "$_upstream"
    fi

    if [[ -r "$_release" ]]; then
        while IFS= read -r _line || [[ -n "$_line" ]]; do
            if [[ "$_line" =~ ^ID=[\"\']?ubuntu[\"\']?$ ]]; then
                _is_ubuntu=1
            elif [[ "$_line" =~ ^VERSION_ID=[\"\']?([0-9]+\.[0-9]+)[\"\']?$ ]]; then
                _version="${BASH_REMATCH[1]}"
            fi
        done < "$_release"

        if (( _is_ubuntu )) && [[ -n "$_version" ]]; then
            result_ref="$_version"

            return 0
        fi
    fi

    log_error "cannot find the version of Ubuntu in /etc/upstream-release/lsb-release or /etc/os-release"

    return 1
}

##
# system_architecture <result_name>
#
# Finds the architecture of the system as dpkg names it, such as amd64 or arm64. dpkg is asked once per run.
#
# Parameters:
#   result_name    Variable to fill; empty when the architecture is not known.
#
# Returns:
#   1 when dpkg does not tell it (logged).
#
# shellcheck disable=SC2034 # result_ref fills the caller's variable
system_architecture() {
    local -n result_ref="$1"

    result_ref=""

    if [[ -z "$__SYSTEM_ARCHITECTURE" ]] && ! __SYSTEM_ARCHITECTURE="$(dpkg --print-architecture)"; then
        __SYSTEM_ARCHITECTURE=""
        log_error "cannot find the architecture of the system"

        return 1
    fi

    result_ref="$__SYSTEM_ARCHITECTURE"
}

##
# system_write <source> <path>
#
# Copies a file to a system path with sudo, readable by everyone (mode 644). Creates missing folders and replaces an
# existing file.
#
# Parameters:
#   source    File to copy.
#   path      Absolute system path.
#
# Returns:
#   1 when the path is not absolute or the copy failed.
#
system_write() {
    local source="$1"
    local path="$2"

    local target

    target="$(mp_system_path "$path")" || return $?

    if ! sudo install -D -m 644 -- "$source" "$target"; then
        log_error "cannot write $path"

        return 1
    fi
}

##
# system_remove <path>
#
# Deletes a system file with sudo. A file that does not exist is not an error.
#
# Parameters:
#   path    Absolute system path.
#
# Returns:
#   1 when the path is not absolute or the file cannot be deleted.
#
system_remove() {
    local path="$1"

    local target

    target="$(mp_system_path "$path")" || return $?

    if ! sudo rm -f -- "${target:?}"; then
        log_error "cannot delete $path"

        return 1
    fi
}
