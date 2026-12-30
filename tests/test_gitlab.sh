#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __API=https://gitlab.com/api/v4/projects/gitlab-org%2Fcli/releases/permalink/latest

test_latest_release_with_its_assets() {
    use_lib fetch/gitlab.sh
    local -A release=([OLD]=1)

    mock_http "$__API" 0 gitlab-glab.txt
    gitlab_latest_release gitlab-org/cli release

    assert_eq "" "${release[OLD]:-}"
    assert_eq v1.141.0 "${release[TAG]}"
    assert_eq 1.141.0 "${release[VERSION]}"

    # The names come from the URLs: the title of the first one is another text, and the second URL is encoded.
    assert_eq "glab_1.141.0_linux_amd64.deb	https://gitlab.com/gitlab-org/cli/-/releases/v1.141.0/downloads/glab_1.141.0_linux_amd64.deb	
glab_1.141.0_linux_arm64.deb	https://gitlab.com/api/v4/projects/gitlab-org%2Fcli/packages/generic/glab/1%2E141%2E0/glab_1%2E141%2E0_linux_arm64%2Edeb	
checksums.txt	https://gitlab.com/gitlab-org/cli/-/releases/v1.141.0/downloads/checksums.txt	" "${release[ASSETS]}"
}

test_subgroups_are_encoded() {
    use_lib fetch/gitlab.sh
    local -A release

    mock_reply curl 0 --args "*-- https://gitlab.com/api/v4/projects/a%2Fb%2Fc/releases/permalink/latest" \
        --stdout $'HTTP/2 200 \r\n\r\n{ "tag_name": "nightly", "assets": { "links": [] } }'
    gitlab_latest_release a/b/c release
    assert_eq nightly "${release[VERSION]}"
    assert_eq "" "${release[ASSETS]}"
}

test_release_that_cannot_be_found() {
    use_lib fetch/gitlab.sh
    local -A release=([TAG]=old)

    mock_http "$__API" 22 github-404.txt
    run_cmd gitlab_latest_release gitlab-org/cli release
    assert_status 1
    assert_eq 0 "${#release[@]}"
    assert_contains "$RUN_STDERR" "cannot read $__API"
}

run_tests
