#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Loads the strategies, with an empty `record`, and publishes the version "one" of the module app, which `config`
# names. Every package is installed.
# shellcheck disable=SC2034 # read through namerefs
__setup() {
    use_lib dispatch/strategy.sh
    WORK="$SANDBOX/work"
    PATH="$PATH:$MP_BIN_DIR"
    record=()
    config=([SOURCE]=git [STRATEGY]=git [REPOSITORY_URL]=https://example.com/o/app.git [BIN]=app)
    mkdir -p -- "$WORK" "$MP_STATE_DIR/registry"
    mock_reply dpkg-query 0 --stdout $'installed\t1\n'
    use_repository
    __publish one
}

# Publishes a version, and makes `config` name its commit: __publish <text>
__publish() {
    publish_program "$1"
    config[VERSION]="$(git -C "$SANDBOX/source" rev-parse HEAD)"
    config[REF]="${config[VERSION]}"
}

# Installs the version of `config`, records it, and starts a new work directory.
__install_and_record() {
    strategy_install app config "$WORK" record 2>/dev/null
    strategy_commit app "$WORK"
    printf '%s\n' "VERSION=${record[VERSION]}" INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=git STRATEGY=git \
        "INSTALL_PATH=${record[INSTALL_PATH]}" "LINK=${record[LINK]}" > "$MP_STATE_DIR/registry/app.conf"
    __new_work
}

__new_work() {
    rm -r -- "${WORK:?}"
    mkdir -- "$WORK"
}

# Checks what the command app prints, and that nothing else is in the two folders: __assert_app <text> [message]
__assert_app() {
    assert_eq "$1" "$("$MP_BIN_DIR/app")" "${2:-}"
    assert_eq "app app" "$(ls -A -- "$MP_INSTALL_DIR") $(ls -A -- "$MP_BIN_DIR")" "${2:-}"
}

test_install() {
    local -A record
    local -A config

    __setup
    strategy_check_install app config
    run_cmd strategy_install app config "$WORK" record
    assert_status 0
    assert_eq "" "$RUN_STDOUT"

    # Again in this shell, which fills the record.
    strategy_undo app "$WORK"
    strategy_install app config "$WORK" record 2>/dev/null
    strategy_finish app config "$WORK" record

    __assert_app one
    assert_eq "${config[VERSION]} $MP_INSTALL_DIR/app $MP_BIN_DIR/app" \
        "${record[VERSION]} ${record[INSTALL_PATH]} ${record[LINK]}"
    assert_eq 1 "$(git -C "$MP_INSTALL_DIR/app" rev-list --count HEAD)"
    assert_not_contains "$(< "$MOCK_LOG")" sudo
}

test_upgrade_replaces_the_folder() {
    local -A record
    local -A config

    __setup
    __install_and_record

    # Changes of the user, a commit included.
    printf 'mine\n' > "$MP_INSTALL_DIR/app/app"
    git -C "$MP_INSTALL_DIR/app" commit --quiet -a -m mine
    printf 'mine\n' | tee "$MP_INSTALL_DIR/app/app" > "$MP_INSTALL_DIR/app/new"

    # A rewritten branch.
    git -C "$SANDBOX/source" commit --quiet --amend -m other
    __publish two
    strategy_upgrade app config "$WORK" record 2>/dev/null
    strategy_commit app "$WORK"
    __assert_app two
    assert_eq "${config[VERSION]}" "${record[VERSION]}"
    assert_no_file "$MP_INSTALL_DIR/app/new"
    __new_work

    # From the branch to a tag of another repository.
    git -C "$SANDBOX/source" tag v1 HEAD~1
    git init --quiet --bare "$SANDBOX/remote/o/moved.git"
    git -C "$SANDBOX/source" push --quiet "$SANDBOX/remote/o/moved.git" v1
    config+=([REPOSITORY_URL]=https://example.com/o/moved.git [REF]=refs/tags/v1 [VERSION]=1)
    strategy_upgrade app config "$WORK" record 2>/dev/null
    strategy_commit app "$WORK"
    __assert_app one
    assert_eq 1 "${record[VERSION]}"
}

# shellcheck disable=SC2034 # read through namerefs
test_a_failure_keeps_the_old_version() {
    local -A record
    local -A config
    local -A MODULE_STRATEGY=([app]=git)

    __setup
    __install_and_record
    printf 'built\n' > "$MP_INSTALL_DIR/app/built"
    __publish two

    # After the strategy, such as by a hook.
    strategy_upgrade app config "$WORK" record 2>/dev/null
    assert_eq two "$("$MP_BIN_DIR/app")"
    strategy_undo app "$WORK"
    __assert_app one hook
    assert_file "$MP_INSTALL_DIR/app/built" --content built
    __new_work

    config[BIN]=nope
    run_cmd strategy_upgrade app config "$WORK" record
    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [app] the new version has no file BIN=nope"
    strategy_undo app "$WORK"
    __assert_app one command
    __new_work

    config+=([BIN]=app [REF]=refs/tags/nope)
    run_cmd strategy_upgrade app config "$WORK" record
    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [app] cannot fetch nope of https://example.com/o/app.git"
    strategy_undo app "$WORK"
    __assert_app one fetch
}

test_files_of_the_hook_and_a_program_that_is_not_executable() {
    local -A record
    local -A config

    __setup
    chmod -x -- "$SANDBOX/source/app"
    git -C "$SANDBOX/source" commit --quiet -a -m mode
    git -C "$SANDBOX/source" push --quiet origin HEAD:main
    config[REF]="$(git -C "$SANDBOX/source" rev-parse HEAD)"
    mkdir -p -- "$MP_MODULES/app"
    printf '#!/usr/bin/env bash\n' > "$MP_MODULES/app/post-install.sh"
    mock_reply xdg-desktop-menu 0
    config+=([NAME]=App [DESCRIPTION]=x [BIN]=$'app\nbuild/tool' [DESKTOP_EXEC]=build/tool)

    strategy_install app config "$WORK" record 2>/dev/null
    assert_eq one "$("$MP_BIN_DIR/app")"
    assert_contains "$(< "${record[DESKTOP]}")" "$MP_INSTALL_DIR/app/build/tool"
    run_cmd strategy_finish app config "$WORK" record
    assert_status 1
    assert_contains "$RUN_STDERR" "BIN=build/tool"

    mkdir -- "$MP_INSTALL_DIR/app/build"
    printf '#!/bin/sh\necho tool\n' > "$MP_INSTALL_DIR/app/build/tool"
    strategy_finish app config "$WORK" record
    assert_eq tool "$("$MP_BIN_DIR/tool")"
}

# shellcheck disable=SC2034 # read through namerefs
test_every_check_before_the_confirmation() {
    local -A record
    local -A config

    __setup
    config[REQUIRES_PACKAGE]=$'python3-gi\ngettext'
    run_cmd strategy_check_install app config
    assert_status 0

    mock_reply dpkg-query 1 --args "* gettext"
    mkdir -p -- "$MP_INSTALL_DIR/app" "$MP_BIN_DIR"
    printf 'mine\n' > "$MP_BIN_DIR/app"
    run_cmd strategy_check_install app config
    assert_status 1
    assert_contains "$RUN_STDERR" "[app] needs more packages; install them with: sudo apt-get install gettext"
    assert_contains "$RUN_STDERR" "[app] $MP_INSTALL_DIR/app exists already"
    assert_contains "$RUN_STDERR" "[app] $MP_BIN_DIR/app exists already"
}

# shellcheck disable=SC2034 # read through namerefs
test_detect() {
    local -A record
    local -A config
    local -A entry

    __setup
    __install_and_record
    registry_load app entry
    run_cmd strategy_detect app entry
    assert_status 0

    rm -r -- "$MP_INSTALL_DIR/app"
    run_cmd strategy_detect app entry
    assert_status 1

    unset 'entry[INSTALL_PATH]'
    run_cmd strategy_detect app entry
    assert_status 1
    assert_eq "" "$RUN_STDERR"
}

run_tests
