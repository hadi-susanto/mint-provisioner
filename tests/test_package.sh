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

# shellcheck disable=SC2034 # read through namerefs
test_version_skips_packages_that_are_not_installed() {
    local -A values=([PACKAGE]=$'code\ncode-data')
    local version

    use_lib strategy/package.sh
    mock_reply dpkg-query 0 --stdout $'installed\t2.0\n' --args "* code-data"
    mock_reply dpkg-query 1 --args "* code"

    package_version values version
    assert_eq 2.0 "$version"

    mock_reply dpkg-query 1
    run_cmd package_version values version
    assert_status 1

    mock_reply dpkg-query 2
    run_cmd package_version values version
    assert_status 2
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

# shellcheck disable=SC2034 # read through namerefs
test_upgrade_takes_the_recorded_packages_that_are_installed() {
    local -A record
    local -A config=([PACKAGE]=new-name)

    __setup
    __record_as htop PACKAGE=gone PACKAGE=htop PACKAGE=htop-data
    # Old lists stay: another version than the confirmed one could come with new ones (D120).
    touch -d "8 days ago" -- "$ROOT/var/lib/apt/lists/partial"
    mock_reply dpkg-query 1 --args "* gone"

    package_upgrade htop config "$WORK" record

    assert_eq "apt-get install" "$(__apt_calls)"
    assert_contains "$(cat -- "$MOCK_LOG")" "--only-upgrade -- htop htop-data"
    assert_eq "VERSION=2.0" "${!record[*]}=${record[*]}"
}

# shellcheck disable=SC2034 # read through namerefs
test_upgrade_errors() {
    local -A record
    local -A config=([PACKAGE]=htop)

    __setup
    __record_as htop PACKAGE=htop
    mock_reply apt-get 100
    run_cmd package_upgrade htop config "$WORK" record
    assert_status 1
    assert_contains "$RUN_STDERR" "apt-get install failed: htop"
    assert_eq 0 "${#record[@]}"

    : > "$MOCK_LOG"
    mock_reply dpkg-query 1
    run_cmd package_upgrade htop config "$WORK" record
    assert_status 1
    assert_eq "[ERR ] [htop] none of the recorded packages is installed" "$RUN_STDERR"
    assert_eq "" "$(__apt_calls)"

    mock_reply dpkg-query 2
    run_cmd package_upgrade htop config "$WORK" record
    assert_status 1
    assert_eq "" "$(__apt_calls)"

    : > "$MOCK_LOG"
    __record_as htop BOGUS=1
    run_cmd package_upgrade htop config "$WORK" record
    assert_status 1
    assert_contains "$RUN_STDERR" "htop.conf"
    run_cmd package_upgrade gone config "$WORK" record
    assert_status 1
    assert_eq "[ERR ] [gone] not in the registry" "$RUN_STDERR"
    assert_mock_log ""
}

# Records any module: __record_as <id> [line]...
__record_as() {
    mkdir -p -- "$MP_STATE_DIR/registry"
    printf '%s\n' INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=apt STRATEGY=package "${@:2}" \
        > "$MP_STATE_DIR/registry/$1.conf"
}

# Creates the source and key files of a module, or a source with the key of another one: __apt_files <id> [key_id].
__apt_files() {
    mkdir -p -- "$ROOT/etc/apt/sources.list.d" "$ROOT/etc/apt/keyrings"
    printf 'Signed-By: /etc/apt/keyrings/mp-%s.gpg\n' "${2:-$1}" > "$ROOT/etc/apt/sources.list.d/mp-$1.sources"
    printf 'key\n' > "$ROOT/etc/apt/keyrings/mp-${2:-$1}.gpg"
}

test_remove_packages_with_the_repository() {
    local -A record entry

    __setup
    __apt_files chrome
    __record_as chrome PACKAGE=google-chrome PACKAGE=chrome-data "APT_SOURCE=$__CHROME_SOURCE" "APT_KEY=$__CHROME_KEY"
    registry_load chrome entry
    run_cmd package_remove chrome entry

    assert_status 0
    assert_contains "$(cat -- "$MOCK_LOG")" "apt-get remove -y -o DPkg::Lock::Timeout=120 -- google-chrome chrome-data"
    assert_not_contains "$(cat -- "$MOCK_LOG")" "apt-get update"
    assert_contains "$RUN_STDERR" "remove them with: sudo apt-get autoremove"
    assert_no_file "$ROOT$__CHROME_SOURCE"
    assert_no_file "$ROOT$__CHROME_KEY"
}

test_remove_accepts_that_everything_is_gone() {
    local -A record entry

    __setup
    __record_as chrome PACKAGE=google-chrome "APT_SOURCE=$__CHROME_SOURCE" "APT_KEY=$__CHROME_KEY"
    registry_load chrome entry
    mock_reply dpkg-query 1

    run_cmd package_remove chrome entry

    assert_status 0
    assert_eq "" "$RUN_STDERR"
    assert_not_contains "$(cat -- "$MOCK_LOG")" apt-get
}

test_purge_includes_configuration_files_that_are_left() {
    local -A record entry

    __setup
    __record_as htop PACKAGE=htop PACKAGE=htop-data
    registry_load htop entry
    mock_reply dpkg-query 0 --stdout $'config-files\t1\n' --args "* htop"

    package_remove htop entry 2>/dev/null
    assert_contains "$(grep '^apt-get' "$MOCK_LOG")" "remove -y -o DPkg::Lock::Timeout=120 -- htop-data"

    : > "$MOCK_LOG"
    package_remove htop entry --purge 2>/dev/null
    assert_contains "$(grep '^apt-get' "$MOCK_LOG")" "purge -y -o DPkg::Lock::Timeout=120 -- htop htop-data"
}

test_the_last_module_removes_a_shared_package_and_key() {
    local -A record entry
    local key=/etc/apt/keyrings/mp-mysql.gpg

    __setup
    __apt_files mysql
    __apt_files tools mysql
    __record_as mysql PACKAGE=mysql PACKAGE=mysql-common \
        APT_SOURCE=/etc/apt/sources.list.d/mp-mysql.sources "APT_KEY=$key"
    __record_as tools PACKAGE=mysql-common APT_SOURCE=/etc/apt/sources.list.d/mp-tools.sources "APT_KEY=$key"

    registry_load mysql entry
    run_cmd package_remove mysql entry
    assert_status 0
    assert_contains "$RUN_STDERR" "[mysql] keeping the package mysql-common: used by tools"
    assert_contains "$(grep '^apt-get' "$MOCK_LOG")" "Timeout=120 -- mysql"
    assert_not_contains "$(cat -- "$MOCK_LOG")" "remove -y -o DPkg::Lock::Timeout=120 -- mysql mysql-common"
    assert_file "$ROOT$key"

    registry_delete mysql
    registry_load tools entry
    package_remove tools entry 2>/dev/null
    assert_contains "$(cat -- "$MOCK_LOG")" "remove -y -o DPkg::Lock::Timeout=120 -- mysql-common"
    assert_no_file "$ROOT$key"
}

test_the_last_module_removes_a_shared_source() {
    local -A record entry

    __setup
    __apt_files chrome
    __record_as chrome PACKAGE=google-chrome "APT_SOURCE=$__CHROME_SOURCE" "APT_KEY=$__CHROME_KEY"
    __record_as tools PACKAGE=chrome-tools "APT_SOURCE=$__CHROME_SOURCE" "APT_KEY=$__CHROME_KEY"

    registry_load chrome entry
    run_cmd package_remove chrome entry
    assert_status 0
    assert_contains "$RUN_STDERR" "[chrome] keeping the APT source $__CHROME_SOURCE: used by tools"
    assert_file "$ROOT$__CHROME_SOURCE"
    assert_file "$ROOT$__CHROME_KEY"

    registry_delete chrome
    registry_load tools entry
    package_remove tools entry 2>/dev/null
    assert_no_file "$ROOT$__CHROME_SOURCE"
    assert_no_file "$ROOT$__CHROME_KEY"
}

# shellcheck disable=SC2034 # read through a nameref
test_plan_of_a_shared_source() {
    local -A record
    local -A rows=()
    local -a ids=(chrome)

    __setup
    __record_as chrome PACKAGE=google-chrome "APT_SOURCE=$__CHROME_SOURCE" "APT_KEY=$__CHROME_KEY"
    __record_as tools PACKAGE=chrome-tools "APT_SOURCE=$__CHROME_SOURCE" "APT_KEY=$__CHROME_KEY"
    mock_reply apt-get 0 --args "-s remove *"

    package_remove_plan ids rows
    assert_eq $'package\tgoogle-chrome\nkeep source\t'"$__CHROME_SOURCE"$' (used by tools)\nkeep key\t'"$__CHROME_KEY \
(used by tools)"$'\n' "${rows[chrome]}"

    ids=(chrome tools)
    package_remove_plan ids rows
    assert_contains "${rows[chrome]}" $'\nsource\t'"$__CHROME_SOURCE"$'\nkey\t'
    assert_contains "${rows[tools]}" $'\nsource\t'"$__CHROME_SOURCE"$'\nkey\t'
}

test_remove_errors() {
    local -A record entry

    __setup
    __record_as htop PACKAGE=htop APT_SOURCE=/etc/apt/sources.list "APT_KEY=$__CHROME_KEY"
    registry_load htop entry

    run_cmd package_remove htop entry --force
    assert_status 2

    run_cmd package_remove htop entry
    assert_status 1
    assert_contains "$RUN_STDERR" "refusing to delete /etc/apt/sources.list"

    mock_reply apt-get 100 --args "remove *"
    run_cmd package_remove htop entry
    assert_status 1
    assert_contains "$RUN_STDERR" "[htop] apt-get remove failed: htop"

    # A package could belong to the broken module too.
    __record_as other BOGUS=1
    : > "$MOCK_LOG"
    run_cmd package_remove htop entry
    assert_status 1
    assert_contains "$RUN_STDERR" "[other] its registry entry is broken"
    assert_mock_log ""
}

# shellcheck disable=SC2034 # read through a nameref
test_the_autoremove_hint_comes_once() {
    local -A record entry

    __setup
    __record_as htop PACKAGE=htop
    registry_load htop entry

    package_remove htop entry 2>> err
    package_remove htop entry 2>> err

    assert_eq 1 "$(grep -c autoremove err)"
}

# shellcheck disable=SC2034 # read through a nameref
test_plan_of_several_modules() {
    local -A record
    local -A rows=()
    local -a ids=(mysql chrome)
    local key=/etc/apt/keyrings/mp-mysql.gpg

    __setup
    __record_as mysql PACKAGE=mysql PACKAGE=mysql-common PACKAGE=lib APT_SOURCE=/x/mp-mysql.sources "APT_KEY=$key"
    __record_as tools PACKAGE=mysql-common "APT_KEY=$key"
    __record_as chrome PACKAGE=google-chrome PACKAGE=lib PACKAGE=gone "APT_SOURCE=$__CHROME_SOURCE" \
        "APT_KEY=$__CHROME_KEY"
    __record_as admin PACKAGE=phpmyadmin
    mock_reply dpkg-query 1 --args "* gone"
    mock_reply apt-get 0 --args "-s remove *" \
        --stdout $'Remv phpmyadmin [1]\nRemv extra [1]\nRemv mysql [1]\nRemv lib [1]\nRemv google-chrome [1]\n'

    package_remove_plan ids rows

    assert_eq $'package\tmysql\nkeep package\tmysql-common (used by tools)\npackage\tlib
source\t/x/mp-mysql.sources\nkeep key\t'"$key (used by tools)"$'\n' "${rows[mysql]}"
    assert_eq $'package\tgoogle-chrome\npackage\tlib\npackage\tgone (not installed any more)
source\t'"$__CHROME_SOURCE"$'\nkey\t'"$__CHROME_KEY"$'\n' "${rows[chrome]}"
    assert_eq $'also removed\tphpmyadmin (depends on the packages above; used by admin)
also removed\textra (depends on the packages above)\n' "${rows[-]}"
    assert_eq 1 "$(grep -c '^apt-get -s remove' "$MOCK_LOG")"
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo
}

# shellcheck disable=SC2034 # read through a nameref
test_plan_of_a_purge() {
    local -A record
    local -A rows=()
    local -a ids=(htop)

    __setup
    __record_as htop PACKAGE=htop PACKAGE=old
    mock_reply dpkg-query 0 --stdout $'config-files\t1\n' --args "* old"
    mock_reply apt-get 0 --args "-s remove -- htop" --stdout $'Remv htop [1]\nRemv extra [1]\n'

    package_remove_plan ids rows --purge
    assert_eq $'package\thtop\npackage\told\n' "${rows[htop]}"
    assert_eq $'also removed\textra (depends on the packages above), with its configuration files\n' "${rows[-]}"

    rows=()
    package_remove_plan ids rows
    assert_eq $'package\thtop\npackage\told (not installed any more)\n' "${rows[htop]}"
}

# shellcheck disable=SC2034 # read through a nameref
test_plan_errors() {
    local -A record
    local -A rows=()
    local -a ids=(htop)

    __setup
    __record_as htop PACKAGE=htop
    mock_reply apt-get 100
    run_cmd package_remove_plan ids rows
    assert_status 1
    assert_contains "$RUN_STDERR" "[htop] APT cannot remove: htop"

    mock_reply dpkg-query 2
    run_cmd package_remove_plan ids rows
    assert_status 1

    run_cmd package_remove_plan ids rows --all
    assert_status 2

    __record_as other BOGUS=1
    run_cmd package_remove_plan ids rows
    assert_status 1
    assert_contains "$RUN_STDERR" "[other] its registry entry is broken, so mp cannot tell which packages it uses"
}

# shellcheck disable=SC2034 # read through namerefs
test_hold_covers_the_installed_packages_and_unhold_those_on_hold() {
    local -A record
    local -A values=([PACKAGE]=$'gone\nhtop\nhtop-data')

    __setup
    mock_reply apt-mark 0
    mock_reply dpkg-query 1 --args "* gone"

    run_cmd package_held values
    assert_status 1

    package_hold htop values
    mock_hold htop-data
    run_cmd package_held values
    assert_status 0
    package_unhold htop values
    assert_eq $'sudo apt-mark hold -- htop htop-data\nsudo apt-mark unhold -- htop-data' \
        "$(grep '^sudo' "$MOCK_LOG")"

    # A hold can outlast the package.
    mock_hold gone
    package_unhold htop values
    assert_contains "$(tail -n 1 "$MOCK_LOG")" "unhold -- gone htop-data"
}

# shellcheck disable=SC2034 # read through namerefs
test_hold_errors() {
    local -A record
    local -A values=([PACKAGE]=htop)

    __setup
    mock_reply apt-mark 100
    run_cmd package_hold htop values
    assert_status 1
    assert_contains "$RUN_STDERR" "[htop] apt-mark hold failed: htop"

    mock_reply dpkg-query 1
    run_cmd package_hold htop values
    assert_status 1
    assert_eq "[ERR ] [htop] none of the recorded packages is installed" "$RUN_STDERR"
}

# shellcheck disable=SC2034 # read through namerefs
test_a_package_on_hold_is_only_installed_when_nothing_changes() {
    local -A record
    local -A values=([PACKAGE]=$'htop\nhtop-data')

    __setup
    mock_reply dpkg 1

    # Without a hold, apt-cache is not asked: it has no reply here.
    run_cmd package_check_install htop values
    assert_status 0

    mock_hold htop-data
    mock_reply apt-cache 0 --stdout $'htop-data:\n  Candidate: 2.0\n'
    run_cmd package_check_install htop values
    assert_status 0
    assert_eq "" "$RUN_STDERR"

    mock_reply apt-cache 0 --stdout $'htop-data:\n  Candidate: 2.1\n'
    mock_reply dpkg 0 --args "--compare-versions 2.1 gt 2.0"
    run_cmd package_check_install htop values
    assert_status 1
    assert_contains "$RUN_STDERR" "[htop] package htop-data is on hold"
    assert_contains "$RUN_STDERR" "sudo apt-mark unhold htop-data"

    mock_reply apt-cache 0 --stdout $'htop-data:\n  Candidate: 2.0\n'
    mock_reply dpkg-query 1 --args "*Status-Status* htop-data"
    run_cmd package_check_install htop values
    assert_status 1
    assert_contains "$RUN_STDERR" "[htop] package htop-data is on hold"

    mock_reply apt-cache 100
    run_cmd package_check_install htop values
    assert_status 1
    assert_contains "$RUN_STDERR" "apt-cache policy failed"
}

run_tests
