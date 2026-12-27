#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Creates files below $HOME with their folders: __files <path>...
__files() {
    local path

    for path in "$@"; do
        mkdir -p -- "$(dirname -- "$HOME/$path")"
        printf 'x\n' > "$HOME/$path"
    done
}

# Prints the paths of `paths` relative to $HOME, one per line.
__found() {
    if (( ${#paths[@]} > 0 )); then
        printf '%s\n' "${paths[@]#"$(realpath -- "$HOME")/"}"
    fi
}

# Checks that a value is refused and finds nothing: __assert_refused <value> <message>.
__assert_refused() {
    run_cmd purge_find app "$1" paths

    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [app] refusing to purge \"$1\": $2"
    assert_eq "" "$(__found)" "$1"
}

test_values_and_globs_are_found_once() {
    local -a paths

    use_lib core/purge.sh
    __files .config/JetBrains/Idea1/a ".config/JetBrains/Idea 2/a" .config/JetBrains/GoLand/a ".my app/a" .apprc

    purge_find app $'.config/JetBrains/Idea*\n.my app\n.apprc\n.absent\n.absent*\n.config/JetBrains/Idea1/' paths
    assert_eq ".config/JetBrains/Idea 2
.config/JetBrains/Idea1
.my app
.apprc" "$(__found)"

    purge_find app "" paths
    assert_eq "" "$(__found)"
}

test_only_found_paths_are_deleted() {
    local -a paths

    use_lib core/purge.sh
    __files .config/app1/a ".config/app 2/deep/a" .config/other/a
    purge_find app '.config/app*' paths
    __files .config/app3/a

    run_cmd purge_delete app paths

    assert_status 0
    assert_eq $'app3\nother' "$(ls -- "$HOME/.config")"

    # Already gone.
    run_cmd purge_delete app paths
    assert_status 0
    assert_eq "" "$RUN_STDERR"
}

test_unsafe_values_are_refused() {
    local -a paths

    use_lib core/purge.sh
    __files .config/app

    __assert_refused /etc "it must be relative to the home folder"
    __assert_refused / "it must be relative to the home folder"
    __assert_refused ../x "it must not contain . or .."
    __assert_refused .config/../.. "it must not contain . or .."
    __assert_refused .config/. "it must not contain . or .."
    __assert_refused . "it must not contain . or .."

    # The good values next to a bad one are still checked.
    run_cmd purge_find app $'.config/app\n\n/etc' paths
    assert_status 1
    assert_contains "$RUN_STDERR" 'refusing to purge "": it is empty'
    assert_contains "$RUN_STDERR" 'refusing to purge "/etc"'
}

test_a_glob_never_matches_the_folder_above() {
    local -a paths

    use_lib core/purge.sh
    __files .app

    if shopt -q globskipdots 2>/dev/null; then
        purge_find app '.*' paths
        assert_eq .app "$(__found)"
        shopt -u globskipdots
    fi

    run_cmd purge_find app '.*' paths
    assert_status 1
    assert_contains "$RUN_STDERR" 'refusing to purge ".*": it matches ..'
}

test_a_symlink_is_deleted_without_its_target() {
    local -a paths

    use_lib core/purge.sh
    __files .config/keep data/file
    ln -s ../data "$HOME/.config/app"
    ln -s /nowhere "$HOME/.config/dangling"

    # With the slash, rm would empty the folder behind the link.
    purge_find app $'.config/app/\n.config/dangling' paths
    purge_delete app paths 2>/dev/null

    assert_eq keep "$(ls -- "$HOME/.config")"
    assert_file "$HOME/data/file"
}

test_a_folder_outside_home_is_refused() {
    local -a paths

    use_lib core/purge.sh
    mkdir -p -- "$SANDBOX/outside/app" "$HOME/.config"
    ln -s "$SANDBOX/outside" "$HOME/.cache"
    __assert_refused .cache/app ".cache/app is outside the home folder"
    __assert_refused '.cache/*' ".cache/app is outside the home folder"

    # A folder with the same start is not inside.
    mkdir -p -- "$HOME-other/app"
    ln -s "$HOME-other" "$HOME/.near"
    __assert_refused .near/app ".near/app is outside the home folder"

    # The folder is replaced between finding and deleting.
    __files .local/app/file
    purge_find app .local/app paths
    rm -r -- "$HOME/.local"
    ln -s "$SANDBOX/outside" "$HOME/.local"
    run_cmd purge_delete app paths
    assert_status 1
    assert_contains "$RUN_STDERR" "refusing to delete $HOME/.local/app: .local/app is outside the home folder"
    assert_eq app "$(ls -- "$SANDBOX/outside")"

    paths=("$SANDBOX/outside/app")
    run_cmd purge_delete app paths
    assert_status 1
    assert_eq app "$(ls -- "$SANDBOX/outside")"
}

test_home_must_be_usable() {
    local -a paths
    local home

    use_lib core/purge.sh

    for home in "" / // relative "$SANDBOX/absent"; do
        HOME="$home" run_cmd purge_find app .config/app paths
        assert_status 1
        assert_contains "$RUN_STDERR" "[app] cannot purge: HOME must be an existing folder"
    done

    unset HOME
    run_cmd purge_find app .config/app paths
    assert_status 1
}

test_home_may_be_a_symlink_with_special_characters() {
    local -a paths
    local real="$SANDBOX/a [b] *c"

    use_lib core/purge.sh
    mkdir -p -- "$real/.config/app" "$SANDBOX/a b c/.config/app"
    ln -s "$real" "$SANDBOX/link"
    HOME="$SANDBOX/link"

    purge_find app '.config/a*' paths
    assert_eq "$real/.config/app" "${paths[*]}"
    purge_delete app paths 2>/dev/null
    assert_no_file "$real/.config/app"
    assert_eq app "$(ls -- "$SANDBOX/a b c/.config")"
}

test_a_path_that_cannot_be_deleted_is_an_error() {
    local -a paths

    use_lib core/purge.sh
    __files .config/locked/file .config/zebra/file
    purge_find app $'.config/locked\n.config/zebra' paths
    chmod 500 -- "$HOME/.config/locked"

    run_cmd purge_delete app paths
    chmod 700 -- "$HOME/.config/locked"

    assert_status 1
    assert_contains "$RUN_STDERR" "[app] cannot delete $HOME/.config/locked"
    assert_no_file "$HOME/.config/zebra"
}

test_options_and_folder_of_the_caller_stay() {
    local -a paths
    local before

    use_lib core/purge.sh
    __files .config/app
    set -f
    shopt -s dotglob
    before="$PWD $(shopt -p; set +o)"

    purge_find app '.config/*' paths

    assert_eq "$before" "$PWD $(shopt -p; set +o)"
    set +f
    assert_eq .config/app "$(__found)"
}

run_tests
