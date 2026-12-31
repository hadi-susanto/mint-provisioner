#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Loads the strategies, with an empty `record`. `config` has a downloaded program for the module yq, release 2.0.
# shellcheck disable=SC2034 # read through namerefs
__setup() {
    use_lib dispatch/strategy.sh
    FILE="$SANDBOX/yq_linux_amd64"
    WORK="$SANDBOX/work"
    PATH="$PATH:$MP_BIN_DIR"
    record=()
    config=([SOURCE]=github [STRATEGY]=binary [BIN]=yq [VERSION]=2.0 [DOWNLOAD_FILE]="$FILE")
    mkdir -p -- "$WORK" "$MP_STATE_DIR/registry"
    printf '#!/bin/sh\necho 2.0\n' > "$FILE"
}

# Installs and records version 1.0: __install_old [name].
__install_old() {
    local name="${1:-yq}"

    mkdir -p -- "$MP_INSTALL_DIR/yq" "$MP_BIN_DIR"
    printf '#!/bin/sh\necho 1.0\n' > "$MP_INSTALL_DIR/yq/$name"
    chmod +x -- "$MP_INSTALL_DIR/yq/$name"
    ln -s -- "$MP_INSTALL_DIR/yq/$name" "$MP_BIN_DIR/$name"
    printf '%s\n' VERSION=1.0 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=github STRATEGY=binary \
        "INSTALL_PATH=$MP_INSTALL_DIR/yq" "LINK=$MP_BIN_DIR/$name" > "$MP_STATE_DIR/registry/yq.conf"
}

# Prints the files of the module: the install folders, their files and the links, comma-separated.
__files() {
    find "$MP_INSTALL_DIR" "$MP_BIN_DIR" -mindepth 1 -printf '%P\n' | LC_ALL=C sort | paste -sd,
}

test_install() {
    local -A record
    local -A config

    __setup
    strategy_check_install yq config
    strategy_install yq config "$WORK" record

    assert_eq 2.0 "$("$MP_BIN_DIR/yq")"
    assert_eq 755 "$(stat -c %a -- "$MP_INSTALL_DIR/yq/yq")"
    assert_eq "yq,yq,yq/yq" "$(__files)"
    assert_eq "2.0 $MP_INSTALL_DIR/yq $MP_BIN_DIR/yq" "${record[VERSION]} ${record[INSTALL_PATH]} ${record[LINK]}"

    # The user needs no sudo for it, and the download stays for the command to delete.
    assert_mock_log ""
    assert_file "$FILE"
}

# With another name, so the old link goes.
test_upgrade_and_undo() {
    local -A record
    local -A config
    local -A MODULE_STRATEGY=([yq]=binary)
    local key

    __setup
    __install_old yq3
    registry_load yq record
    strategy_upgrade yq config "$WORK" record
    assert_eq "2.0 $MP_BIN_DIR/yq" "${record[VERSION]} ${record[LINK]}"

    strategy_undo yq "$WORK"
    assert_eq "yq,yq/yq3,yq3" "$(__files)"
    assert_eq 1.0 "$("$MP_BIN_DIR/yq3")"

    for key in "$WORK"/.[a-z]*; do
        rm -r -- "$key"
    done

    strategy_upgrade yq config "$WORK" record
    strategy_commit yq "$WORK"
    assert_eq "yq,yq,yq/yq" "$(__files)"
    assert_eq 2.0 "$("$MP_BIN_DIR/yq")"
}

# shellcheck disable=SC2034 # read through namerefs
test_a_failure_before_the_folder_is_replaced() {
    local -A record
    local -A config
    local -A MODULE_STRATEGY=([yq]=binary)

    __setup
    __install_old
    rm -- "$FILE"

    run_cmd strategy_install yq config "$WORK" record
    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [yq] cannot copy the program to $MP_INSTALL_DIR/.yq.new"

    strategy_undo yq "$WORK"
    assert_eq "yq,yq,yq/yq" "$(__files)"
    assert_eq 1.0 "$("$MP_BIN_DIR/yq")"
}

