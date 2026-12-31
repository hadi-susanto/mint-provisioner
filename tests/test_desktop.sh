#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# ENTRY is the menu entry of the module app, WORK its work directory. Fills the `config` and `record` of the caller.
# shellcheck disable=SC2034 # read through namerefs
__setup() {
    use_lib integrate/desktop.sh
    ENTRY="$HOME/.local/share/applications/mp-app.desktop"
    WORK="$SANDBOX/work"
    config=([NAME]="My App" [DESCRIPTION]="Does it." [DESKTOP_EXEC]=bin/app)
    record=([INSTALL_PATH]=/opt/app)
    mkdir -p -- "$WORK" "$MP_STATE_DIR/registry"
}

# Records an entry and writes it: __install_old [path].
__install_old() {
    local path="${1:-$ENTRY}"

    printf '%s\n' INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=github STRATEGY=archive "DESKTOP=$path" \
        > "$MP_STATE_DIR/registry/app.conf"
    mkdir -p -- "${path%/*}"
    printf 'old\n' > "$path"
}

# Writes the new entry.
__install_new() {
    desktop_prepare app "$WORK" record
    desktop_install app config "$WORK" record
}

# Prints the value of a key of the entry: __value <key>.
__value() {
    sed -n "s/^$1=//p" "$ENTRY"
}

test_the_content() {
    local -A config
    local -A record

    __setup
    desktop_check app
    __install_new
    assert_eq "$ENTRY 644" "${record[DESKTOP]} $(stat -c %a -- "$ENTRY")"
    assert_file "$ENTRY" --content '[Desktop Entry]
Type=Application
Name=My App
Comment=Does it.
Exec=/opt/app/bin/app
Terminal=false'

    config+=([DESKTOP_ICON]=app.svg [DESKTOP_CATEGORIES]="Development;IDE;" [DESKTOP_WM_CLASS]=jetbrains-app
        [DESKTOP_ARG]=$'--new\n%f')
    rm -- "$ENTRY"
    __install_new
    assert_file "$ENTRY" --content '[Desktop Entry]
Type=Application
Name=My App
Comment=Does it.
Exec=/opt/app/bin/app --new %f
Icon=/opt/app/app.svg
Terminal=false
Categories=Development;IDE;
StartupWMClass=jetbrains-app'

    config[DESKTOP_TERMINAL]=1
    rm -- "$ENTRY"
    __install_new
    assert_eq true "$(__value Terminal)"
}

# The expected values are those of the Desktop Entry Specification: first the quotes of Exec, then the escapes of a value.
# shellcheck disable=SC1003,SC2016 # literal text
test_quotes_and_escapes() {
    local -A config
    local -A record
    local arg
    local expected

    __setup

    while IFS=' ' read -r expected arg; do
        config[DESKTOP_ARG]="$arg"
        rm -f -- "$ENTRY"
        __install_new
        assert_eq "/opt/app/bin/app ${expected//_/ }" "$(__value Exec)" "$arg"
    done <<'EOF'
%U %U
%%d %d
--file=%%f --file=%f
"two_words" two words
"it's" it's
"say_\\"hi\\"" say "hi"
"\\$HOME" $HOME
"\\`id\\`" `id`
"a\\\\b" a\b
"50%%_off" 50% off
EOF

    record[INSTALL_PATH]='/opt/my apps/app'
    config+=([NAME]='A\B' [DESKTOP_ICON]=a.svg)
    unset 'config[DESKTOP_ARG]'
    rm -- "$ENTRY"
    __install_new
    assert_eq '"/opt/my apps/app/bin/app"' "$(__value Exec)"
    assert_eq '/opt/my apps/app/a.svg' "$(__value Icon)"
    assert_eq 'A\\B' "$(__value Name)"
}

test_undo() {
    local -A config
    local -A record

    __setup
    desktop_undo app "$WORK"
    __install_new

    # As post-install.sh may do.
    printf 'MimeType=audio/mpeg;\n' >> "$ENTRY"
    desktop_undo app "$WORK"
    assert_no_file "$ENTRY"
    desktop_undo app "$WORK"

    # An interrupted undo runs again.
    __install_old
    __install_new
    printf 'MimeType=audio/mpeg;\n' >> "$ENTRY"
    cp -r -- "$WORK" "$SANDBOX/copy"
    desktop_undo app "$WORK"
    assert_file "$ENTRY" --content old
    desktop_undo app "$SANDBOX/copy"
    assert_file "$ENTRY" --content old
}

test_commit() {
    local -A config
    local -A record

    __setup
    desktop_commit app "$WORK"

    # The new version has one too.
    __install_old
    __install_new
    desktop_commit app "$WORK"
    assert_eq "My App" "$(__value Name)"

    # It has none any more. An upgrade starts with a copy of the old entry.
    record[DESKTOP]="$ENTRY"
    desktop_prepare app "$WORK" record
    assert_eq unset "${record[DESKTOP]-unset}"
    assert_file "$ENTRY"
    desktop_commit app "$WORK"
    assert_no_file "$ENTRY"
}

test_xdg_data_home_moves_the_entry() {
    local -A config
    local -A record

    __setup
    __install_old
    export XDG_DATA_HOME="$SANDBOX/data"
    __install_new
    desktop_commit app "$WORK"

    assert_no_file "$ENTRY"
    assert_file "$SANDBOX/data/applications/mp-app.desktop"
    assert_eq "$SANDBOX/data/applications/mp-app.desktop" "${record[DESKTOP]}"
}

test_an_entry_that_mp_did_not_write_is_refused() {
    local -A config
    local -A record
    local kind
    local before

    __setup

    # Not recorded, and a link at a recorded path.
    for kind in unrecorded link; do
        __install_old

        case "$kind" in
            unrecorded) rm -- "$MP_STATE_DIR/registry/app.conf" ;;
            link) ln -sf -- /etc/hostname "$ENTRY" ;;
        esac

        before="$(stat -c '%F %s' -- "$ENTRY")"
        run_cmd desktop_check app
        assert_status 1
        assert_eq "[ERR ] [app] $ENTRY exists already, but it is not a menu entry that mp made for this module; delete it when you do not need it, then try again" \
            "$RUN_STDERR"

        # Created during the confirmation.
        desktop_prepare app "$WORK" record
        run_cmd desktop_install app config "$WORK" record
        assert_status 1
        desktop_undo app "$WORK"
        assert_eq "$before" "$(stat -c '%F %s' -- "$ENTRY")" "$kind"
        rm -- "$ENTRY"
    done
}

test_removal() {
    local -A config
    local -A record
    local path

    __setup
    __install_old
    printf 'changed by a hook\n' >> "$ENTRY"
    desktop_remove app "$ENTRY"
    assert_no_file "$ENTRY"
    desktop_remove app "$ENTRY"

    for path in "$HOME/.local/share/applications/firefox.desktop" mp-app.desktop "$HOME/mp-other.desktop"; do
        mkdir -p -- "$HOME/.local/share/applications"
        printf 'x\n' > "$HOME/.local/share/applications/firefox.desktop"
        run_cmd desktop_remove app "$path"
        assert_status 1
        assert_eq "[ERR ] [app] the recorded DESKTOP is not a menu entry of this module: $path" "$RUN_STDERR"
        assert_file "$HOME/.local/share/applications/firefox.desktop"
    done
}

run_tests
