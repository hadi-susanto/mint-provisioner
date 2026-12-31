#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __API="https://data.services.jetbrains.com/products/releases?code=IIU&latest=true&type=release"

# Answers the lookup of IIU with this JSON: __reply <json>
__reply() {
    mock_reply curl 0 --args "*-- $__API" --stdout $'HTTP/2 200 \r\n\r\n'"$1"
}

test_latest_release_for_each_architecture() {
    use_lib vendor/jetbrains.sh
    local -A release=([OLD]=1)
    local url=https://download.jetbrains.com/idea/idea-2026.3.2

    mock_http "$__API" 0 jetbrains-idea.txt

    jetbrains_latest_release idea IIU amd64 release
    assert_eq "2026.3.2|$url.tar.gz|$url.tar.gz.sha256" "${release[VERSION]}|${release[URL]}|${release[SUMS_URL]}"
    assert_eq 3 "${#release[@]}"

    jetbrains_latest_release idea IIU arm64 release
    assert_eq "2026.3.2|$url-aarch64.tar.gz|$url-aarch64.tar.gz.sha256" \
        "${release[VERSION]}|${release[URL]}|${release[SUMS_URL]}"
    assert_eq 2 "$(grep -c '^curl ' "$MOCK_LOG")"
}

# The reply for IU, the code in product-info.json of IntelliJ IDEA, is under IIU.
test_a_reply_under_another_code() {
    use_lib vendor/jetbrains.sh
    local -A release

    mock_http "${__API/IIU/IU}" 0 jetbrains-idea.txt
    jetbrains_latest_release idea IU amd64 release
    assert_eq 2026.3.2 "${release[VERSION]}"
}

test_no_archive_for_the_architecture() {
    use_lib vendor/jetbrains.sh
    local -A release=([VERSION]=old)

    __reply '{ "IIU": [{ "version": "1", "downloads": { "linux": { "link": "https://x/a", "checksumLink": "https://x/b" } } }] }'
    run_cmd jetbrains_latest_release idea IIU arm64 release
    assert_status 1
    assert_eq "[ERR ] [idea] is not available for arm64" "$RUN_STDERR"
    assert_eq 0 "${#release[@]}"

    # Not even looked up.
    : > "$MOCK_LOG"
    run_cmd jetbrains_latest_release idea IIU armhf release
    assert_status 1
    assert_eq "[ERR ] [idea] is not available for armhf" "$RUN_STDERR"
    assert_mock_log ""
}

test_replies_without_a_release() {
    use_lib vendor/jetbrains.sh
    local -A release
    local reply

    # The first one is the reply for an unknown code.
    for reply in '{}' '{ "IIU": [] }' '{ "IIU": [{ "downloads": {} }] }' '<html>'; do
        release=([VERSION]=old)
        __reply "$reply"
        run_cmd jetbrains_latest_release idea IIU amd64 release
        assert_status 1
        assert_contains "$RUN_STDERR" "did not send the expected JSON" "$reply"
        assert_eq 0 "${#release[@]}"
    done

    __reply '{ "IIU": [{ "version": "1", "downloads": { "linux": { "link": "https://x/a" } } }] }'
    run_cmd jetbrains_latest_release idea IIU amd64 release
    assert_status 1
    assert_contains "$RUN_STDERR" "names no checksum file for 1"

    mock_http "$__API" 22 github-404.txt
    run_cmd jetbrains_latest_release idea IIU amd64 release
    assert_status 1
    assert_contains "$RUN_STDERR" "cannot read $__API"
}

run_tests