# The recorded folder tells it: the first link may be that of a wrapper.
test_detect() {
    local -A record
    local -A config
    local -A entry

    __setup
    __install_old yq3
    registry_load yq entry

    run_cmd strategy_detect yq entry
    assert_status 0
    rm -- "$MP_BIN_DIR/yq3"
    run_cmd strategy_detect yq entry
    assert_status 0

    rm -r -- "$MP_INSTALL_DIR/yq"
    run_cmd strategy_detect yq entry
    assert_status 1

    unset 'entry[INSTALL_PATH]'
    run_cmd strategy_detect yq entry
    assert_status 1
    assert_eq "" "$RUN_STDERR"
}

# shellcheck disable=SC2034 # read through namerefs
test_remove() {
    local -A record
    local -A config
    local -A entry

    __setup
    __install_old
    registry_load yq entry

    strategy_remove yq entry
    assert_eq "" "$(__files)"
    strategy_remove yq entry
}

test_problems_before_the_confirmation() {
    local -A record
    local -A config

    __setup
    mkdir -p -- "$MP_INSTALL_DIR/yq" "$MP_BIN_DIR"
    printf 'mine\n' > "$MP_BIN_DIR/yq"

    # Both are reported.
    run_cmd strategy_check_install yq config
    assert_status 1
    assert_contains "$RUN_STDERR" "[yq] $MP_INSTALL_DIR/yq exists already"
    assert_contains "$RUN_STDERR" "[yq] $MP_BIN_DIR/yq exists already"

    # As the answer of a question may make it.
    config[BIN]=../yq
    run_cmd strategy_check_install yq config
    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [yq] the program BIN=../yq must be a file name"
}

# shellcheck disable=SC2034 # read through namerefs
test_only_a_program_is_accepted() {
    local -A record
    local -A config
    local file

    __setup

    for file in yq.tar.gz yq.tgz yq.tar yq.zip yq.gz yq.xz yq.zst yq.deb; do
        run_cmd strategy_check_file yq binary "$file"
        assert_status 1
        assert_eq "[ERR ] [yq] $file is not a program, so STRATEGY=binary cannot install it" "$RUN_STDERR"
    done

    for file in yq yq_linux_amd64 sops-v3.9.0.linux.amd64 App.AppImage; do
        run_cmd strategy_check_file yq binary "$file"
        assert_status 0
    done
}

# shellcheck disable=SC2034 # read through namerefs
test_more_commands_and_a_menu_entry() {
    local -A record
    local -A config
    local -A MODULE_STRATEGY=([yq]=binary)
    local entry="$HOME/.local/share/applications/mp-yq.desktop"

    __setup
    __install_old
    config+=([NAME]=Yq [DESCRIPTION]=x [DESKTOP_EXEC]=wrapper [DESKTOP_TERMINAL]=1)
    config[BIN]=$'program:yq\nwrapper'

    # Without a hook, nothing can create it.
    run_cmd strategy_install yq config "$WORK" record
    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [yq] the new version has no file BIN=wrapper"
    strategy_undo yq "$WORK"
    assert_eq 1.0 "$("$MP_BIN_DIR/yq")"

    mkdir -p -- "$MP_MODULES/yq"
    printf 'exit 0\n' > "$MP_MODULES/yq/post-install.sh"
    strategy_check_install yq config
    strategy_install yq config "$WORK" record
    assert_eq program "$(ls -A -- "$MP_INSTALL_DIR/yq")"
    assert_eq 2.0 "$("$MP_BIN_DIR/yq")"
    assert_eq "$MP_BIN_DIR/yq"$'\n'"$MP_BIN_DIR/wrapper $entry" "${record[LINK]} ${record[DESKTOP]}"
    assert_contains "$(cat -- "$entry")" "Terminal=true"

    strategy_undo yq "$WORK"
    assert_eq 1.0 "$("$MP_BIN_DIR/yq")"
    assert_eq yq "$(ls -A -- "$MP_BIN_DIR")"
    assert_no_file "$entry"
}

# shellcheck disable=SC2034 # read through namerefs
test_a_menu_entry_that_the_new_version_does_not_have() {
    local -A record
    local -A config
    local entry="$HOME/.local/share/applications/mp-yq.desktop"

    __setup
    __install_old
    printf 'DESKTOP=%s\n' "$entry" >> "$MP_STATE_DIR/registry/yq.conf"
    mkdir -p -- "${entry%/*}"
    printf 'old\n' > "$entry"
    registry_load yq record
    strategy_upgrade yq config "$WORK" record
    assert_eq unset "${record[DESKTOP]-unset}"
    strategy_commit yq "$WORK"
    assert_no_file "$entry"
}

run_tests
