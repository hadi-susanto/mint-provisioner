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
    local -A config=([STRATEGY]=archive)
    local -A record=()

    use_lib dispatch/strategy.sh
    local -A MODULE_STRATEGY=([maven]=archive)

    run_cmd strategy_install maven config /work record
    assert_status 1
    assert_eq "[ERR ] [maven] strategy archive is not supported yet" "$RUN_STDERR"

    run_cmd strategy_undo maven /work
    assert_status 0
    assert_eq "" "$RUN_STDERR"
    assert_mock_log ""
}

run_tests
