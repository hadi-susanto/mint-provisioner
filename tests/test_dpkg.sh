#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

test_installed_package_has_a_version() {
    local version=old

    use_lib pkg/dpkg.sh
    mock_reply dpkg-query 0 --stdout $'installed\t3.3.0-4build1\n'

    dpkg_version htop version
    assert_eq 3.3.0-4build1 "$version"

    run_cmd dpkg_installed htop
    assert_status 0
    assert_eq "" "$RUN_STDOUT$RUN_STDERR"
}

# ${Status} is "hold ok installed" for a package on hold, so the query must ask for the status word alone.
test_query_does_not_depend_on_a_hold() {
    use_lib pkg/dpkg.sh
    mock_reply dpkg-query 0 --stdout $'installed\t1\n'

    dpkg_installed htop

    # shellcheck disable=SC2016 # a dpkg-query format
    assert_mock_log "$(printf 'dpkg-query %q %q %q %q' -W '-f=${db:Status-Status}\t${Version}\n' -- htop)"
}

test_removed_or_unknown_package_is_not_installed() {
    local version=old

    use_lib pkg/dpkg.sh
    mock_reply dpkg-query 1
    mock_reply dpkg-query 0 --stdout $'config-files\t1.0\n' --args "* removed"

    run_cmd dpkg_installed unknown
    assert_status 1
    assert_eq "" "$RUN_STDERR"

    run_cmd dpkg_version removed version
    assert_status 1
    assert_eq "" "$version"
}

test_one_installed_architecture_is_enough() {
    local version

    use_lib pkg/dpkg.sh
    mock_reply dpkg-query 0 --stdout $'config-files\t1.0\ninstalled\t2.0\n'

    dpkg_version libfoo version

    assert_eq 2.0 "$version"
}

test_failing_dpkg_query_is_an_error() {
    use_lib pkg/dpkg.sh
    mock_reply dpkg-query 2

    run_cmd dpkg_installed htop

    assert_status 2
    assert_eq "[ERR ] dpkg-query failed with status 2 for package htop" "$RUN_STDERR"
}

test_removable_states() {
    local state

    use_lib pkg/dpkg.sh

    for state in installed half-installed unpacked half-configured triggers-pending; do
        mock_reply dpkg-query 0 --stdout "$state"$'\t1.0\n'
        run_cmd dpkg_removable htop
        assert_status 0
    done

    mock_reply dpkg-query 0 --stdout $'config-files\t1.0\n'
    run_cmd dpkg_removable htop
    assert_status 1
    run_cmd dpkg_removable htop --purge
    assert_status 0

    mock_reply dpkg-query 0 --stdout $'config-files\t1.0\ninstalled\t1.0\n'
    run_cmd dpkg_removable htop
    assert_status 0

    mock_reply dpkg-query 0 --stdout $'not-installed\t\n'
    run_cmd dpkg_removable htop --purge
    assert_status 1

    mock_reply dpkg-query 1
    run_cmd dpkg_removable htop --purge
    assert_status 1
    assert_eq "" "$RUN_STDERR"
}

test_removable_errors() {
    use_lib pkg/dpkg.sh
    mock_reply dpkg-query 2

    run_cmd dpkg_removable htop
    assert_status 2
    assert_contains "$RUN_STDERR" "dpkg-query failed with status 2 for package htop"

    run_cmd dpkg_removable htop --force
    assert_status 2
    assert_contains "$RUN_STDERR" "unknown option --force"
}

# Kept rows of htop (installed), old (configuration files left) and libfoo (two architectures).
readonly __ROWS=$'htop\tinstall\tinstalled\t3.3\nold\tdeinstall\tconfig-files\t1\nlibfoo\tinstall\tinstalled\t2\nlibfoo\thold\tinstalled\t2\n'

