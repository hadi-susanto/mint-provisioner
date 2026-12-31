#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __PIN=/etc/apt/preferences.d/mozilla.pref

# WORK is the work directory of the module app, ENTRY a file in the home folder and PIN the real path of a system file.
__setup() {
    use_lib core/files.sh
    WORK="$SANDBOX/work"
    ENTRY="$HOME/.local/share/app.desktop"
    PIN="$MP_SYSTEM_ROOT$__PIN"
    mkdir -p -- "$WORK" "$MP_STATE_DIR/registry" "${ENTRY%/*}" "${PIN%/*}"
}

# Records files of app: __record <path>...
__record() {
    printf '%s\n' INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=apt STRATEGY=package "${@/#/FILE=}" \
        > "$MP_STATE_DIR/registry/app.conf"
}

test_new_files_and_their_undo() {
    local -A record=()

    __setup
    files_note app "$WORK" "$ENTRY"
    files_note app "$WORK" "$__PIN"
    printf 'new\n' | tee "$ENTRY" > "$PIN"

    # A second hook of the run writes it again.
    files_note app "$WORK" "$__PIN"

    files_record app "$WORK" record
    assert_eq "$ENTRY"$'\n'"$__PIN" "${record[FILE]}"
    assert_mock_log ""

    files_undo app "$WORK"
    assert_no_file "$ENTRY"
    assert_no_file "$PIN"
    assert_mock_log "sudo rm -f -- $PIN"
    files_undo app "$WORK"
}

# A hook that stops between the note and the file leaves nothing to record or to delete.
test_a_noted_file_that_was_not_created() {
    local -A record=([FILE]=/etc/old)

    __setup
    files_note app "$WORK" "$__PIN"
    files_record app "$WORK" record
    assert_eq unset "${record[FILE]-unset}"
    files_undo app "$WORK"
    assert_mock_log ""

    files_undo app "$SANDBOX"
    files_record app "$SANDBOX" record
}

test_a_recorded_file_is_written_again_and_survives_the_undo() {
    local -A record=()

    __setup
    __record "$ENTRY" "$__PIN" /etc/gone
    printf 'old\n' | tee "$ENTRY" > "$PIN"

    files_note app "$WORK" "$__PIN"
    printf 'new\n' > "$PIN"

    # The hook did not name the first one this time.
    files_record app "$WORK" record
    assert_eq "$ENTRY"$'\n'"$__PIN" "${record[FILE]}"

    files_undo app "$WORK"
    assert_file "$ENTRY" --content old
    assert_file "$PIN" --content new
    assert_mock_log ""
}

test_a_file_of_the_user_is_refused() {
    __setup
    printf 'mine\n' > "$PIN"
    ln -s -- missing "$ENTRY"

    run_cmd files_note app "$WORK" "$__PIN"
    assert_status 1
    assert_eq "[WARN] [app] $__PIN exists already, but mp did not create it for this module, so it is not changed" \
        "$RUN_STDERR"

    run_cmd files_note app "$WORK" "$ENTRY"
    assert_status 1

    files_undo app "$WORK"
    assert_file "$PIN" --content mine
    assert_eq missing "$(readlink -- "$ENTRY")"
}

test_paths_that_are_not_valid() {
    local path

    __setup

    for path in "" etc/x / /etc/ /etc//x /etc/../x /etc/./x /etc/.. $'/etc/a\nb' "/etc/\"a'"; do
        run_cmd files_note app "$WORK" "$path"
        assert_status 2
        assert_contains "$RUN_STDERR" "[ERR ] [app] not a valid path of a file: " "$path"
        run_cmd files_remove app "$path"
        assert_status 1
    done

    run_cmd files_note app "$WORK" /etc/apt
    assert_status 2
    assert_contains "$RUN_STDERR" "[app] /etc/apt is a folder, not a file"
    assert_eq "" "$(ls -A -- "$WORK")"
    assert_mock_log ""
}

test_a_folder_that_the_user_cannot_look_into() {
    if (( EUID == 0 )); then
        return 0
    fi

    local -A record=()
    local status=0

    __setup
    mkdir -- "$MP_SYSTEM_ROOT/etc/closed"
    printf 'x\n' > "$MP_SYSTEM_ROOT/etc/closed/file"
    __record /etc/closed/file
    chmod 000 -- "$MP_SYSTEM_ROOT/etc/closed"

    run_cmd files_note app "$WORK" /etc/closed/sub/new
    status="$RUN_STATUS"

    # A recorded file may still be there, so it stays recorded.
    files_record app "$WORK" record
    chmod 755 -- "$MP_SYSTEM_ROOT/etc/closed"

    assert_eq 2 "$status"
    assert_contains "$RUN_STDERR" "[app] cannot look into the folder of /etc/closed/sub/new"
    assert_eq /etc/closed/file "${record[FILE]}"
}

# For a font, the file is a link to a folder.
test_a_link_to_a_folder_is_a_file() {
    local -A record=()

    __setup
    files_note app "$WORK" "$ENTRY"
    mkdir -- "$SANDBOX/fonts"
    ln -s -- "$SANDBOX/fonts" "$ENTRY"
    files_note app "$WORK" "$ENTRY"
    files_record app "$WORK" record
    assert_eq "$ENTRY" "${record[FILE]}"

    files_remove app "$ENTRY"
    assert_eq "" "$(ls -A -- "${ENTRY%/*}")"
    [[ -d "$SANDBOX/fonts" ]]
}

test_remove() {
    __setup
    printf 'x\n' | tee "$ENTRY" > "$PIN"

    files_remove app "$ENTRY"
    assert_mock_log ""
    files_remove app "$__PIN"
    assert_mock_log "sudo rm -f -- $PIN"

    # Gone already: no sudo again.
    files_remove app "$ENTRY"
    files_remove app "$__PIN"
    assert_mock_log ""

    mkdir -- "$ENTRY"
    run_cmd files_remove app "$ENTRY"
    assert_status 0
    assert_eq "[WARN] [app] $ENTRY is a folder by now, so it stays" "$RUN_STDERR"
}

test_a_broken_registry_entry_deletes_nothing() {
    local -A record=()

    __setup
    files_note app "$WORK" "$ENTRY"
    printf 'x\n' > "$ENTRY"
    printf 'BOGUS=1\n' > "$MP_STATE_DIR/registry/app.conf"

    run_cmd files_undo app "$WORK"
    assert_status 1
    run_cmd files_record app "$WORK" record
    assert_status 1
    run_cmd files_note app "$WORK" "$__PIN"
    assert_status 2
    assert_file "$ENTRY"
}

test_which_files_need_sudo() {
    __setup
    run_cmd files_needs_sudo "$HOME/x"
    assert_status 1
    run_cmd files_needs_sudo "${HOME}2/x"
    assert_status 0
    HOME=""
    run_cmd files_needs_sudo /etc/x
    assert_status 0
}

run_tests
