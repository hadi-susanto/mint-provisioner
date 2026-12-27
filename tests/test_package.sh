#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# shellcheck disable=SC2034 # read through namerefs
test_every_recorded_package_must_be_installed() {
    local -A values=([PACKAGE]=$'code\ncode-data')

    use_lib strategy/package.sh
    mock_reply dpkg-query 0 --stdout $'installed\t1\n'

    run_cmd package_detect vscode values
    assert_status 0

    mock_reply dpkg-query 1 --args "* code-data"
    run_cmd package_detect vscode values
    assert_status 1
    assert_eq "" "$RUN_STDERR"
}

# shellcheck disable=SC2034 # read through namerefs
test_detection_errors() {
    local -A values=([PACKAGE]=code)

    use_lib strategy/package.sh
    mock_reply dpkg-query 2

    run_cmd package_detect vscode values
    assert_status 2
    assert_contains "$RUN_STDERR" "dpkg-query failed"

    values=()
    run_cmd package_detect vscode values
    assert_status 2
    assert_eq "[ERR ] [vscode] the registry entry has no PACKAGE" "$RUN_STDERR"
}

# shellcheck disable=SC2034 # read through namerefs
test_version_is_that_of_the_first_package() {
    local -A values=([PACKAGE]=$'code\ncode-data')
    local version

    use_lib strategy/package.sh
    mock_reply dpkg-query 0 --stdout $'installed\t2.0\n' --args "* code-data"
    mock_reply dpkg-query 0 --stdout $'installed\t1.0\n' --args "* code"

    package_version values version

    assert_eq 1.0 "$version"

    values=()
    run_cmd package_version values version
    assert_status 1
    assert_eq "" "$version"
}

# Loads the library with an empty `record`, and makes every command succeed: every package is installed, version 2.0.
# shellcheck disable=SC2034 # read through namerefs
__setup() {
    use_lib strategy/package.sh
    ROOT="$SANDBOX/root"
    WORK="$SANDBOX/work"
    record=()
    mock_missing apt-fast
    mkdir -p -- "$WORK" "$ROOT/var/lib/apt/lists/partial"
    mock_reply apt-get 0
    mock_reply dpkg 0 --stdout $'amd64\n'
    mock_reply dpkg-query 0 --stdout $'installed\t2.0\n'
    mock_reply curl 0 --stdout "armored key"
    mock_reply gpg 0 --args "*--dearmor*" --stdout "binary key"
    mock_reply gpg 0 --args "*--show-keys*" --stdout $'pub:-:\nfpr:::::::::'"$__FINGERPRINT"$':\n'
}

