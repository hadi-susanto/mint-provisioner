#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Loads the strategies, with an empty `record`, a Python and every package. `config` has version 2.0 of the module tool.
# shellcheck disable=SC2034 # read through namerefs
__setup() {
    use_lib dispatch/strategy.sh
    WORK="$SANDBOX/work"
    PATH="$PATH:$MP_BIN_DIR"
    record=()
    config=([SOURCE]=pypi [STRATEGY]=venv [PIP_PACKAGE]="tool[gui]" [BIN]=bin/tool [VERSION]=2.0
        [REQUIREMENT]="tool[gui]==2.0")
    mkdir -p -- "$WORK" "$MP_STATE_DIR/registry"
    mock_python tool
    mock_reply dpkg-query 0 --stdout $'installed\t1\n'
}

# Installs and records version 1.0, whose command has another name.
__install_old() {
    mkdir -p -- "$MP_INSTALL_DIR/tool/bin" "$MP_INSTALL_DIR/tool/lib/python3.12" "$MP_BIN_DIR"
    printf '#!/bin/sh\necho old\n' > "$MP_INSTALL_DIR/tool/bin/tool1"
    chmod +x -- "$MP_INSTALL_DIR/tool/bin/tool1"
    ln -s -- "$MP_INSTALL_DIR/tool/bin/tool1" "$MP_BIN_DIR/tool1"
    printf '%s\n' VERSION=1.0 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=pypi STRATEGY=venv \
        "INSTALL_PATH=$MP_INSTALL_DIR/tool" "LINK=$MP_BIN_DIR/tool1" > "$MP_STATE_DIR/registry/tool.conf"
}

# Checks that version 1.0 is back, and nothing else is there: __assert_old [message]
__assert_old() {
    assert_eq old "$("$MP_BIN_DIR/tool1")" "${1:-}"
    assert_eq "tool tool1" "$(ls -A -- "$MP_INSTALL_DIR") $(ls -A -- "$MP_BIN_DIR")" "${1:-}"
}

test_install() {
    local -A record
    local -A config

    __setup
    config[PIP_PACKAGE]+=$'\npsycopg[binary]\nmore'
    strategy_check_install tool config
    run_cmd strategy_install tool config "$WORK" record
    assert_status 0
    strategy_finish tool config "$WORK" record

    assert_eq "tool[gui]==2.0" "$("$MP_BIN_DIR/tool")"
    assert_eq "2.0 $MP_INSTALL_DIR/tool $MP_BIN_DIR/tool" "${record[VERSION]} ${record[INSTALL_PATH]} ${record[LINK]}"
    assert_eq tool "$(ls -A -- "$MP_INSTALL_DIR")"
    assert_not_contains "$(< "$MOCK_LOG")" sudo

    # What pip prints is not the output of mp.
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "Successfully installed"
}

test_what_python_and_pip_get() {
    local -A record
    local -A config
    local folder="$MP_INSTALL_DIR/tool"

    __setup
    config[PIP_PACKAGE]+=$'\nmore'
    export PYTHONPATH=/x PYTHONHOME=/x PIP_USER=1 GIT_TERMINAL_PROMPT=1
    strategy_install tool config "$WORK" record <<< "typed" 2>/dev/null

    assert_file "$SANDBOX/python.log" --content "$MP_SYSTEM_ROOT/usr/bin/python3 -I -m venv $folder
unset unset 0 0 
$folder/bin/python -I -m pip install --no-input --disable-pip-version-check tool\\[gui\\]==2.0 more
unset unset 0 0 "
}

test_upgrade_and_undo() {
    local -A record
    local -A config
    local -A MODULE_STRATEGY=([tool]=venv)
    local notes

    __setup
    __install_old
    registry_load tool record
    strategy_upgrade tool config "$WORK" record 2>/dev/null
    assert_eq "2.0 $MP_BIN_DIR/tool" "${record[VERSION]} ${record[LINK]}"
    assert_eq "tool[gui]==2.0" "$("$MP_BIN_DIR/tool")"

    strategy_undo tool "$WORK"
    __assert_old

    for notes in "$WORK"/.[a-z]*; do
        rm -r -- "$notes"
    done

    strategy_upgrade tool config "$WORK" record 2>/dev/null
    strategy_commit tool "$WORK"
    assert_eq "tool tool" "$(ls -A -- "$MP_INSTALL_DIR") $(ls -A -- "$MP_BIN_DIR")"
    assert_no_file "$MP_INSTALL_DIR/tool/bin/tool1"
}

