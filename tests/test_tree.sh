#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# OPT is the install folder, WORK the work directory of the module yq.
__setup() {
    use_lib integrate/tree.sh
    OPT="$MP_INSTALL_DIR"
    WORK="$SANDBOX/work"
    mkdir -p -- "$WORK" "$MP_STATE_DIR/registry"
}

# Records yq in a folder: __record <install path>.
__record() {
    printf '%s\n' VERSION=1 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=github STRATEGY=binary "INSTALL_PATH=$1" \
        > "$MP_STATE_DIR/registry/yq.conf"
}

# Writes a version into a folder: __version <folder> <text>.
__version() {
    mkdir -p -- "$1"
    printf '%s\n' "$2" > "$1/yq"
}

# Installs and records version 1.
__install_old() {
    __version "$OPT/yq" 1
    __record "$OPT/yq"
}

# Stages version 2. Fills `stage_path` of the caller.
__stage_new() {
    tree_stage yq "$WORK" stage_path
    __version "$stage_path" 2
}

# Prints what is in the install folder, as <name>=<version>, comma-separated.
__tree() {
    local dir

    for dir in "$OPT"/{,.}yq*; do
        if [[ -e "$dir" ]]; then
            printf '%s=%s\n' "${dir##*/}" "$(cat -- "$dir/yq" 2>/dev/null)"
        fi
    done | paste -sd,
}

test_a_new_folder() {
    local stage_path=""
    local -A record=()

    __setup
    tree_check yq
    __stage_new
    assert_eq "$OPT/.yq.new" "$stage_path"
    tree_place yq "$WORK" record

    assert_eq "yq=2" "$(__tree)"
    assert_eq "$OPT/yq" "${record[INSTALL_PATH]}"

    tree_undo yq "$WORK"
    assert_eq "" "$(__tree)"
}

test_a_replaced_folder_is_kept_until_the_commit() {
    local stage_path=""
    local -A record=()

    __setup
    __install_old
    __stage_new
    assert_eq "yq=1,.yq.new=2" "$(__tree)"
    tree_place yq "$WORK" record
    assert_eq "yq=2,.yq.old=1" "$(__tree)"

    tree_commit yq "$WORK"
    assert_eq "yq=2" "$(__tree)"
}

# An interrupted undo is started again by the EXIT trap, so every step has to work from every state.
test_undo_from_every_step_of_tree_place() {
    local stage_path=""
    local -A record=()
    local step

    __setup

    for step in staged noted renamed placed undoing; do
        rm -rf -- "$OPT" "$WORK"
        __install_old
        __stage_new

        case "$step" in
            noted) : > "$WORK/.tree/placed" ;;
            renamed)
                : > "$WORK/.tree/placed"
                mv -- "$OPT/yq" "$OPT/.yq.old"
                ;;
            placed) tree_place yq "$WORK" record ;;
            undoing)
                tree_place yq "$WORK" record
                mv -- "$OPT/yq" "$OPT/.yq.new"
                ;;
        esac

        tree_undo yq "$WORK"
        assert_eq "yq=1" "$(__tree)" "$step"
        tree_undo yq "$WORK"
        assert_eq "yq=1" "$(__tree)" "$step, twice"
    done
}

# Such as a failed download after a run that ended before its commit.
test_undo_and_commit_leave_the_old_version_of_another_run() {
    __setup
    __install_old
    __version "$OPT/.yq.old" 0

    tree_undo yq "$WORK"
    tree_commit yq "$WORK"

    assert_eq "yq=1,.yq.old=0" "$(__tree)"
}

test_what_a_crash_left_is_repaired() {
    local stage_path=""

    __setup
    __record "$OPT/yq"
    __version "$OPT/.yq.old" 1
    __version "$OPT/.yq.new" 9

    run_cmd tree_stage yq "$WORK" stage_path
    assert_status 0
    assert_contains "$RUN_STDERR" "[WARN] [yq] an earlier run was interrupted; its old version is put back"
    assert_eq "yq=1,.yq.new=" "$(__tree)"

    __version "$OPT/.yq.old" 0
    tree_stage yq "$WORK" stage_path
    assert_eq "yq=1,.yq.new=" "$(__tree)"
}

