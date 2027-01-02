#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __URL=https://example.com/o/app.git

# Loads the library with the real git, and creates the repository that git finds at __URL. It has the branches main and
# next, one commit each, whose IDs are in MAIN and NEXT.
__setup() {
    use_lib pkg/git.sh
    use_repository
    cd -- "$SANDBOX/source"
    git commit --quiet --allow-empty -m one
    MAIN="$(git rev-parse HEAD)"
    git switch --quiet -c next
    git commit --quiet --allow-empty -m two
    NEXT="$(git rev-parse HEAD)"
    git push --quiet origin main next
}

# Creates tags in the repository: __tag <name>...
__tag() {
    local name

    for name in "$@"; do
        git tag -a -m x "$name"
    done

    git push --quiet origin --tags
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
    git push --quiet origin main:refs/heads/x/refs/heads/next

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

test_checkout_of_a_commit_and_a_tag() {
    __setup

    # Not the latest commit of any branch.
    git commit --quiet --allow-empty -m three
    git push --quiet origin next
    mkdir -- "$SANDBOX/commit" "$SANDBOX/tag"
    run_cmd git_checkout app "$__URL" "$NEXT" "$SANDBOX/commit"
    assert_status 0
    assert_eq "" "$RUN_STDOUT"
    assert_eq "$NEXT 1" "$(git -C "$SANDBOX/commit" rev-parse HEAD) $(git -C "$SANDBOX/commit" rev-list --count HEAD)"

    # A branch has the same name.
    git tag -a -m x v1 "$MAIN"
    git push --quiet origin refs/tags/v1 next:refs/heads/v1
    run_cmd git_checkout app "$__URL" refs/tags/v1 "$SANDBOX/tag"
    assert_status 0
    assert_eq "$MAIN" "$(git -C "$SANDBOX/tag" rev-parse HEAD)"
}

test_checkout_fails() {
    __setup
    mkdir -- "$SANDBOX/folder"

    run_cmd git_checkout app "$__URL" refs/tags/nope "$SANDBOX/folder"
    assert_status 1
    assert_contains "$RUN_STDERR" "fatal:"
    assert_contains "$RUN_STDERR" "[ERR ] [app] cannot fetch nope of $__URL"

    run_cmd git_checkout app "$__URL" "$MAIN" "$SANDBOX/gone"
    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [app] cannot create a repository in $SANDBOX/gone"
}

# shellcheck disable=SC2016 # expanded by the Git hook
test_checkout_leaves_the_user_alone() {
    local before

    __setup
    mkdir -- "$SANDBOX/folder" "$SANDBOX/hooks"
    printf '#!/bin/sh\n: > "%s"\n' "$SANDBOX/hook-ran" > "$SANDBOX/hooks/post-checkout"
    chmod +x -- "$SANDBOX/hooks/post-checkout"
    git config --global core.hooksPath "$SANDBOX/hooks"
    before="$(git rev-parse HEAD) $(cat .git/config)"

    GIT_DIR="$PWD/.git" GIT_WORK_TREE="$PWD" GIT_INDEX_FILE="$PWD/.git/index" \
        GIT_OBJECT_DIRECTORY="$PWD/.git/objects" GIT_COMMON_DIR="$PWD/.git" \
        git_checkout app "$__URL" "$MAIN" "$SANDBOX/folder" 2>/dev/null

    assert_eq "$MAIN" "$(git -C "$SANDBOX/folder" rev-parse HEAD)"
    assert_eq "$before" "$(git rev-parse HEAD) $(cat .git/config)"
    assert_no_file "$PWD/.git/FETCH_HEAD"
    assert_no_file "$SANDBOX/hook-ran"
}

# shellcheck disable=SC2016 # expanded by the script
test_checkout_never_asks_or_hangs() {
    use_lib pkg/git.sh
    export GIT_ASKPASS=window
    rm -- "$SANDBOX/bin/git"
    printf '%s\n' '#!/usr/bin/env bash' \
        'printf "%s %s %s|%s\n" "$GIT_TERMINAL_PROMPT" "$GIT_ASKPASS" "$(cat)" "$*" >> "$SANDBOX/env"' \
        > "$SANDBOX/bin/git"
    chmod +x -- "$SANDBOX/bin/git"

    git_checkout app "$__URL" refs/tags/v1 "$SANDBOX" 2>/dev/null <<< "typed"

    assert_eq 3 "$(grep -c '^0 true |' "$SANDBOX/env")"
    assert_contains "$(< "$SANDBOX/env")" \
        "-c http.lowSpeedLimit=1000 -c http.lowSpeedTime=60 fetch --depth 1 -- $__URL refs/tags/v1"
}

run_tests
