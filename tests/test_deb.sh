#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Loads the strategies with fresh package lists and an empty `record`. `config` has a downloaded app.deb with the
# package app, release 2.0. dpkg finds every package installed.
# shellcheck disable=SC2034 # read through namerefs
__setup() {
    use_lib dispatch/strategy.sh
    FILE="$SANDBOX/app.deb"
    LISTS="$SANDBOX/root/var/lib/apt/lists/partial"
    record=()
    config=([SOURCE]=github [STRATEGY]=deb [DEB_PACKAGE]=app [VERSION]=2.0 [DOWNLOAD_FILE]="$FILE")
    mkdir -p -- "$LISTS" "$MP_STATE_DIR/registry"
    build_deb app "$FILE"
    mock_reply apt-fast 0
    mock_reply apt-get 0
    mock_reply dpkg-query 0 --stdout $'installed\t1:2.0-1\n'
}

# Records a module of this strategy: __record <id> <package>...
__record() {
    local id="$1"
    shift

    printf '%s\n' VERSION=1.0 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=github STRATEGY=deb "${@/#/PACKAGE=}" \
        > "$MP_STATE_DIR/registry/$id.conf"
}

# Prints the calls of apt-get with sudo.
__apt_calls() {
    grep '^sudo' "$MOCK_LOG" || true
}

test_install_and_upgrade_are_the_same() {
    local action
    local -A record
    local -A config

    __setup

    for action in strategy_install strategy_upgrade; do
        : > "$MOCK_LOG"
        # An upgrade starts with a copy of the old entry.
        record=([VERSION]=1.0 [PACKAGE]=app)
        "$action" app config "$SANDBOX" record

        # Not with apt-fast, and without --reinstall (D127).
        assert_eq "sudo apt-get install -y -o DPkg::Lock::Timeout=120 --allow-downgrades -- $FILE" "$(__apt_calls)"
        assert_eq "2.0 app" "${record[VERSION]} ${record[PACKAGE]}"
    done
}

test_old_package_lists_are_updated_first() {
    local -A record
    local -A config

    __setup
    touch -d "8 days ago" -- "$LISTS"
    strategy_upgrade app config "$SANDBOX" record

    assert_eq "sudo apt-get update
sudo apt-get install" "$(__apt_calls | cut -d' ' -f1-3)"
}

# shellcheck disable=SC2034 # read through namerefs
test_errors_before_anything_is_installed() {
    local -A record
    local -A config

    __setup
    config[DEB_PACKAGE]=other
    run_cmd strategy_install app config "$SANDBOX" record
    assert_status 1
    assert_eq "[ERR ] [app] app.deb holds the package app, not DEB_PACKAGE=other" "$RUN_STDERR"

    config[DEB_PACKAGE]=app
    printf 'text\n' > "$FILE"
    run_cmd strategy_install app config "$SANDBOX" record
    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [app] app.deb is not a Debian package"

    printf 'BOGUS=1\n' > "$MP_STATE_DIR/registry/app.conf"
    run_cmd strategy_install app config "$SANDBOX" record
    assert_status 1
    assert_contains "$RUN_STDERR" "app.conf"

    assert_eq "" "$(__apt_calls)"
    assert_eq 0 "${#record[@]}"
}

# shellcheck disable=SC2034 # read through namerefs
test_a_failure_of_apt() {
    local -A record
    local -A config

    __setup
    mock_reply apt-get 100
    run_cmd strategy_install app config "$SANDBOX" record
    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [app] apt-get install failed: $FILE"
    assert_eq 0 "${#record[@]}"

    # The package stays, so there is nothing to undo.
    : > "$MOCK_LOG"
    local -A MODULE_STRATEGY=([app]=deb)
    run_cmd strategy_undo app "$SANDBOX"
    assert_status 0
    assert_mock_log ""
}

test_an_earlier_package_stays_in_the_record_while_installed() {
    local -A record
    local -A config

    __setup
    __record app old-app gone
    mock_reply dpkg-query 1 --args "* gone"

    strategy_upgrade app config "$SANDBOX" record

    assert_eq $'app\nold-app' "${record[PACKAGE]}"
}

# shellcheck disable=SC2034 # read through a nameref
test_a_package_on_hold_is_refused() {
    local -A record
    local -A config

    __setup
    run_cmd strategy_check_install app config
    assert_status 0

    # Also at the newest version, which nobody knows before the download (D128).
    mock_hold app
    run_cmd strategy_check_install app config
    assert_status 1
    assert_eq "[ERR ] [app] package app is on hold, so APT would not install it; end the hold with: sudo apt-mark unhold app" \
        "$RUN_STDERR"
}

# Packs a file or folder of the sandbox into app.zip, the download: __zip <path>...
__zip() {
    config[DOWNLOAD_FILE]="$SANDBOX/app.zip"
    rm -f -- "$SANDBOX/app.zip"
    (cd -- "$SANDBOX" && zip -qry app.zip -- "$@")
}

