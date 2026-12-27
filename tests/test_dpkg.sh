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

run_tests
