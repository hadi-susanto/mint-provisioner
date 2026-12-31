#!/usr/bin/env bash
#
# The directories of mp, one function each. Every function reads its override variable when it is called, and none
# creates the directory.

if [[ -n "${__MP_CORE_PATHS_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_PATHS_LOADED=1

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"

##
# mp_config_dir
#
# Output:
#   Prints MP_CONFIG_DIR, or mint-provisioner in XDG_CONFIG_HOME (default ~/.config).
#
# Returns:
#   1 when HOME is needed but not set, or the result is not an absolute path.
#
mp_config_dir() {
    __paths_print MP_CONFIG_DIR XDG_CONFIG_HOME .config /mint-provisioner
}

##
# mp_state_dir
#
# Output:
#   Prints MP_STATE_DIR, or mint-provisioner in XDG_STATE_HOME (default ~/.local/state).
#
# Returns:
#   1 when HOME is needed but not set, or the result is not an absolute path.
#
mp_state_dir() {
    __paths_print MP_STATE_DIR XDG_STATE_HOME .local/state /mint-provisioner
}

##
# mp_cache_dir
#
# Output:
#   Prints MP_CACHE_DIR, or mint-provisioner in XDG_CACHE_HOME (default ~/.cache).
#
# Returns:
#   1 when HOME is needed but not set, or the result is not an absolute path.
#
mp_cache_dir() {
    __paths_print MP_CACHE_DIR XDG_CACHE_HOME .cache /mint-provisioner
}

##
# mp_install_dir
#
# Output:
#   Prints MP_INSTALL_DIR (default ~/.local/opt), which holds one folder per installed module.
#
# Returns:
#   1 when HOME is needed but not set, or the result is not an absolute path.
#
mp_install_dir() {
    __paths_print MP_INSTALL_DIR "" .local/opt ""
}

##
# mp_bin_dir
#
# Output:
#   Prints MP_BIN_DIR (default ~/.local/bin), which holds the links to installed commands.
#
# Returns:
#   1 when HOME is needed but not set, or the result is not an absolute path.
#
mp_bin_dir() {
    __paths_print MP_BIN_DIR "" .local/bin ""
}

##
# mp_applications_dir
#
# Output:
#   Prints applications in XDG_DATA_HOME (default ~/.local/share), where the desktop looks for the menu entries of the
#   user. It has no variable of its own, because the desktop would not find them anywhere else.
#
# Returns:
#   1 when HOME is needed but not set, or the result is not an absolute path.
#
mp_applications_dir() {
    __paths_print "" XDG_DATA_HOME .local/share /applications
}

##
# __paths_print <override> <xdg> <home_path> <suffix>
#
# Prints the first that is set and not empty: the variable named override (when a name is given), the variable named xdg
# (when a name is given) followed by suffix, or $HOME/<home_path> followed by suffix.
#
# Returns:
#   1 when HOME is needed but not set, or the result is not an absolute path.
#
__paths_print() {
    local override="$1"
    local xdg="$2"
    local home_path="$3"
    local suffix="$4"

    local origin
    local result

    if [[ -n "$override" && -n "${!override:-}" ]]; then
        origin="$override"
        result="${!override}"
    elif [[ -n "$xdg" && -n "${!xdg:-}" ]]; then
        origin="$xdg"
        result="${!xdg}$suffix"
    elif [[ -n "${HOME:-}" ]]; then
        origin="HOME"
        result="$HOME/$home_path$suffix"
    else
        log_error "HOME is not set; set it or ${override:-$xdg}"

        return 1
    fi

    if [[ "$result" != /* ]]; then
        log_error "$origin must be an absolute path: ${!origin}"

        return 1
    fi

    printf '%s\n' "$result"
}
