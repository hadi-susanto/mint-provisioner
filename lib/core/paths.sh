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
# __paths_print <override> <xdg> <home_path> <suffix>
#
# Prints the first that is set and not empty: the variable named override, the variable named xdg (when a name is
# given) followed by suffix, or $HOME/<home_path> followed by suffix.
#
# Returns:
#   1 when HOME is needed but not set, or the result is not an absolute path.
#
__paths_print() {
    local paths_override="$1"
    local paths_xdg="$2"
    local paths_home_path="$3"
    local paths_suffix="$4"

    local paths_origin
    local paths_result

    if [[ -n "${!paths_override:-}" ]]; then
        paths_origin="$paths_override"
        paths_result="${!paths_override}"
    elif [[ -n "$paths_xdg" && -n "${!paths_xdg:-}" ]]; then
        paths_origin="$paths_xdg"
        paths_result="${!paths_xdg}$paths_suffix"
    elif [[ -n "${HOME:-}" ]]; then
        paths_origin="HOME"
        paths_result="$HOME/$paths_home_path$paths_suffix"
    else
        log_error "HOME is not set; set it or $paths_override"

        return 1
    fi

    if [[ "$paths_result" != /* ]]; then
        log_error "$paths_origin must be an absolute path: ${!paths_origin}"

        return 1
    fi

    printf '%s\n' "$paths_result"
}
