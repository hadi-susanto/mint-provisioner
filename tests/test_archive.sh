#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# SOURCE is a folder with release 2.0 of the module app, below the folder app-2.0. APP is the install folder of the
# module, ENTRY its menu entry and WORK its work directory. Fills the `config` and `record` of the caller.
# shellcheck disable=SC2034 # read through namerefs
__setup() {
    use_lib dispatch/strategy.sh
    SOURCE="$SANDBOX/source"
    APP="$MP_INSTALL_DIR/app"
    ENTRY="$HOME/.local/share/applications/mp-app.desktop"
    WORK="$SANDBOX/work"
    PATH="$PATH:$MP_BIN_DIR"
    record=()
    config=([NAME]=App [DESCRIPTION]=x [SOURCE]=github [STRATEGY]=archive [VERSION]=2.0 [ARCHIVE_ROOT]="*"
        [BIN]=$'bin/app\nbin/tool.sh:tool')
    mkdir -p -- "$WORK" "$MP_STATE_DIR/registry" "$SOURCE/app-2.0/bin" "$SOURCE/app-2.0/conf"
    printf '#!/bin/sh\necho 2.0\n' | tee "$SOURCE/app-2.0/bin/app" > "$SOURCE/app-2.0/bin/tool.sh"
    printf 'new\n' > "$SOURCE/app-2.0/conf/settings"
    printf 'icon\n' > "$SOURCE/app-2.0/app.svg"
}

# Packs the content of SOURCE as the download, whose programs are not executable: __pack <file name> [tar option]...
__pack() {
    config[DOWNLOAD_FILE]="$SANDBOX/$1"
    rm -f -- "${config[DOWNLOAD_FILE]}"

    if [[ "$1" == *.zip ]]; then
        (cd -- "$SOURCE" && zip -qr "${config[DOWNLOAD_FILE]}" -- *)

        return
    fi

    (cd -- "$SOURCE" && tar --force-local "${@:2}" -cf "${config[DOWNLOAD_FILE]}" -- *)
}

# Installs and records version 1.0, with a menu entry.
__install_old() {
    mkdir -p -- "$APP/bin" "$APP/conf" "$MP_BIN_DIR" "${ENTRY%/*}"
    printf '#!/bin/sh\necho 1.0\n' > "$APP/bin/app"
    chmod +x -- "$APP/bin/app"
    printf 'mine\n' > "$APP/conf/settings"
    printf 'old\n' > "$ENTRY"
    ln -s -- "$APP/bin/app" "$MP_BIN_DIR/app"
    printf '%s\n' VERSION=1.0 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=github STRATEGY=archive "INSTALL_PATH=$APP" \
        "LINK=$MP_BIN_DIR/app" "DESKTOP=$ENTRY" > "$MP_STATE_DIR/registry/app.conf"
}

# Checks that version 1.0 is as __install_old left it, and nothing is beside it: __assert_old [message].
__assert_old() {
    assert_eq 1.0 "$("$MP_BIN_DIR/app")" "${1:-}"
    assert_eq mine "$(cat -- "$APP/conf/settings")" "${1:-}"
    assert_eq old "$(cat -- "$ENTRY")" "${1:-}"
    assert_eq "app app" "$(ls -A -- "$MP_INSTALL_DIR") $(ls -A -- "$MP_BIN_DIR")" "${1:-}"
}

# Prints the names in a folder, space-separated.
__names() {
    find "$1" -mindepth 1 -maxdepth 1 -printf '%f\n' | LC_ALL=C sort | paste -sd' '
}

# Installs the download over version 1.0, which must fail with an error and change nothing: __assert_refused <error>.
__assert_refused() {
    run_cmd strategy_install app config "$WORK" record
    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [app] $1"
    strategy_undo app "$WORK"
    __assert_old "$1"
}

