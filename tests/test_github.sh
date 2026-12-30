#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __API=https://api.github.com/repos/a/b/releases/latest
readonly __PAGE=https://github.com/a/b/releases/latest

# Finds the latest version without a token and expects an error: __assert_none <text>
__assert_none() {
    local version=old

    run_cmd github_latest_version a/b version
    assert_status 1
    assert_eq "" "$version"
    assert_contains "$RUN_STDERR" "$1"
}

test_latest_release_with_its_assets() {
    use_lib fetch/github.sh
    local base=https://github.com/jesseduffield/lazygit/releases/download/v0.69.0
    local -A release=([OLD]=1)

    mock_http "$__API" 0 github-lazygit.txt
    github_latest_release a/b release

    assert_eq "" "${release[OLD]:-}"
    assert_eq v0.69.0 "${release[TAG]}"
    assert_eq 0.69.0 "${release[VERSION]}"
    assert_eq "checksums.txt	$base/checksums.txt	sha256:$(printf '1%.0s' {1..64})
lazygit_0.69.0_linux_arm64.tar.gz	$base/lazygit_0.69.0_linux_arm64.tar.gz	sha256:$(printf '2%.0s' {1..64})
lazygit_0.69.0_linux_x86_64.tar.gz	$base/lazygit_0.69.0_linux_x86_64.tar.gz	" "${release[ASSETS]}"
}

test_release_without_assets_and_with_another_prefix() {
    use_lib fetch/github.sh
    local -A release

    mock_http "$__API" 0 github-no-assets.txt
    github_latest_release a/b release
    assert_eq rust-v0.180.0 "${release[TAG]}"
    assert_eq rust-v0.180.0 "${release[VERSION]}"
    assert_eq "" "${release[ASSETS]}"
}

test_release_that_cannot_be_found() {
    use_lib fetch/github.sh
    local -A release=([TAG]=old)

    mock_http "$__API" 22 github-404.txt
    run_cmd github_latest_release a/b release
    assert_status 1
    assert_eq 0 "${#release[@]}"
    assert_contains "$RUN_STDERR" "cannot read $__API"

    mock_reply curl 0 --stdout $'HTTP/2 200 \r\n\r\n{ "tag_name": "", "assets": [] }'
    run_cmd github_latest_release a/b release
    assert_status 1
    assert_contains "$RUN_STDERR" "did not send the expected JSON"
}

test_version_comes_from_the_page_without_a_token() {
    use_lib fetch/github.sh
    local version

    mock_redirect "$__PAGE" https://github.com/a/b/releases/tag/v2.108.0
    github_latest_version a/b version
    assert_eq 2.108.0 "$version"
    assert_not_contains "$(< "$MOCK_LOG")" "api.github.com"
}

test_version_comes_from_the_api_with_a_token() {
    use_lib fetch/github.sh
    local version

    export GITHUB_TOKEN=secret
    mock_http "$__API" 0 github-lazygit.txt
    github_latest_version a/b version
    assert_eq 0.69.0 "$version"
}

test_tags_of_every_form() {
    use_lib fetch/github.sh
    local version
    local row

    for row in "app/v1.2|app/v1.2" "app%2Fv1.2|app/v1.2" "v1%2B2|1+2" "vim-9|vim-9" "releases/tag/1|releases/tag/1"; do
        mock_redirect "$__PAGE" "https://github.com/a/b/releases/tag/${row%|*}"
        github_latest_version a/b version
        assert_eq "${row#*|}" "$version"
    done
}

test_renamed_repository() {
    use_lib fetch/github.sh
    local version

    mock_redirect "$__PAGE" https://github.com/c/d/releases/latest
    mock_redirect https://github.com/c/d/releases/latest https://github.com/c/d/releases/tag/v3
    github_latest_version a/b version
    assert_eq 3 "$version"

    # Never without an end.
    mock_redirect "$__PAGE" "$__PAGE"
    : > "$MOCK_LOG"
    __assert_none "cannot find the latest release of a/b on GitHub"
    assert_eq 4 "$(wc -l < "$MOCK_LOG")"
}

test_pages_without_a_release() {
    use_lib fetch/github.sh

    mock_redirect "$__PAGE" https://github.com/a/b/releases
    __assert_none "a/b has no release on GitHub"
    mock_redirect "$__PAGE" ""
    __assert_none "unexpected redirect to nothing"
    mock_redirect "$__PAGE" https://example.com/a/b/releases/tag/v1
    __assert_none "unexpected redirect to https://example.com/a/b/releases/tag/v1"
    mock_http "$__PAGE" 22
    __assert_none "cannot read $__PAGE"
}

run_tests
