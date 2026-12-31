#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# APP is the install folder of the module app, with one program, and WORK its work directory. Fills the `config` and
# `record` of the caller.
# shellcheck disable=SC2034 # read through namerefs
__setup() {
    use_lib strategy/entries.sh
    APP="$MP_INSTALL_DIR/app"
    ENTRY="$HOME/.local/share/applications/mp-app.desktop"
    WORK="$SANDBOX/work"
    PATH="$PATH:$MP_BIN_DIR"
    config=([NAME]=App [DESCRIPTION]=x)
    record=([INSTALL_PATH]="$APP")
    mkdir -p -- "$WORK" "$APP/bin" "$MP_BIN_DIR" "$MP_STATE_DIR/registry" "$MP_MODULES/app"
    printf 'program\n' > "$APP/bin/app"
}

# Gives the module a post-install.sh.
__add_hook() {
    printf 'exit 0\n' > "$MP_MODULES/app/post-install.sh"
}

# Prints the links as <name>=<target in APP>, comma-separated.
__links() {
    find "$MP_BIN_DIR" -mindepth 1 -printf '%f=%l\n' | LC_ALL=C sort | sed "s|=$APP/|=|" | paste -sd,
}

test_links_and_menu_entry() {
    local -A config
    local -A record

    __setup
    config+=([BIN]=$'bin/app\nwrapper:tool' [DESKTOP_EXEC]=wrapper)
    entries_check app config
    link_prepare app "$WORK" record
    desktop_prepare app "$WORK" record
    entries_install app config "$WORK" record

    # The file of the second one does not exist yet.
    assert_eq "app=bin/app,tool=wrapper" "$(__links)"
    assert_eq "$MP_BIN_DIR/app"$'\n'"$MP_BIN_DIR/tool" "${record[LINK]}"
    assert_eq "$ENTRY" "${record[DESKTOP]}"
}

test_a_module_without_entries() {
    local -A config
    local -A record

    __setup
    entries_check app config
    entries_check_files app config "$APP"
    entries_install app config "$WORK" record
    assert_eq "" "$(__links)"
    assert_no_file "$ENTRY"
}

test_everything_in_the_way_is_reported() {
    local -A config
    local -A record

    __setup
    config+=([BIN]=$'bin/app\nbin/tool' [DESKTOP_EXEC]=bin/app)
    mkdir -p -- "${ENTRY%/*}"
    printf 'mine\n' | tee "$MP_BIN_DIR/app" "$MP_BIN_DIR/tool" > "$ENTRY"

    run_cmd entries_check app config
    assert_status 1
    assert_contains "$RUN_STDERR" "[app] $MP_BIN_DIR/app exists already"
    assert_contains "$RUN_STDERR" "[app] $MP_BIN_DIR/tool exists already"
    assert_contains "$RUN_STDERR" "[app] $ENTRY exists already"
}

test_missing_files() {
    local -A config
    local -A record

    __setup
    config+=([BIN]=$'bin/app\nwrapper:tool' [DESKTOP_EXEC]=gui [DESKTOP_ICON]=app.svg)

    # Without a post-install.sh, --before-hook changes nothing.
    run_cmd entries_check_files app config "$APP" --before-hook
    assert_status 1
    assert_eq "[ERR ] [app] the new version has no file BIN=wrapper
[ERR ] [app] the new version has no file DESKTOP_EXEC=gui
[ERR ] [app] the new version has no file DESKTOP_ICON=app.svg" "$RUN_STDERR"
    assert_eq 1 "$([[ -x "$APP/bin/app" ]] && echo 1)"

    __add_hook
    run_cmd entries_check_files app config "$APP" --before-hook
    assert_status 0
    assert_eq "" "$RUN_STDERR"

    # After the hook, every file has to be there.
    printf 'x\n' | tee "$APP/wrapper" > "$APP/gui"
    run_cmd entries_check_files app config "$APP"
    assert_status 1
    assert_eq "[ERR ] [app] the new version has no file DESKTOP_ICON=app.svg" "$RUN_STDERR"

    printf 'x\n' > "$APP/app.svg"
    chmod 644 -- "$APP/app.svg"
    entries_check_files app config "$APP"
    [[ -x "$APP/wrapper" && -x "$APP/gui" && ! -x "$APP/app.svg" ]]

    run_cmd entries_check_files app config "$APP" --other
    assert_status 2
}

# Also with a hook, which must not make mp change a file somewhere else (D137).
test_a_path_must_stay_in_the_folder() {
    local -A config
    local -A record
    local path

    __setup
    __add_hook
    printf 'secret\n' > "$SANDBOX/outside"
    chmod 600 -- "$SANDBOX/outside"
    ln -s -- "$SANDBOX/outside" "$APP/linked"
    ln -s -- "$SANDBOX" "$APP/folder"

    for path in ../gone linked folder/outside folder/gone; do
        config[BIN]="$path"
        run_cmd entries_check_files app config "$APP" --before-hook
        assert_status 1
        assert_eq "[ERR ] [app] the new version has no file BIN=$path" "$RUN_STDERR"
    done

    assert_eq 600 "$(stat -c %a -- "$SANDBOX/outside")"
}

run_tests