test_install() {
    local -A config
    local -A record

    __setup
    __pack app.tar.gz -z
    config+=([DESKTOP_EXEC]=bin/app [DESKTOP_ARG]=%f [DESKTOP_ICON]=app.svg)
    strategy_check_file app archive app.tar.gz
    strategy_check_install app config
    strategy_install app config "$WORK" record

    assert_eq 2.0 "$("$MP_BIN_DIR/app")"
    assert_eq 2.0 "$("$MP_BIN_DIR/tool")"
    assert_eq "app.svg bin conf" "$(__names "$APP")"
    assert_eq 755 "$(stat -c %a -- "$APP")"
    assert_contains "$(cat -- "$ENTRY")" "Exec=$APP/bin/app %f"
    assert_contains "$(cat -- "$ENTRY")" "Icon=$APP/app.svg"
    assert_eq "2.0 $APP $ENTRY" "${record[VERSION]} ${record[INSTALL_PATH]} ${record[DESKTOP]}"
    assert_eq "$MP_BIN_DIR/app"$'\n'"$MP_BIN_DIR/tool" "${record[LINK]}"

    # The user needs no sudo for it, and the download stays for the command to delete.
    assert_mock_log ""
    assert_file "${config[DOWNLOAD_FILE]}"
}

# tar finds the compression in the content, so a name without an extension works too (D136).
test_formats() {
    local -A config
    local -A record
    local -A MODULE_STRATEGY=([app]=archive)
    local format

    __setup

    for format in "app.tgz -z" "app.txz -J" "app.tar.bz2 -j" "app.tar" "linux64 -z" "with:colon.tar.gz -z" "app.zip"; do
        # shellcheck disable=SC2086 # the name, and the option of tar
        __pack $format
        strategy_check_file app archive "${format% *}"
        strategy_install app config "$WORK" record
        assert_eq 2.0 "$("$MP_BIN_DIR/app")" "$format"
        strategy_undo app "$WORK"
        assert_eq "" "$(ls -A -- "$MP_INSTALL_DIR")$(ls -A -- "$MP_BIN_DIR")" "$format"
    done
}

test_unzip_is_needed_only_for_zip() {
    use_lib dispatch/strategy.sh
    mock_missing unzip

    run_cmd strategy_check_file app archive app.zip
    assert_status 1
    assert_eq "[ERR ] [app] unzip is not installed; install it with: sudo apt-get install unzip" "$RUN_STDERR"
    run_cmd strategy_check_file app archive app.tar.gz
    assert_status 0
}

# shellcheck disable=SC2034 # read through namerefs
test_a_file_that_is_no_archive() {
    local -A config
    local -A record
    local -A MODULE_STRATEGY=([app]=archive)
    local name

    __setup
    __install_old

    # tar accepts the last one, but finds nothing in it.
    printf '<html>\n' > "$SANDBOX/page.tar.gz"
    printf '<html>\n' > "$SANDBOX/page.zip"
    : > "$SANDBOX/empty.tar.gz"
    printf 'hi\n' | gzip > "$SANDBOX/text.gz"

    for name in page.tar.gz page.zip empty.tar.gz text.gz; do
        config[DOWNLOAD_FILE]="$SANDBOX/$name"

        if [[ "$name" == text.gz ]]; then
            __assert_refused "text.gz is empty, or not an archive"
        else
            __assert_refused "cannot extract $name"
        fi
    done
}

