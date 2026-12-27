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
    run_cmd strategy_check htop package
    assert_status 0
    assert_eq "" "$RUN_STDERR"

    for strategy in deb archive binary pipx git script; do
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

run_tests