# Fills `config` for a repository of its own, whose package list APT has downloaded: __repository <package>.
# shellcheck disable=SC2034 # read through namerefs
__repository() {
    config=([SOURCE]=apt [STRATEGY]=package [PACKAGE]="$1" [REPO_KEY_URL]=https://example.com/key
        [REPO_URL]=https://example.com/repo [REPO_SUITE]=stable [REPO_COMPONENT]=main)
    mock_reply apt-get 0 --args "indextargets --format *" --stdout $'https://example.com/repo|stable|main|x:1\n'
}

# Records the module chrome: __record <package> [line]...
__record() {
    mkdir -p -- "$MP_STATE_DIR/registry"
    printf '%s\n' INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=apt STRATEGY=package VERSION=1.0 "PACKAGE=$1" "${@:2}" \
        > "$MP_STATE_DIR/registry/chrome.conf"
}

# Prints the APT and dpkg calls that change something or decide the order, without sudo.
__apt_calls() {
    grep -E '^apt-get (update|install|indextargets --format)' "$MOCK_LOG" | cut -d' ' -f1-2
}

readonly __FINGERPRINT=D89C66D0E31FEA2874EBD20561922AB60068FCD6
readonly __CHROME_SOURCE=/etc/apt/sources.list.d/mp-chrome.sources
readonly __CHROME_KEY=/etc/apt/keyrings/mp-chrome.gpg

test_native_packages_are_installed_and_recorded() {
    local -A record
    local -A config=([SOURCE]=native [PACKAGE]=$'htop\nhtop-data')

    __setup
    mock_reply dpkg-query 0 --stdout $'installed\t3.1\n' --args "* htop-data"
    package_install htop config "$WORK" record

    assert_eq apt-get\ install "$(__apt_calls)"
    assert_contains "$(cat -- "$MOCK_LOG")" "-- htop htop-data"
    assert_eq $'htop\nhtop-data' "${record[PACKAGE]}"
    assert_eq 2.0 "${record[VERSION]}"
    assert_eq 2 "${#record[@]}"
}

test_repository_is_added_updated_and_checked_before_the_install() {
    local -A record config

    __setup
    __repository google-chrome
    package_install chrome config "$WORK" record

    assert_eq "apt-get update
apt-get indextargets
apt-get install" "$(__apt_calls)"
    assert_eq "$__CHROME_SOURCE $__CHROME_KEY" "${record[APT_SOURCE]} ${record[APT_KEY]}"

    package_undo chrome "$WORK"
    assert_no_file "$ROOT$__CHROME_SOURCE"
    assert_no_file "$ROOT$__CHROME_KEY"
}

test_ppa_is_added() {
    local -A record
    local -A config=([SOURCE]=ppa [PPA]=owner/name [PACKAGE]=google-chrome)

    __setup
    mkdir -p -- "$ROOT/etc"
    printf 'UBUNTU_CODENAME=noble\n' > "$ROOT/etc/os-release"
    mock_reply curl 0 --args "*api.launchpad.net*" --stdout "{\"signing_key_fingerprint\": \"$__FINGERPRINT\"}"
    mock_reply apt-get 0 --args "indextargets --format *" \
        --stdout $'https://ppa.launchpadcontent.net/owner/name/ubuntu|noble|main|x:1\n'
    package_install chrome config "$WORK" record

    assert_eq "$__CHROME_SOURCE" "${record[APT_SOURCE]}"
    assert_contains "$(cat -- "$ROOT$__CHROME_SOURCE")" "owner/name"
}

test_nothing_is_installed_when_the_list_was_not_downloaded() {
    local -A record config

    __setup
    __repository google-chrome
    mock_reply apt-get 0 --args "indextargets --format *"

    run_cmd package_install chrome config "$WORK" record

    assert_status 1
    assert_contains "$RUN_STDERR" "[chrome] APT did not download the package list"
    assert_eq $'apt-get update\napt-get indextargets' "$(__apt_calls)"
}

test_repository_of_the_user_is_not_recorded() {
    local -A record config

    __setup
    __repository google-chrome
    mock_reply apt-get 0 --args "indextargets --no-release-info *" \
        --stdout $'https://example.com/repo|stable|main|/etc/apt/sources.list.d/own.list:1\n'
    package_install chrome config "$WORK" record

    assert_eq apt-get\ install "$(__apt_calls)"
    assert_eq unset "${record[APT_SOURCE]-unset}"
}

test_earlier_choice_stays_in_the_record_while_installed() {
    local -A record config

    __setup
    __repository google-chrome-beta
    __record google-chrome-stable PACKAGE=google-chrome-beta
    package_install chrome config "$WORK" record
    assert_eq $'google-chrome-beta\ngoogle-chrome-stable' "${record[PACKAGE]}"
    assert_eq 2.0 "${record[VERSION]}"

    # APT removed it, because the two conflict.
    mock_reply dpkg-query 1 --args "* google-chrome-stable"
    record=()
    package_install chrome config "$WORK" record
    assert_eq google-chrome-beta "${record[PACKAGE]}"
}

test_earlier_source_stays_in_the_record_while_it_exists() {
    local -A record
    local -A config=([SOURCE]=native [PACKAGE]=chromium)

    __setup
    __record chromium "APT_SOURCE=$__CHROME_SOURCE" "APT_KEY=$__CHROME_KEY"
    package_install chrome config "$WORK" record
    assert_eq unset "${record[APT_SOURCE]-unset}"

    mkdir -p -- "$ROOT/etc/apt/sources.list.d"
    printf 'Types: deb\n' > "$ROOT$__CHROME_SOURCE"
    record=()
    package_install chrome config "$WORK" record
    assert_eq "$__CHROME_SOURCE $__CHROME_KEY" "${record[APT_SOURCE]} ${record[APT_KEY]}"
}

# shellcheck disable=SC2034 # read through namerefs
test_install_errors() {
    local -A record
    local -A config=([SOURCE]=native [PACKAGE]=$'chromium\nwww-browser')

    __setup
    mock_reply dpkg-query 1 --args "* www-browser"
    run_cmd package_install chrome config "$WORK" record
    assert_status 1
    assert_contains "$RUN_STDERR" "the package www-browser is not installed"

    mock_reply apt-get 100 --args "install *"
    run_cmd package_install chrome config "$WORK" record
    assert_status 1
    assert_contains "$RUN_STDERR" "apt-get install failed"

    # A broken entry is found before anything changes.
    : > "$MOCK_LOG"
    __record chromium BOGUS=1
    run_cmd package_install chrome config "$WORK" record
    assert_status 1
    assert_mock_log ""
}

run_tests
