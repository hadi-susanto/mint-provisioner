#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# shellcheck disable=SC2034 # read through namerefs
test_package_is_detected_by_its_packages() {
    local -A registry=([STRATEGY]=package [PACKAGE]=htop)

    use_lib dispatch/strategy.sh
    mock_reply dpkg-query 0 --stdout $'installed\t1\n'
    run_cmd strategy_detect htop registry
    assert_status 0

    mock_reply dpkg-query 1
    run_cmd strategy_detect htop registry
    assert_status 1
    assert_eq "" "$RUN_STDERR"
}

# shellcheck disable=SC2034 # read through namerefs
test_a_strategy_that_does_not_exist_yet_is_an_error() {
    local strategy
    local -A registry

    use_lib dispatch/strategy.sh

    for strategy in package deb archive binary; do
        run_cmd strategy_check htop "$strategy"
        assert_status 0
        assert_eq "" "$RUN_STDERR"
    done

    for strategy in pipx git; do
        registry=([STRATEGY]="$strategy")

        run_cmd strategy_check htop "$strategy"
        assert_status 1
        assert_eq "[ERR ] [htop] strategy $strategy is not supported yet" "$RUN_STDERR"

        run_cmd strategy_detect htop registry
        assert_status 2
        assert_eq "[ERR ] [htop] strategy $strategy is not supported yet" "$RUN_STDERR"
    done
}

# shellcheck disable=SC2034 # values is read through a nameref
test_version_is_live_for_packages_and_recorded_for_the_rest() {
    local version
    local -A values=([STRATEGY]=package [PACKAGE]=htop [VERSION]=1)

    use_lib dispatch/strategy.sh
    mock_reply dpkg-query 0 --stdout $'installed\t2\n'

    strategy_version values version
    assert_eq 2 "$version"

    values[STRATEGY]=archive
    strategy_version values version
    assert_eq 1 "$version"
}

# shellcheck disable=SC2034,SC2329 # read through namerefs; the functions are called by the library
test_install_and_undo_reach_the_strategy_of_the_module() {
    local -A config=([STRATEGY]=package)
    local -A record=()

    use_lib dispatch/strategy.sh
    package_install() { printf 'install %s %s %s %s\n' "$1" "$2" "$3" "$4"; }
    package_undo() { printf 'undo %s %s\n' "$1" "$2"; return 1; }
    local -A MODULE_STRATEGY=([htop]=package)

    run_cmd strategy_install htop config /work record
    assert_status 0
    assert_eq "install htop config /work record" "$RUN_STDOUT"

    run_cmd strategy_undo htop /work
    assert_status 1
    assert_eq "undo htop /work" "$RUN_STDOUT"
}

# shellcheck disable=SC2034 # read through namerefs
test_install_and_undo_of_a_strategy_that_does_not_exist_yet() {
    local -A config=([STRATEGY]=pipx)
    local -A record=()

    use_lib dispatch/strategy.sh
    local -A MODULE_STRATEGY=([maven]=pipx)

    run_cmd strategy_install maven config /work record
    assert_status 1
    assert_eq "[ERR ] [maven] strategy pipx is not supported yet" "$RUN_STDERR"

    run_cmd strategy_undo maven /work
    assert_status 0
    assert_eq "" "$RUN_STDERR"
    assert_mock_log ""
}

# shellcheck disable=SC2034,SC2329 # read through namerefs; the functions are called by the library
test_an_upgrade_is_an_install_except_for_packages() {
    local -A config=([STRATEGY]=package)
    local -A record=()

    use_lib dispatch/strategy.sh
    package_upgrade() { printf 'upgrade %s %s %s %s\n' "$1" "$2" "$3" "$4"; }
    deb_install() { printf 'install %s %s %s %s\n' "$1" "$2" "$3" "$4"; }

    run_cmd strategy_upgrade htop config /work record
    assert_status 0
    assert_eq "upgrade htop config /work record" "$RUN_STDOUT"

    config[STRATEGY]=deb
    run_cmd strategy_upgrade htop config /work record
    assert_status 0
    assert_eq "install htop config /work record" "$RUN_STDOUT"

    config[STRATEGY]=pipx
    run_cmd strategy_upgrade htop config /work record
    assert_status 1
    assert_eq "[ERR ] [htop] strategy pipx is not supported yet" "$RUN_STDERR"
}

test_which_strategies_record_the_version() {
    use_lib dispatch/strategy.sh
    run_cmd strategy_records_version package
    assert_status 1
    run_cmd strategy_records_version deb
    assert_status 0
}

# Records a module with a strategy: __record <id> <strategy>.
__record() {
    mkdir -p -- "$MP_STATE_DIR/registry"
    printf '%s\n' INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=native "STRATEGY=$2" PACKAGE=x \
        > "$MP_STATE_DIR/registry/$1.conf"
}