test_a_folder_of_the_user_is_never_replaced() {
    local stage_path=""
    local -A record=()
    local expected

    __setup
    expected="[ERR ] [yq] $OPT/yq exists already, but mp did not record it; delete it when you do not need it, then try again"
    __version "$OPT/yq" mine

    run_cmd tree_check yq
    assert_status 1
    assert_eq "$expected" "$RUN_STDERR"

    # Created during the confirmation.
    __stage_new
    run_cmd tree_place yq "$WORK" record
    assert_status 1
    assert_eq "$expected" "$RUN_STDERR"
    tree_undo yq "$WORK"
    assert_eq "yq=mine" "$(__tree)"

    # A link to nothing counts too.
    rm -r -- "$OPT/yq"
    ln -s /nowhere "$OPT/yq"
    run_cmd tree_check yq
    assert_status 1
}

test_a_module_stays_in_its_recorded_folder() {
    local stage_path=""
    local -A record=()

    __setup
    __install_old
    run_cmd tree_check yq
    assert_status 0
    assert_eq "" "$RUN_STDERR"

    export MP_INSTALL_DIR="$SANDBOX/other"
    run_cmd tree_check yq
    assert_status 0
    assert_eq "[WARN] [yq] stays in $OPT, although the install folder is $SANDBOX/other now; to move it, run 'mp remove yq', then 'mp install yq'" \
        "$RUN_STDERR"

    __stage_new
    tree_place yq "$WORK" record
    tree_commit yq "$WORK"
    assert_eq "$OPT/yq" "${record[INSTALL_PATH]}"
    assert_eq "yq=2" "$(__tree)"
    assert_no_file "$SANDBOX/other"
}

test_removal() {
    local path

    __setup
    __install_old
    __version "$OPT/.yq.old" 0
    __version "$OPT/.yq.new" 2

    for path in "$OPT" "$OPT/yq/../yq" yq /yq/ ""; do
        run_cmd tree_remove yq "$path"
        assert_status 1
        assert_contains "$RUN_STDERR" "is not a folder of this module"
    done

    assert_eq "yq=1,.yq.new=2,.yq.old=0" "$(__tree)"
    tree_remove yq "$OPT/yq"
    assert_eq "" "$(__tree)"
    tree_remove yq "$OPT/yq"
}

test_a_folder_that_cannot_be_written_is_an_error() {
    local stage_path=""

    __setup
    printf 'file\n' > "$OPT"

    run_cmd tree_stage yq "$WORK" stage_path

    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [yq] cannot create $OPT"
}

# Starts a program in the install folder of yq: __start_program. Fills `program_pid` of the caller. It ends with the test.
__start_program() {
    cp -- "$(command -v sleep)" "$OPT/yq/tool"
    "$OPT/yq/tool" 60 &
    program_pid=$!

    # Bash has forked, but maybe not started the program yet.
    until [[ "$(readlink "/proc/$program_pid/exe")" == */yq/tool ]]; do
        sleep 0.01
    done
}

test_a_running_program_is_found() {
    local program_pid
    local -a running=(stale)

    __setup
    __install_old
    tree_find_running "$OPT/yq" running
    assert_eq 0 "${#running[@]}"
    tree_check_running yq

    __start_program
    tree_find_running "$OPT/yq" running
    assert_eq "tool ($program_pid)" "${running[*]}"
    run_cmd tree_check_running yq
    assert_status 1
    assert_eq "[ERR ] [yq] is running, so its files cannot be replaced; close it, then try again: tool ($program_pid)" \
        "$RUN_STDERR"

    # /proc shows the real path, and another folder may start with the same name.
    ln -s -- "$OPT" "$SANDBOX/link"
    tree_find_running "$SANDBOX/link/yq" running
    assert_eq "tool ($program_pid)" "${running[*]}"
    mkdir -- "$OPT/y"
    tree_find_running "$OPT/y" running
    assert_eq 0 "${#running[@]}"
    kill "$program_pid"
}

test_what_does_not_count_as_running() {
    local -a running=()
    local shell_pid

    __setup
    tree_check_running yq
    tree_find_running "$OPT/yq" running
    assert_eq 0 "${#running[@]}"

    # A shell with its working directory in the folder.
    __install_old
    (cd -- "$OPT/yq" && exec sleep 60) &
    shell_pid=$!
    until [[ "$(readlink "/proc/$shell_pid/cwd")" == */yq ]]; do
        sleep 0.01
    done
    tree_check_running yq
    kill "$shell_pid"
}

run_tests
