#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __API="https://api.releases.hashicorp.com/v1/releases/vault?license_class=oss&limit=20"

# Answers the lookup of vault with this JSON: __reply <json>
__reply() {
    mock_reply curl 0 --args "*-- $__API" --stdout $'HTTP/2 200 \r\n\r\n'"$1"
}

# In the reply, a fix of 1.9 and a prerelease of 1.11 are newer than 1.10.0 (D143).
test_highest_version_for_each_architecture() {
    use_lib vendor/hashicorp.sh
    local -A release=([OLD]=1)
    local url=https://releases.hashicorp.com/vault/1.10.0/vault_1.10.0
    local architecture

    mock_http "$__API" 0 hashicorp-vault.txt

    for architecture in amd64 arm64; do
        hashicorp_latest_release vault vault "$architecture" release
        assert_eq "1.10.0|${url}_linux_$architecture.zip|${url}_SHA256SUMS" \
            "${release[VERSION]}|${release[URL]}|${release[SUMS_URL]}"
        assert_eq 3 "${#release[@]}"
    done

    assert_eq 2 "$(grep -c '^curl ' "$MOCK_LOG")"
}

test_no_archive_for_the_architecture() {
    use_lib vendor/hashicorp.sh
    local -A release=([VERSION]=old)

    __reply '[{ "version": "1.0", "is_prerelease": false, "url_shasums": "https://x/s", "builds":
        [{ "os": "linux", "arch": "amd64", "url": "https://x/a" }, { "os": "darwin", "arch": "arm64", "url": "https://x/b" }] }]'
    run_cmd hashicorp_latest_release vault vault arm64 release
    assert_status 1
    assert_eq "[ERR ] [vault] is not available for arm64" "$RUN_STDERR"
    assert_eq 0 "${#release[@]}"

    : > "$MOCK_LOG"
    run_cmd hashicorp_latest_release vault vault armhf release
    assert_status 1
    assert_eq "[ERR ] [vault] is not available for armhf" "$RUN_STDERR"
    assert_mock_log ""
}

test_replies_without_a_release() {
    use_lib vendor/hashicorp.sh
    local -A release
    local reply

    for reply in '[]' '[{ "version": "1.0-rc1", "is_prerelease": true, "builds": [] }]' '{}' '<html>'; do
        release=([VERSION]=old)
        __reply "$reply"
        run_cmd hashicorp_latest_release vault vault amd64 release
        assert_status 1
        assert_contains "$RUN_STDERR" "did not send the expected JSON" "$reply"
        assert_eq 0 "${#release[@]}"
    done

    __reply '[{ "version": "1.0", "is_prerelease": false, "builds":
        [{ "os": "linux", "arch": "amd64", "url": "https://x/a" }] }]'
    run_cmd hashicorp_latest_release vault vault amd64 release
    assert_status 1
    assert_contains "$RUN_STDERR" "names no checksum file for 1.0"

    # An unknown product gets the status 404.
    mock_http "$__API" 22 github-404.txt
    run_cmd hashicorp_latest_release vault vault amd64 release
    assert_status 1
    assert_contains "$RUN_STDERR" "cannot read $__API"
}

run_tests