test_a_deb_in_a_zip() {
    local -A record
    local -A config

    __setup
    printf 'sum\n' > "$SANDBOX/app.deb.sha256sum"
    mkdir -- "$SANDBOX/sub" "$SANDBOX/work"
    cp -- "$FILE" "$SANDBOX/sub/app.deb"

    __zip app.deb app.deb.sha256sum
    strategy_install app config "$SANDBOX/work" record
    assert_contains "$(__apt_calls)" " -- $SANDBOX/work/.deb/app.deb"
    assert_eq "2.0 app" "${record[VERSION]} ${record[PACKAGE]}"

    # What an earlier step unpacked is gone.
    : > "$MOCK_LOG"
    __zip sub
    strategy_upgrade app config "$SANDBOX/work" record
    assert_contains "$(__apt_calls)" " -- $SANDBOX/work/.deb/sub/app.deb"
}

test_a_zip_without_exactly_one_deb() {
    local -A record
    local -A config

    __setup
    mkdir -- "$SANDBOX/sub" "$SANDBOX/work"
    cp -- "$FILE" "$SANDBOX/sub/b.deb"
    printf 'x\n' > "$SANDBOX/readme"
    ln -s -- "$FILE" "$SANDBOX/link.deb"

    __zip app.deb sub
    run_cmd strategy_install app config "$SANDBOX/work" record
    assert_status 1
    assert_eq "[ERR ] [app] app.zip must hold exactly one .deb file, but has app.deb, sub/b.deb" "$RUN_STDERR"

    __zip readme link.deb
    run_cmd strategy_install app config "$SANDBOX/work" record
    assert_status 1
    assert_eq "[ERR ] [app] app.zip must hold exactly one .deb file, but has none" "$RUN_STDERR"

    printf 'text\n' > "$SANDBOX/app.zip"
    run_cmd strategy_install app config "$SANDBOX/work" record
    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [app] cannot extract app.zip"

    config[DEB_PACKAGE]=other
    __zip app.deb
    run_cmd strategy_install app config "$SANDBOX/work" record
    assert_status 1
    assert_eq "[ERR ] [app] app.deb holds the package app, not DEB_PACKAGE=other" "$RUN_STDERR"

    assert_eq "" "$(__apt_calls)"
    assert_eq 0 "${#record[@]}"
}

test_the_file_name_must_end_in_deb_or_zip() {
    use_lib dispatch/strategy.sh

    run_cmd strategy_check_file app deb app_1.0_amd64.deb
    assert_status 0
    run_cmd strategy_check_file app deb app_1.0_amd64.zip
    assert_status 0
    run_cmd strategy_check_file app archive app.tar.gz
    assert_status 0
    run_cmd strategy_check_file app deb app.tar.gz
    assert_status 1
    assert_eq "[ERR ] [app] app.tar.gz is not a .deb or .zip file, so STRATEGY=deb cannot install it" "$RUN_STDERR"

    mock_missing unzip
    run_cmd strategy_check_file app deb app_1.0_amd64.zip
    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [app] unzip is not installed"
}

# shellcheck disable=SC2034 # read through a nameref
test_the_installed_version_of_a_release() {
    local -A entry=([PACKAGE]=$'app\nold-app')
    local installed
    local want

    use_lib strategy/deb.sh

    # The version of dpkg, and whether it is release 2.0.
    while read -r installed want; do
        mock_reply dpkg-query 0 --stdout $'installed\t'"$installed"$'\n'
        run_cmd deb_has_version entry 2.0
        assert_eq "$want" "$RUN_STATUS" "$installed"
    done <<< "2.0 0
2.0-1 0
1:2.0 0
1:2.0-1~ubuntu 0
1.9 1
2.0.1 1
2.0~rc1-1 1
12.0 1"

    assert_not_contains "$(cat -- "$MOCK_LOG")" old-app
    mock_reply dpkg-query 1
    run_cmd deb_has_version entry 2.0
    assert_status 1
}

# shellcheck disable=SC2034 # read through namerefs
test_detect_version_and_remove() {
    local -A record
    local -A config
    local -A entry
    local -A rows
    local -a ids=(app)
    local version

    __setup
    __record app shared app-data
    __record other shared
    registry_load app entry

    run_cmd strategy_detect app entry
    assert_status 0

    # That of the release, not that of dpkg.
    strategy_version entry version
    assert_eq 1.0 "$version"

    mock_reply apt-get 0 --args "-s remove *" --stdout $'Remv app-data [1]\n'
    strategy_remove_plan ids rows --purge
    assert_contains "${rows[app]}" $'keep package\tshared (used by other)'
    assert_contains "${rows[app]}" $'package\tapp-data'

    : > "$MOCK_LOG"
    strategy_remove app entry --purge
    assert_eq "sudo apt-get purge -y -o DPkg::Lock::Timeout=120 -- app-data" "$(__apt_calls)"

    mock_reply dpkg-query 1
    run_cmd strategy_detect app entry
    assert_status 1
}

run_tests
