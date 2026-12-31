#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Function, override variable, XDG variable (- for none), default under HOME, suffix after the XDG folder.
readonly __DIRS="mp_config_dir MP_CONFIG_DIR XDG_CONFIG_HOME .config/mint-provisioner
mp_state_dir MP_STATE_DIR XDG_STATE_HOME .local/state/mint-provisioner
mp_cache_dir MP_CACHE_DIR XDG_CACHE_HOME .cache/mint-provisioner
mp_install_dir MP_INSTALL_DIR - .local/opt
mp_bin_dir MP_BIN_DIR - .local/bin"

# Runs a function named in the first argument for every row of __DIRS.
__each_dir() {
    local row_function
    local row_override
    local row_xdg
    local row_default

    use_lib core/paths.sh

    while read -r row_function row_override row_xdg row_default; do
        "$1" "$row_function" "$row_override" "$row_xdg" "$row_default"
    done <<< "$__DIRS"
}

__check_override() {
    export "$2=/some where/else"
    run_cmd "$1"
    assert_status 0
    assert_eq "/some where/else" "$RUN_STDOUT"
    assert_no_file "/some where/else"
}

test_override_is_read_when_called() {
    __each_dir __check_override
}

__check_default() {
    unset "$2"
    run_cmd "$1"
    assert_status 0
    assert_eq "$HOME/$4" "$RUN_STDOUT"
    assert_no_file "$HOME/$4"

    export "$2="
    run_cmd "$1"
    assert_eq "$HOME/$4" "$RUN_STDOUT" "empty override"
}

test_default_is_in_home_and_not_created() {
    __each_dir __check_default
}

__check_xdg() {
    if [[ "$3" == "-" ]]; then
        return 0
    fi

    unset "$2"
    export "$3=/xdg"
    run_cmd "$1"
    assert_eq "/xdg/mint-provisioner" "$RUN_STDOUT"

    export "$3="
    run_cmd "$1"
    assert_eq "$HOME/$4" "$RUN_STDOUT" "empty XDG variable"
}

test_xdg_variable_replaces_the_home_folder() {
    __each_dir __check_xdg
}

__check_no_home() {
    unset "$2"
    run_cmd "$1"
    assert_status 1
    assert_eq "" "$RUN_STDOUT"
    assert_eq "[ERR ] HOME is not set; set it or $2" "$RUN_STDERR"

    export "$2=/given"
    run_cmd "$1"
    assert_status 0
    assert_eq "/given" "$RUN_STDOUT"
}

test_missing_home_fails_only_when_needed() {
    unset HOME
    __each_dir __check_no_home
}

__check_relative() {
    export "$2=some/folder"
    run_cmd "$1"
    assert_status 1
    assert_eq "" "$RUN_STDOUT"
    assert_eq "[ERR ] $2 must be an absolute path: some/folder" "$RUN_STDERR"
}

test_relative_override_fails() {
    __each_dir __check_relative
}

test_relative_xdg_and_home_fail() {
    use_lib core/paths.sh
    unset MP_STATE_DIR

    export XDG_STATE_HOME="state"
    run_cmd mp_state_dir
    assert_status 1
    assert_eq "[ERR ] XDG_STATE_HOME must be an absolute path: state" "$RUN_STDERR"

    unset XDG_STATE_HOME
    export HOME="home"
    run_cmd mp_state_dir
    assert_status 1
    assert_eq "[ERR ] HOME must be an absolute path: home" "$RUN_STDERR"
}

test_the_applications_folder_follows_xdg_alone() {
    use_lib core/paths.sh

    run_cmd mp_applications_dir
    assert_eq "$HOME/.local/share/applications" "$RUN_STDOUT"
    assert_no_file "$HOME/.local/share/applications"

    export XDG_DATA_HOME=/xdg
    run_cmd mp_applications_dir
    assert_eq "/xdg/applications" "$RUN_STDOUT"

    unset XDG_DATA_HOME HOME
    run_cmd mp_applications_dir
    assert_status 1
    assert_eq "[ERR ] HOME is not set; set it or XDG_DATA_HOME" "$RUN_STDERR"
}

run_tests