# shellcheck disable=SC2034,SC2154,SC2329 # read through namerefs; the library calls the functions, with its own locals
test_remove_uses_the_recorded_strategy() {
    local -A rows
    local -A entry=([STRATEGY]=package)
    local -a ids=(htop gone)

    use_lib dispatch/strategy.sh
    package_remove() { printf 'remove %s %s %s\n' "$1" "$2" "${3:-}"; }
    package_remove_plan() { printf 'plan %s %s %s\n' "${plan_packages[*]}" "$2" "${3:-}"; }

    # The catalog has another strategy by now, or no such module.
    local -A MODULE_STRATEGY=([htop]=archive)
    __record htop package
    __record gone package
    mock_reply dpkg-query 0 --stdout $'install\n'

    run_cmd strategy_remove htop entry --purge
    assert_status 0
    assert_eq "remove htop entry --purge" "$RUN_STDOUT"

    run_cmd strategy_remove_plan ids rows --purge
    assert_status 0
    assert_eq "plan htop gone rows --purge" "$RUN_STDOUT"
}

# shellcheck disable=SC2034 # read through namerefs
test_remove_of_a_strategy_that_does_not_exist_yet() {
    local strategy
    local -A rows
    local -A entry
    local -a ids=(app)

    use_lib dispatch/strategy.sh

    for strategy in pipx git; do
        entry=([STRATEGY]="$strategy")
        __record app "$strategy"

        run_cmd strategy_remove app entry
        assert_status 1
        assert_eq "[ERR ] [app] strategy $strategy is not supported yet" "$RUN_STDERR"

        run_cmd strategy_remove_plan ids rows
        assert_status 1
        assert_eq "[ERR ] [app] strategy $strategy is not supported yet" "$RUN_STDERR"
        assert_eq unset "${rows[app]-unset}"
    done
}

# Adds an install folder, a link, a menu entry and the file of a hook to a registry entry, and creates them: __record_files <id>.
__record_files() {
    MENU="$HOME/.local/share/applications"
    mkdir -p -- "$MP_INSTALL_DIR/$1" "$MP_BIN_DIR" "$MENU"
    ln -s -- "$MP_INSTALL_DIR/$1/run" "$MP_BIN_DIR/$1"
    printf 'x\n' | tee "$HOME/$1.pref" > "$MENU/mp-$1.desktop"
    printf '%s\n' "INSTALL_PATH=$MP_INSTALL_DIR/$1" "LINK=$MP_BIN_DIR/$1" "DESKTOP=$MENU/mp-$1.desktop" "FILE=$HOME/$1.pref" \
        >> "$MP_STATE_DIR/registry/$1.conf"
}

# shellcheck disable=SC2034,SC2154,SC2329 # read through namerefs; the library calls the functions
test_recorded_files_are_removed_for_every_strategy() {
    local strategy
    local remove_status
    local -A rows
    local -A entry
    local -a ids=(app)

    use_lib dispatch/strategy.sh
    package_remove() { return "$remove_status"; }
    package_remove_plan() {
        local -n rows_ref="$2"

        rows_ref[app]+=$'package\tx\n'
    }

    mock_reply dpkg-query 0 --stdout $'install\n'

    for strategy in package deb archive binary; do
        __record app "$strategy"
        __record_files app
        registry_load app entry
        strategy_remove_plan ids rows
        assert_contains "${rows[app]}" \
            $'link\t'"$MP_BIN_DIR/app"$'\nmenu entry\t'"$MENU/mp-app.desktop"$'\nfile\t'"$HOME/app.pref"$'\nfolder\t'"$MP_INSTALL_DIR/app"$'\n' \
            "$strategy"
        assert_not_contains "${rows[app]}" running

        # They stay when the strategy fails.
        if [[ "$strategy" == @(package|deb) ]]; then
            assert_contains "${rows[app]}" $'package\tx\nlink' "$strategy"
            remove_status=1
            run_cmd strategy_remove app entry
            assert_status 1
            assert_eq "$MP_INSTALL_DIR/app/run" "$(readlink -- "$MP_BIN_DIR/app")"
            assert_file "$MENU/mp-app.desktop"
            assert_file "$HOME/app.pref"
        fi

        remove_status=0
        strategy_remove app entry
        assert_eq "" "$(ls -A -- "$MP_INSTALL_DIR")$(ls -A -- "$MP_BIN_DIR")$(ls -A -- "$MENU")" "$strategy"
        assert_no_file "$HOME/app.pref"
        strategy_remove app entry
    done
}

# shellcheck disable=SC2034 # read through namerefs
test_a_damaged_menu_entry_is_refused_before_the_confirmation() {
    local -A rows
    local -a ids=(app)

    use_lib dispatch/strategy.sh
    __record app archive
    printf 'DESKTOP=%s\n' "$HOME/.local/share/applications/firefox.desktop" >> "$MP_STATE_DIR/registry/app.conf"

    run_cmd strategy_remove_plan ids rows
    assert_status 1
    assert_contains "$RUN_STDERR" "[app] the recorded DESKTOP is not a menu entry of this module"
}

