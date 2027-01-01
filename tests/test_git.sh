#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __URL=https://example.com/o/app.git

# Loads the library with the real git, and creates the repository that git finds at __URL. It has the branches main and
# next, one commit each, whose IDs are in MAIN and NEXT.
__setup() {
    local repository="$SANDBOX/remote/o/app.git"

    use_lib pkg/git.sh
    rm -- "$SANDBOX/bin/git"
    hash -r
    export GIT_CONFIG_NOSYSTEM=1
    git config --global user.name test
    git config --global user.email test@example.com
    git config --global "url.$SANDBOX/remote/.insteadOf" https://example.com/

    git init --quiet --bare --initial-branch=main "$repository"
    git init --quiet --initial-branch=main "$SANDBOX/source"
    cd -- "$SANDBOX/source"
    git commit --quiet --allow-empty -m one
    MAIN="$(git rev-parse HEAD)"
    git switch --quiet -c next
    git commit --quiet --allow-empty -m two
    NEXT="$(git rev-parse HEAD)"
    git push --quiet "$repository" main next
}

# Creates tags in the repository: __tag <name>...
__tag() {
    local name

    for name in "$@"; do
        git tag -a -m x "$name"
    done

    git push --quiet "$SANDBOX/remote/o/app.git" --tags
}

# Checks the release that a format finds: __assert_tag <format> <tag> <version>
__assert_tag() {
    local -A release=([OLD]=1)

    git_latest_tag app "$__URL" "$1" release
    assert_eq "2|$2|$3" "${#release[@]}|${release[TAG]}|${release[VERSION]}" "$1"
}

test_the_highest_tag_of_a_format() {
    __setup
    __tag v1.9.0 v1.10.0 v1.10.0RC1 v2.0.0RC1 v2.0.0-beta nightly 7 tlpui-1.11.0 release/3.1/x v

    __assert_tag "v{VERSION}" v1.10.0 1.10.0
    __assert_tag "{VERSION}" 7 7
    __assert_tag "tlpui-{VERSION}" tlpui-1.11.0 1.11.0
    __assert_tag "release/{VERSION}/x" release/3.1/x 3.1
}

# shellcheck disable=SC2034 # filled through a nameref
test_no_tag_of_the_format() {
    local -A release=([TAG]=old)

    __setup

    run_cmd git_latest_tag app "$__URL" "v{VERSION}" release
    assert_status 1
    assert_eq 0 "${#release[@]}"
    assert_eq "[ERR ] [app] $__URL has no tag like RELEASE_TAG=v{VERSION}" "$RUN_STDERR"

    __tag v2.0.0RC1 1.0
    run_cmd git_latest_tag app "$__URL" "v{VERSION}" release
    assert_status 1
}

test_the_latest_commit_of_a_branch() {
    local commit=old

    __setup
    git push --quiet "$SANDBOX/remote/o/app.git" main:refs/heads/x/refs/heads/next

    git_latest_commit app "$__URL" next commit
    assert_eq "$NEXT" "$commit"

    git_latest_commit app "$__URL" "" commit
    assert_eq "$MAIN" "$commit"

    run_cmd git_latest_commit app "$__URL" nope commit
    assert_status 1
    assert_eq "" "$commit"
    assert_eq "[ERR ] [app] $__URL has no branch nope" "$RUN_STDERR"
}

test_a_repository_that_does_not_exist() {
    local commit=old

    __setup

    run_cmd git_latest_commit app https://example.com/o/nope.git "" commit
    assert_status 1
    assert_eq "" "$commit"
    assert_contains "$RUN_STDERR" "fatal:"
    assert_contains "$RUN_STDERR" "[ERR ] [app] cannot read the repository https://example.com/o/nope.git"
}

# shellcheck disable=SC2016 # expanded by the script
test_git_never_asks() {
    local commit

    use_lib pkg/git.sh
    export GIT_ASKPASS=window
    rm -- "$SANDBOX/bin/git"
    printf '%s\n' '#!/usr/bin/env bash' 'printf "%s %s %s" "$GIT_TERMINAL_PROMPT" "$GIT_ASKPASS" "$(cat)" > "$SANDBOX/env"' \
        'printf "123\tHEAD\n"' > "$SANDBOX/bin/git"
    chmod +x -- "$SANDBOX/bin/git"

    git_latest_commit app "$__URL" "" commit <<< "typed"
    assert_eq 123 "$commit"
    assert_file "$SANDBOX/env" --content "0 true "
}

test_a_server_that_does_not_answer() {
    local commit

    use_lib pkg/git.sh
    mock_reply git 124

    run_cmd git_latest_commit app "$__URL" "" commit
    assert_status 1
    assert_eq "[ERR ] [app] $__URL did not answer within 20 seconds" "$RUN_STDERR"

    # The limit is really set.
    rm -- "$SANDBOX/bin/git"
    mock_reply timeout 0 --stdout $'123\tHEAD\n'
    git_latest_commit app "$__URL" "" commit
    assert_contains "$(< "$MOCK_LOG")" "timeout --foreground 20 git ls-remote -- $__URL HEAD"
}

test_git_is_missing() {
    local commit

    use_lib pkg/git.sh
    mock_missing git

    run_cmd git_latest_commit app "$__URL" "" commit
    assert_status 1
    assert_eq "[ERR ] [app] git is not installed; install it with: sudo apt-get install git" "$RUN_STDERR"
}

run_tests