test_the_root_of_the_archive() {
    local -A config
    local -A record
    local -A MODULE_STRATEGY=([app]=archive)

    __setup
    __install_old

    # A folder that nothing may write to, and one whose mode the archive sets.
    mkdir -- "$SOURCE/app-2.0/locked"
    printf 'x\n' > "$SOURCE/app-2.0/locked/file"
    chmod 555 -- "$SOURCE/app-2.0/locked"
    chmod 700 -- "$SOURCE/app-2.0"
    __pack app.tar
    chmod 755 -- "$SOURCE/app-2.0/locked"

    config[ARCHIVE_ROOT]=app-2.0
    strategy_install app config "$WORK" record
    assert_eq "app.svg bin conf locked 755" "$(__names "$APP") $(stat -c %a -- "$APP")"
    strategy_undo app "$WORK"
    __assert_old

    # The whole archive.
    unset 'config[ARCHIVE_ROOT]'
    config[BIN]=app-2.0/bin/app
    strategy_install app config "$WORK" record
    assert_eq "app-2.0" "$(ls -A -- "$APP")"
    strategy_undo app "$WORK"
    __assert_old

    config[ARCHIVE_ROOT]=app-3.0
    __assert_refused "the archive has no folder ARCHIVE_ROOT=app-3.0"
    config[ARCHIVE_ROOT]=../..
    __assert_refused "the archive has no folder ARCHIVE_ROOT=../.."

    printf 'x\n' > "$SOURCE/README"
    __pack app.tar
    config[ARCHIVE_ROOT]="*"
    __assert_refused "ARCHIVE_ROOT=* needs an archive with a single folder at the top, but this one has 2 entries there"
    rm -r -- "$SOURCE/app-2.0"
    __pack app.tar
    __assert_refused "ARCHIVE_ROOT=* needs an archive with a single folder at the top, but this one has 1 entries there"
}

test_a_missing_file_keeps_the_old_version() {
    local -A config
    local -A record
    local -A MODULE_STRATEGY=([app]=archive)

    __setup
    __install_old
    config+=([DESKTOP_EXEC]=bin/gui [DESKTOP_ICON]=gui.svg)
    config[BIN]=$'bin/app\nbin/gone:app'
    printf 'secret\n' > "$SANDBOX/outside"
    chmod 600 -- "$SANDBOX/outside"
    __pack app.tar

    __assert_refused "the archive has no file BIN=bin/gone"
    assert_contains "$RUN_STDERR" "the archive has no file DESKTOP_EXEC=bin/gui"
    assert_contains "$RUN_STDERR" "the archive has no file DESKTOP_ICON=gui.svg"

    # A link in the archive must not make mp change a file somewhere else (D137).
    unset 'config[DESKTOP_EXEC]' 'config[DESKTOP_ICON]'
    config[BIN]=bin/gone
    ln -s -- "$SANDBOX/outside" "$SOURCE/app-2.0/bin/gone"
    __pack app.tar
    __assert_refused "the archive has no file BIN=bin/gone"
    assert_eq 600 "$(stat -c %a -- "$SANDBOX/outside")"
}

test_upgrade_and_undo() {
    local -A config
    local -A record
    local -A MODULE_STRATEGY=([app]=archive)

    __setup
    __install_old
    __pack app.tar
    config[BIN]=bin/tool.sh:tool
    config[DESKTOP_EXEC]=bin/app
    registry_load app record
    strategy_upgrade app config "$WORK" record
    assert_eq "2.0 $MP_BIN_DIR/tool $ENTRY" "${record[VERSION]} ${record[LINK]} ${record[DESKTOP]}"
    assert_contains "$(cat -- "$ENTRY")" "Name=App"
    strategy_undo app "$WORK"
    __assert_old

    # The new version has no menu entry.
    rm -r -- "$WORK"
    mkdir -- "$WORK"
    unset 'config[DESKTOP_EXEC]'
    registry_load app record
    strategy_upgrade app config "$WORK" record
    assert_eq unset "${record[DESKTOP]-unset}"
    assert_file "$ENTRY"
    strategy_commit app "$WORK"
    assert_no_file "$ENTRY"
    assert_eq "app tool" "$(ls -A -- "$MP_INSTALL_DIR") $(ls -A -- "$MP_BIN_DIR")"
}