# shellcheck disable=SC2329 # called by the library
test_a_commit_that_fails_is_only_a_warning() {
    use_lib dispatch/strategy.sh

    # Nothing was kept, as for a package.
    run_cmd strategy_commit app "$SANDBOX"
    assert_status 0
    assert_eq "" "$RUN_STDERR"

    link_commit() { return 1; }
    desktop_commit() { printf 'desktop %s %s\n' "$1" "$2"; }
    tree_commit() { printf 'tree %s %s\n' "$1" "$2"; }
    run_cmd strategy_commit app /work
    assert_status 0
    assert_eq $'desktop app /work\ntree app /work' "$RUN_STDOUT"
    assert_eq "[WARN] [app] is installed, but not everything of its old version could be deleted" "$RUN_STDERR"
}

# shellcheck disable=SC2034 # read through namerefs
test_the_plan_reports_every_broken_entry() {
    local -A rows
    local -a ids=(one two)

    use_lib dispatch/strategy.sh
    __record one package
    __record two package
    printf 'BOGUS=1\n' | tee -a "$MP_STATE_DIR/registry/one.conf" >> "$MP_STATE_DIR/registry/two.conf"

    run_cmd strategy_remove_plan ids rows

    assert_status 1
    assert_contains "$RUN_STDERR" "one.conf"
    assert_contains "$RUN_STDERR" "two.conf"
    assert_mock_log ""
}

# shellcheck disable=SC2034 # read through a nameref
test_a_changed_strategy_is_refused() {
    local -A entry=([STRATEGY]=package)

    use_lib dispatch/strategy.sh
    local -A MODULE_STRATEGY=([app]=package)

    run_cmd strategy_check_change app entry
    assert_status 0
    assert_eq "" "$RUN_STDERR"

    MODULE_STRATEGY[app]=deb
    run_cmd strategy_check_change app entry
    assert_status 1
    assert_eq "[ERR ] [app] was installed with strategy package, but the catalog now uses deb; run 'mp remove app', then 'mp install app'" \
        "$RUN_STDERR"
}

test_which_strategies_need_sudo() {
    local strategy

    use_lib dispatch/strategy.sh

    for strategy in package deb; do
        run_cmd strategy_needs_sudo "$strategy"
        assert_status 0
    done

    for strategy in archive binary pipx git; do
        run_cmd strategy_needs_sudo "$strategy"
        assert_status 1
    done
}

# shellcheck disable=SC2034,SC2329 # read through namerefs; the functions are called by the library
test_packages_are_held_by_apt() {
    local strategy
    local -A entry

    use_lib dispatch/strategy.sh
    package_held() { return 1; }
    package_hold() { printf 'hold %s %s\n' "$1" "$2"; }
    package_unhold() { printf 'unhold %s %s\n' "$1" "$2"; }

    for strategy in package deb; do
        entry=([STRATEGY]="$strategy" [HOLD]=1)

        # HOLD does not count for packages (D118).
        run_cmd strategy_held entry
        assert_status 1
        run_cmd strategy_check_held app entry
        assert_status 0

        run_cmd strategy_hold app entry
        assert_eq "hold app entry" "$RUN_STDOUT"
        run_cmd strategy_unhold app entry
        assert_eq "unhold app entry" "$RUN_STDOUT"
    done
}

# shellcheck disable=SC2034 # read through namerefs
test_other_strategies_are_held_by_the_registry() {
    local strategy
    local -A entry

    use_lib dispatch/strategy.sh

    for strategy in archive binary pipx git; do
        __record app "$strategy"
        printf '{"NAME":"x y"}\n' > "$MP_STATE_DIR/registry/app.answers.json"
        registry_load app entry
        run_cmd strategy_held entry
        assert_status 1

        strategy_hold app entry
        registry_load app entry
        assert_eq "1 x $strategy" "${entry[HOLD]} ${entry[PACKAGE]} ${entry[STRATEGY]}"
        run_cmd strategy_check_held app entry
        assert_status 1
        assert_eq "[ERR ] [app] is on hold, so it is not changed; end the hold with: mp unhold app" "$RUN_STDERR"

        strategy_unhold app entry
        registry_load app entry
        assert_eq unset "${entry[HOLD]-unset}"
        assert_eq '{"NAME":"x y"}' "$(jq -c . "$MP_STATE_DIR/registry/app.answers.json")"
    done

    assert_mock_log ""
}

# shellcheck disable=SC2034,SC2329 # read through namerefs; the library calls the function
test_the_files_of_hooks_are_recorded_and_undone_for_every_strategy() {
    local strategy
    local work="$SANDBOX/work"
    local -A config
    local -A record
    local -A MODULE_STRATEGY

    use_lib dispatch/strategy.sh
    package_undo() { return 0; }

    for strategy in package deb archive binary; do
        mkdir -p -- "$work" "$SANDBOX/app"
        config=([STRATEGY]="$strategy")
        record=([INSTALL_PATH]="$SANDBOX/app")
        MODULE_STRATEGY=([app]="$strategy")
        files_note app "$work" "$HOME/file"
        printf 'x\n' > "$HOME/file"

        strategy_finish app config "$work" record
        assert_eq "$HOME/file" "${record[FILE]}" "$strategy"
        strategy_undo app "$work"
        assert_no_file "$HOME/file"
        rm -r -- "$work"
    done
}

run_tests
