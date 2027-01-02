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

# Makes /sbin/resolvconf a link to a program: __resolvconf <name>.
__resolvconf() {
    mkdir -p -- "$SANDBOX/root/sbin" "$SANDBOX/root/bin"
    : > "$SANDBOX/root/bin/$1"
    ln -sfn -- "../bin/$1" "$SANDBOX/root/sbin/resolvconf"
}

test_dnscrypt_proxy_masks_the_helper_that_fails_with_systemd_resolved() {
    __setup
    __resolvconf resolvectl

    mp_run install dnscrypt-proxy -y

    assert_status 0
    assert_contains "$(cat -- "$MOCK_LOG")" "sudo systemctl mask dnscrypt-proxy-resolvconf.service"
    # It is masked before the package is there, so it never starts.
    assert_contains "$(grep -E 'systemctl mask|apt-get install' "$MOCK_LOG" | head -n 1)" "systemctl mask"
}

test_dnscrypt_proxy_keeps_the_helper_with_another_resolvconf() {
    __setup

    mp_run install dnscrypt-proxy -y

    assert_status 0
    assert_not_contains "$(cat -- "$MOCK_LOG")" systemctl

    __resolvconf resolvconf-real
    mp_run install dnscrypt-proxy -y --force

    assert_status 0
    assert_not_contains "$(cat -- "$MOCK_LOG")" systemctl
}

test_dnscrypt_proxy_says_how_to_get_dns_back() {
    __setup
    __record dnscrypt-proxy PACKAGE=dnscrypt-proxy

    mp_run remove dnscrypt -y

    assert_status 0
    assert_contains "$RUN_STDOUT$RUN_STDERR" "set it back to automatic DNS"
}

run_tests
