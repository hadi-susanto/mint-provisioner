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

run_tests
