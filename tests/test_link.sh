#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# BIN is the bin folder, which is on PATH, APP the install folder of the module yq, and WORK its work directory.
__setup() {
    use_lib integrate/link.sh
    BIN="$MP_BIN_DIR"
    APP="$MP_INSTALL_DIR/yq"
    WORK="$SANDBOX/work"
    PATH="$PATH:$BIN"
    mkdir -p -- "$WORK" "$BIN" "$APP" "$MP_STATE_DIR/registry"
}

# Creates and records links of yq to its old command: __install_old <name>...
__install_old() {
    local name

    printf '%s\n' VERSION=1 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=github STRATEGY=binary "INSTALL_PATH=$APP" \
        "${@/#/LINK=$BIN/}" > "$MP_STATE_DIR/registry/yq.conf"

    for name in "$@"; do
        ln -s -- "$APP/old" "$BIN/$name"
    done
}

# Prints the links as <name>=<target>, without the install folder, comma-separated.
__links() {
    find "$BIN" -mindepth 1 -printf '%f=%l\n' | sort | sed "s|=$APP/|=|" | paste -sd,
}

test_new_links_and_their_undo() {
    local -A record=()

    __setup
    rmdir -- "$BIN"
    link_check yq yq
    link_prepare yq "$WORK" record
    link_bin yq "$APP/new" yq "$WORK" record
    link_bin yq "$APP/new" yq2 "$WORK" record

    assert_eq "yq2=new,yq=new" "$(__links)"
    assert_eq "$BIN/yq"$'\n'"$BIN/yq2" "${record[LINK]}"

    link_undo yq "$WORK"
    assert_eq "" "$(__links)"
    link_undo yq "$WORK"
}

test_replaced_and_dropped_links() {
    # An upgrade starts with a copy of the old entry.
    local -A record

    __setup
    __install_old yq gone
    record=([LINK]="$BIN/yq"$'\n'"$BIN/gone")
    link_prepare yq "$WORK" record
    link_bin yq "$APP/new" yq "$WORK" record
    link_bin yq "$APP/new" added "$WORK" record
    assert_eq "$BIN/yq"$'\n'"$BIN/added" "${record[LINK]}"
    assert_eq "added=new,gone=old,yq=new" "$(__links)"

    # An interrupted undo runs again.
    cp -r -- "$WORK" "$SANDBOX/copy"
    link_undo yq "$WORK"
    assert_eq "gone=old,yq=old" "$(__links)"
    link_undo yq "$SANDBOX/copy"
    assert_eq "gone=old,yq=old" "$(__links)"

    link_prepare yq "$WORK" record
    link_bin yq "$APP/new" yq "$WORK" record
    link_commit yq "$WORK"
    assert_eq "yq=new" "$(__links)"
}

test_undo_and_commit_without_links() {
    __setup
    __install_old yq

    link_undo yq "$WORK"
    link_commit yq "$WORK"

    assert_eq "yq=old" "$(__links)"
}

# A changed MP_BIN_DIR moves the links.
test_links_go_to_the_current_bin_folder() {
    local -A record=()

    __setup
    __install_old yq
    export MP_BIN_DIR="$SANDBOX/other"
    link_check yq yq
    link_prepare yq "$WORK" record
    link_bin yq "$APP/new" yq "$WORK" record
    link_commit yq "$WORK"

    assert_eq "" "$(__links)"
    assert_eq "$APP/new" "$(readlink -- "$SANDBOX/other/yq")"
    assert_eq "$SANDBOX/other/yq" "${record[LINK]}"
}

test_anything_that_mp_did_not_link_is_refused() {
    local -A record=()
    local kind
    local before

    __setup
    __install_old yq

    # Not recorded; recorded, but changed by the user since; and a file at a recorded path.
    for kind in unrecorded changed file; do
        rm -f -- "$BIN/yq" "$BIN/mine"

        case "$kind" in
            unrecorded) ln -s -- "$APP/old" "$BIN/mine" ;;
            changed) ln -s -- /usr/bin/yq "$BIN/yq" ;;
            file) printf 'x\n' > "$BIN/yq" ;;
        esac

        before="$(__links)"
        run_cmd link_check yq "${before%%=*}"
        assert_status 1
        assert_eq "[ERR ] [yq] $BIN/${before%%=*} exists already, but it is not a link that mp made for this module; delete it when you do not need it, then try again" \
            "$RUN_STDERR"

        # Created during the confirmation.
        link_prepare yq "$WORK" record
        run_cmd link_bin yq "$APP/new" "${before%%=*}" "$WORK" record
        assert_status 1
        link_undo yq "$WORK"
        assert_eq "$before" "$(__links)" "$kind"
    done
}

test_removal() {
    __setup
    __install_old yq changed file
    ln -sfn -- /usr/bin/yq "$BIN/changed"
    rm -- "$BIN/file"
    printf 'x\n' > "$BIN/file"

    # The folder may be gone already.
    rmdir -- "$APP"
    link_remove yq "$BIN/yq" "$APP"
    link_remove yq "$BIN/yq" "$APP"

    run_cmd link_remove yq "$BIN/changed" "$APP"
    assert_status 0
    assert_eq "[WARN] [yq] $BIN/changed is not the link that mp made, so it stays" "$RUN_STDERR"
    run_cmd link_remove yq "$BIN/file" "$APP"
    assert_status 0
    assert_contains "$RUN_STDERR" "so it stays"

    # Without a folder, no link can be told apart.
    run_cmd link_remove yq "$BIN/changed" ""
    assert_contains "$RUN_STDERR" "so it stays"
    assert_eq "changed=/usr/bin/yq,file=" "$(__links)"
}

test_a_bin_folder_that_is_not_on_path_is_a_warning_once() {
    local -A record=()

    __setup
    PATH="${PATH%:"$BIN"}"
    link_prepare yq "$WORK" record
    link_bin yq "$APP/new" yq "$WORK" record 2> "$SANDBOX/first"
    link_bin yq "$APP/new" yq2 "$WORK" record 2> "$SANDBOX/second"

    assert_eq "[WARN] $BIN is not on PATH, so its commands are not found by name; add it to PATH" "$(cat "$SANDBOX/first")"
    assert_eq "" "$(cat "$SANDBOX/second")"
}

test_a_new_default_bin_folder_needs_a_login() {
    local -A record=()

    __setup
    unset MP_BIN_DIR
    link_prepare yq "$WORK" record

    run_cmd link_bin yq "$APP/new" yq "$WORK" record

    assert_status 0
    assert_eq "[WARN] $HOME/.local/bin is new, so its commands are found only after you log out and in again" "$RUN_STDERR"
}

run_tests
