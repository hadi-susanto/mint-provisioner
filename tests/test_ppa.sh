#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __FINGERPRINT=D89C66D0E31FEA2874EBD20561922AB60068FCD6
readonly __API=https://api.launchpad.net/1.0/~phoerious/+archive/ubuntu/keepassxc
readonly __URL=https://ppa.launchpadcontent.net/phoerious/keepassxc/ubuntu
readonly __KEY_URL="https://keyserver.ubuntu.com/pks/lookup?op=get&options=mr&search=0x$__FINGERPRINT"

# Loads the library with replies for the PPA phoerious/keepassxc on Ubuntu noble.
__setup() {
    use_lib pkg/ppa.sh
    ROOT="$SANDBOX/root"
    WORK="$SANDBOX/work"
    mkdir -p -- "$WORK" "$ROOT/etc"
    printf 'VERSION_CODENAME=zena\nUBUNTU_CODENAME=noble\n' > "$ROOT/etc/os-release"
    __launchpad 0 "{\"private\": false, \"signing_key_fingerprint\": \"$__FINGERPRINT\"}"
    mock_reply curl 0 --args "*/dists/noble/InRelease"
    mock_reply curl 0 --args "*keyserver*" --stdout "armored key"
    mock_reply apt-get 0 --args "indextargets --no-release-info *"
    mock_reply dpkg 0 --stdout $'amd64\n'
    mock_reply gpg 0 --args "*--dearmor*" --stdout "binary key"
    mock_reply gpg 0 --args "*--show-keys*" --stdout $'pub:-:\nfpr:::::::::'"$__FINGERPRINT"$':\n'
}

# Sets the reply of Launchpad: __launchpad <status> <json>.
__launchpad() {
    mock_reply curl "$1" --args "*api.launchpad.net*" --stdout "$2"
}

# Checks that adding the PPA fails with this message and writes nothing.
__assert_refused() {
    local -A record=()

    run_cmd ppa_add keepassxc phoerious/keepassxc "$WORK" record
    assert_status 1
    assert_contains "$RUN_STDERR" "$1"
    assert_eq 0 "${#record[@]}"
    assert_no_file "$ROOT/etc/apt"
}

test_ppa_is_added_as_a_repository() {
    local -A record=()

    __setup
    ppa_add keepassxc phoerious/keepassxc "$WORK" record

    assert_file "$ROOT/etc/apt/sources.list.d/mp-keepassxc.sources" --content "Types: deb
URIs: $__URL
Suites: noble
Components: main
Architectures: amd64
Signed-By: /etc/apt/keyrings/mp-keepassxc.gpg"
    assert_file "$ROOT/etc/apt/keyrings/mp-keepassxc.gpg" --content "binary key"
    assert_eq /etc/apt/sources.list.d/mp-keepassxc.sources "${record[APT_SOURCE]}"
    assert_eq /etc/apt/keyrings/mp-keepassxc.gpg "${record[APT_KEY]}"
    assert_eq 2 "${#record[@]}"
    assert_eq "$(printf 'curl -fsSL -- %q\n' "$__API" "$__URL/dists/noble/InRelease" "$__KEY_URL")" \
        "$(grep '^curl' "$MOCK_LOG")"
}

test_ppa_of_the_user_is_used() {
    local -A record=()

    __setup
    mock_reply apt-get 0 --args "indextargets --no-release-info *" \
        --stdout $'http://ppa.launchpad.net/phoerious/keepassxc/ubuntu/|noble|main|/etc/apt/sources.list.d/a.list:1\n'

    ppa_add keepassxc phoerious/keepassxc "$WORK" record

    assert_eq 0 "${#record[@]}"
    assert_no_file "$ROOT/etc/apt"
}

test_replies_without_a_usable_key_are_refused() {
    __setup

    __launchpad 22 ""
    __assert_refused "[keepassxc] cannot find the PPA phoerious/keepassxc on Launchpad"

    __launchpad 0 "{\"private\": true, \"signing_key_fingerprint\": \"$__FINGERPRINT\"}"
    __assert_refused "[keepassxc] the PPA phoerious/keepassxc is private"

    __launchpad 0 '{"private": false, "signing_key_fingerprint": null}'
    __assert_refused "[keepassxc] Launchpad has no signing key for the PPA phoerious/keepassxc"

    __launchpad 0 '<html>'
    __assert_refused "[keepassxc] cannot read the reply of Launchpad"
}

test_other_key_than_that_of_launchpad_is_refused() {
    __setup
    mock_reply gpg 0 --args "*--show-keys*" --stdout $'pub:-:\nfpr:::::::::ABCD:\n'

    __assert_refused "has the fingerprint ABCD instead of $__FINGERPRINT"
}

test_unsupported_release_is_refused() {
    __setup
    mock_reply curl 22 --args "*/InRelease"

    __assert_refused "[keepassxc] the PPA phoerious/keepassxc has no packages for Ubuntu noble"
}

test_unknown_release_is_refused() {
    __setup
    rm -- "$ROOT/etc/os-release"

    __assert_refused "cannot find the Ubuntu release"
}

test_missing_tools_are_named() {
    __setup
    mock_missing jq
    __assert_refused "[keepassxc] jq is not installed; it is needed for PPAs"
    mock_missing curl
    __assert_refused "[keepassxc] curl is not installed"
}

test_malformed_names_are_refused_without_a_download() {
    # shellcheck disable=SC2034 # filled through a nameref
    local -A record=()
    local ppa

    __setup

    for ppa in ppa:owner/name owner owner/ /name owner/name/more "owner/na me" 'owner/name?x' ../x ""; do
        run_cmd ppa_add keepassxc "$ppa" "$WORK" record
        assert_status 1
        assert_contains "$RUN_STDERR" "not a PPA in the form owner/name: $ppa"
    done

    assert_mock_log ""
}

run_tests