test_kept_paths() {
    local -A config
    local -A record

    __setup
    __install_old
    mkdir -- "$APP/ext" "$SOURCE/app-2.0/ext"
    printf 'mine\n' > "$APP/ext/mine"
    printf 'new\n' > "$SOURCE/app-2.0/ext/new"

    # A user may keep the real file somewhere else.
    ln -s -- /etc/hostname "$APP/conf/linked"
    __pack app.tar
    config[KEEP_PATH]=$'conf/settings\nconf/linked\nconf/gone\next/'
    strategy_install app config "$WORK" record

    assert_eq 2.0 "$("$MP_BIN_DIR/app")"
    assert_eq mine "$(cat -- "$APP/conf/settings")"
    assert_eq /etc/hostname "$(readlink -- "$APP/conf/linked")"
    assert_eq "linked settings" "$(__names "$APP/conf")"
    assert_eq mine "$(ls -A -- "$APP/ext")"
}

test_a_kept_path_must_stay_in_the_folder() {
    local -A config
    local -A record
    local -A MODULE_STRATEGY=([app]=archive)
    local path

    __setup
    __install_old
    mkdir -- "$SANDBOX/outside"
    printf 'theirs\n' | tee "$SANDBOX/outside/settings" > "$MP_INSTALL_DIR/../beside"
    __pack app.tar

    for path in ../../beside conf/.. .; do
        config[KEEP_PATH]="$path"
        __assert_refused "KEEP_PATH=$path leaves the install folder"
    done

    # The new version has a link where the old one has a folder.
    rm -r -- "$SOURCE/app-2.0/conf"
    ln -s -- "$SANDBOX/outside" "$SOURCE/app-2.0/conf"
    __pack app.tar
    config[KEEP_PATH]=conf/settings
    __assert_refused "KEEP_PATH=conf/settings leaves the install folder"
    assert_eq theirs "$(cat -- "$SANDBOX/outside/settings")"
}

test_problems_before_the_confirmation() {
    local -A config
    local -A record

    __setup
    __install_old
    rm -- "$MP_STATE_DIR/registry/app.conf"
    printf 'mine\n' > "$MP_BIN_DIR/tool"
    config[DESKTOP_EXEC]=bin/app

    # All are reported.
    run_cmd strategy_check_install app config
    assert_status 1
    assert_contains "$RUN_STDERR" "[app] $APP exists already"
    assert_contains "$RUN_STDERR" "[app] $MP_BIN_DIR/app exists already"
    assert_contains "$RUN_STDERR" "[app] $MP_BIN_DIR/tool exists already"
    assert_contains "$RUN_STDERR" "[app] $ENTRY exists already"
}

# shellcheck disable=SC2034 # read through namerefs
test_a_running_program() {
    local -A config
    local -A record
    local -A MODULE_STRATEGY=([app]=archive)
    local program_pid

    __setup
    __install_old
    __pack app.tar
    cp -- "$(command -v sleep)" "$APP/daemon"
    "$APP/daemon" 60 &
    program_pid=$!

    until [[ "$(readlink "/proc/$program_pid/exe")" == */daemon ]]; do
        sleep 0.01
    done

    run_cmd strategy_check_install app config
    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [app] is running, so its files cannot be replaced; close it, then try again: daemon ($program_pid)"

    # Started during the confirmation.
    __assert_refused "is running"

    # Only 1 allows it.
    config[UPGRADE_WHILE_RUNNING]=0
    run_cmd strategy_check_install app config
    assert_status 1
    config[UPGRADE_WHILE_RUNNING]=1
    strategy_check_install app config
    strategy_install app config "$WORK" record
    assert_eq 2.0 "$("$MP_BIN_DIR/app")"
    kill "$program_pid"
}

# shellcheck disable=SC2034 # read through namerefs
test_detect_and_remove() {
    local -A config
    local -A record
    local -A entry

    __setup
    __install_old
    registry_load app entry
    rm -- "$MP_BIN_DIR/app"
    run_cmd strategy_detect app entry
    assert_status 0

    strategy_remove app entry
    assert_eq "" "$(ls -A -- "$MP_INSTALL_DIR")$(ls -A -- "$MP_BIN_DIR")$(ls -A -- "${ENTRY%/*}")"
    run_cmd strategy_detect app entry
    assert_status 1
    strategy_remove app entry
}

run_tests