test_loaded_packages_need_no_further_query() {
    local version

    use_lib pkg/dpkg.sh
    # 1: dpkg does not know one of them.
    mock_reply dpkg-query 1 --stdout "$__ROWS"

    dpkg_load htop old unknown libfoo
    # shellcheck disable=SC2016 # a dpkg-query format
    assert_mock_log "$(printf 'dpkg-query %q %q %q %q %q %q %q' -W \
        '-f=${Package}\t${db:Status-Want}\t${db:Status-Status}\t${Version}\n' -- htop old unknown libfoo)"

    dpkg_version htop version
    assert_eq 3.3 "$version"
    dpkg_version libfoo version
    assert_eq 2 "$version"

    run_cmd dpkg_installed old
    assert_status 1
    run_cmd dpkg_removable old --purge
    assert_status 0
    run_cmd dpkg_installed unknown
    assert_status 1
    assert_eq "" "$RUN_STDERR"

    run_cmd dpkg_held libfoo
    assert_status 0
    run_cmd dpkg_held htop
    assert_status 1
    run_cmd dpkg_held unknown
    assert_status 1

    assert_mock_log ""
}

test_a_package_with_an_architecture_is_asked_for_on_its_own() {
    local version

    use_lib pkg/dpkg.sh
    mock_reply dpkg-query 0 --stdout $'wine\tinstall\tinstalled\t1\n'
    dpkg_load wine:i386

    mock_reply dpkg-query 0 --stdout $'installed\t9\n'
    dpkg_version wine:i386 version

    assert_eq 9 "$version"
}

test_forgotten_packages_are_asked_for_again() {
    local version

    use_lib pkg/dpkg.sh
    mock_reply dpkg-query 0 --stdout "$__ROWS"
    dpkg_load htop
    dpkg_forget
    mock_reply dpkg-query 0 --stdout $'installed\t4\n'

    dpkg_version htop version

    assert_eq 4 "$version"
}

test_failed_load_keeps_nothing() {
    use_lib pkg/dpkg.sh
    mock_reply dpkg-query 2 --stdout "$__ROWS"

    run_cmd dpkg_load htop
    assert_status 2
    assert_eq "[ERR ] dpkg-query failed with status 2" "$RUN_STDERR"

    run_cmd dpkg_installed htop
    assert_status 2
}

test_loading_nothing_asks_nothing() {
    use_lib pkg/dpkg.sh

    dpkg_load

    assert_mock_log ""
}

test_hold_of_a_package_that_is_not_loaded() {
    use_lib pkg/dpkg.sh

    mock_reply dpkg-query 0 --stdout $'install\nhold\n'
    run_cmd dpkg_held htop
    assert_status 0

    mock_reply dpkg-query 0 --stdout $'install\n'
    run_cmd dpkg_held htop
    assert_status 1

    mock_reply dpkg-query 1
    run_cmd dpkg_held htop
    assert_status 1
}

test_newer_versions() {
    use_lib pkg/dpkg.sh
    mock_reply dpkg 1
    mock_reply dpkg 0 --args "--compare-versions 2 gt 1"

    run_cmd dpkg_newer 2 1
    assert_status 0
    run_cmd dpkg_newer 1 2
    assert_status 1
    : > "$MOCK_LOG"

    # Equal versions need no dpkg.
    run_cmd dpkg_newer 2 2
    assert_status 1
    assert_mock_log ""
}

test_required_packages() {
    use_lib pkg/dpkg.sh
    mock_reply dpkg-query 0 --stdout $'installed\t1\n'

    run_cmd dpkg_require app
    assert_status 0
    run_cmd dpkg_require app one two
    assert_status 0
    assert_eq "" "$RUN_STDERR"

    mock_reply dpkg-query 1 --args "* two"
    mock_reply dpkg-query 0 --args "* three" --stdout $'config-files\t1\n'
    run_cmd dpkg_require app one two three
    assert_status 1
    assert_eq "[ERR ] [app] needs more packages; install them with: sudo apt-get install two three" "$RUN_STDERR"

    mock_reply dpkg-query 3
    run_cmd dpkg_require app one two
    assert_status 2
    assert_eq "[ERR ] dpkg-query failed with status 3 for package one" "$RUN_STDERR"
}

run_tests
