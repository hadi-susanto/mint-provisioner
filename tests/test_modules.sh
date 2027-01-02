#!/usr/bin/env bash
set -euo pipefail

# The hooks of the real modules, through mp and with mocks. test_contract.sh checks everything else of a module.

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Uses the real catalog, and makes every command succeed. Every package has version 2.
__setup() {
    export MP_MODULES="$HARNESS_REPO_DIR/modules"
    export MP_CATEGORIES="$HARNESS_REPO_DIR/categories"
    REGISTRY="$MP_STATE_DIR/registry"

    mock_missing apt-fast
    mkdir -p -- "$SANDBOX/root/var/lib/apt/lists/partial" "$REGISTRY"
    mock_reply sudo 0
    mock_reply systemctl 0
    mock_reply apt-get 0
    mock_reply dpkg-query 0 --stdout $'installed\t2\n'
}

# Records a module of native packages with version 1: __record <id> <package>...
__record() {
    printf '%s\n' VERSION=1 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=native STRATEGY=package "${@:2}" \
        > "$REGISTRY/$1.conf"
}

test_tlp_starts_its_service_in_an_install_only() {
    __setup

    mp_run install tlp -y

    assert_status 0
    assert_contains "$(cat -- "$MOCK_LOG")" "sudo systemctl enable --now tlp.service"

    : > "$MOCK_LOG"
    __record tlp PACKAGE=tlp PACKAGE=tlp-rdw
    mock_reply dpkg 0 --args "--compare-versions 2 gt 1"
    mock_reply apt-cache 0 --stdout $'tlp:\n  Candidate: 2\ntlp-rdw:\n  Candidate: 2\n'
    mock_reply dpkg-query 0 --args "*Status-Want*" \
        --stdout $'tlp\tinstall\tinstalled\t1\ntlp-rdw\tinstall\tinstalled\t1\n'

    mp_run upgrade tlp -y

    assert_status 0
    assert_contains "$(cat -- "$MOCK_LOG")" "--only-upgrade -- tlp"
    assert_not_contains "$(cat -- "$MOCK_LOG")" systemctl
}

test_tlp_says_how_to_get_the_power_modes_back() {
    __setup
    __record tlp PACKAGE=tlp PACKAGE=tlp-rdw

    mp_run remove tlp -y

    assert_status 0
    assert_contains "$RUN_STDOUT$RUN_STDERR" "sudo apt-get install power-profiles-daemon"
}

run_tests