# shellcheck disable=SC2034 # read through namerefs
test_a_failure_keeps_the_old_version() {
    local -A record
    local -A config
    local -A MODULE_STRATEGY=([tool]=venv)
    local step

    __setup
    __install_old

    for step in venv pip; do
        printf 'mkdir -p -- %q; exit 3\n' "$MP_INSTALL_DIR/tool/half" > "$SANDBOX/$step.hook"
        run_cmd strategy_upgrade tool config "$WORK" record
        assert_status 1
        strategy_undo tool "$WORK"
        __assert_old "$step"
        rm -r -- "$SANDBOX/$step.hook" "${WORK:?}"
        mkdir -- "$WORK"
    done

    assert_contains "$RUN_STDERR" "[ERR ] [tool] pip cannot install tool[gui]==2.0"

    # An application without the command.
    config[BIN]=bin/nope
    run_cmd strategy_upgrade tool config "$WORK" record
    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [tool] the new version has no file BIN=bin/nope"
    strategy_undo tool "$WORK"
    __assert_old command
}

# shellcheck disable=SC2034 # read through namerefs
test_the_environment_cannot_be_created() {
    local -A record
    local -A config
    local -A MODULE_STRATEGY=([tool]=venv)

    __setup
    printf 'exit 1\n' > "$SANDBOX/venv.hook"

    run_cmd strategy_install tool config "$WORK" record
    assert_status 1
    assert_eq "[ERR ] [tool] cannot create a virtual environment in $MP_INSTALL_DIR/tool" "$RUN_STDERR"

    strategy_undo tool "$WORK"
    assert_eq "" "$(ls -A -- "$MP_INSTALL_DIR")"
}

# post-install.sh copies the icon, whose path in the environment has the Python release.
test_a_menu_entry_with_a_file_of_the_hook() {
    local -A record
    local -A config

    __setup
    mkdir -p -- "$MP_MODULES/tool"
    printf '#!/usr/bin/env bash\n' > "$MP_MODULES/tool/post-install.sh"
    mock_reply xdg-desktop-menu 0
    config+=([NAME]=Tool [DESCRIPTION]=x [DESKTOP_EXEC]=bin/tool [DESKTOP_ICON]=tool.png)

    strategy_install tool config "$WORK" record 2>/dev/null
    assert_contains "$(< "${record[DESKTOP]}")" "Icon=$MP_INSTALL_DIR/tool/tool.png"
    run_cmd strategy_finish tool config "$WORK" record
    assert_status 1
    assert_contains "$RUN_STDERR" "DESKTOP_ICON=tool.png"

    : > "$MP_INSTALL_DIR/tool/tool.png"
    run_cmd strategy_finish tool config "$WORK" record
    assert_status 0
}

# shellcheck disable=SC2034 # read through namerefs
test_every_check_before_the_confirmation() {
    local -A record
    local -A config

    __setup
    config[REQUIRES_PACKAGE]=$'openconnect\nlibxcb-cursor0'
    run_cmd strategy_check_install tool config
    assert_status 0

    mock_reply dpkg-query 1 --args "* python3-venv"
    mock_reply dpkg-query 1 --args "* libxcb-cursor0"
    mkdir -p -- "$MP_INSTALL_DIR/tool" "$MP_BIN_DIR"
    printf 'mine\n' > "$MP_BIN_DIR/tool"
    run_cmd strategy_check_install tool config
    assert_status 1
    assert_contains "$RUN_STDERR" \
        "[tool] needs more packages; install them with: sudo apt-get install python3-venv libxcb-cursor0"
    assert_contains "$RUN_STDERR" "[tool] $MP_INSTALL_DIR/tool exists already"
    assert_contains "$RUN_STDERR" "[tool] $MP_BIN_DIR/tool exists already"
}

# shellcheck disable=SC2034 # read through namerefs
test_detect() {
    local -A record
    local -A config
    local -A entry

    __setup
    __install_old
    registry_load tool entry
    run_cmd strategy_detect tool entry
    assert_status 0

    # The system has a newer Python after an upgrade of the distribution.
    mv -- "$MP_SYSTEM_ROOT/usr/bin/python3.12" "$MP_SYSTEM_ROOT/usr/bin/python3.14"
    ln -sfn -- python3.14 "$MP_SYSTEM_ROOT/usr/bin/python3"
    run_cmd strategy_detect tool entry
    assert_status 1

    rm -- "$MP_SYSTEM_ROOT/usr/bin/python3.14"
    run_cmd strategy_detect tool entry
    assert_status 1

    mock_python tool
    rm -r -- "$MP_INSTALL_DIR/tool"
    run_cmd strategy_detect tool entry
    assert_status 1

    unset 'entry[INSTALL_PATH]'
    run_cmd strategy_detect tool entry
    assert_status 1
    assert_eq "" "$RUN_STDERR"
}

# shellcheck disable=SC2034 # read through namerefs
test_remove_does_not_need_python() {
    local -A record
    local -A config
    local -A entry

    __setup
    __install_old
    registry_load tool entry
    rm -r -- "${MP_SYSTEM_ROOT:?}/usr"

    strategy_remove tool entry
    assert_eq "" "$(ls -A -- "$MP_INSTALL_DIR")$(ls -A -- "$MP_BIN_DIR")"
    strategy_remove tool entry
}

run_tests
