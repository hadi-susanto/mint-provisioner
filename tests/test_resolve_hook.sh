#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __SUM=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa

# Writes the resolve.sh of the module app and runs it: __resolve <body>. The result is in the caller's array release.
# shellcheck disable=SC2034 # filled through a nameref
__resolve() {
    mkdir -p -- "$MP_MODULES/app"
    printf '#!/usr/bin/env bash\nset -euo pipefail\n\n%s\n' "$1" > "$MP_MODULES/app/resolve.sh"
    release=([OLD]=1)
    run_cmd resolve_hook_latest_release app release
}

# Checks that there is no release, for this reason: __assert_refused <text>
__assert_refused() {
    assert_status 1
    assert_contains "$RUN_STDERR" "$1"
    assert_eq 0 "${#release[@]}"
}

test_output_is_the_release() {
    use_lib vendor/resolve-hook.sh
    local -A release

    __resolve "echo looking >&2; echo VERSION=1.2; echo 'URL=\"https://x/app.zip\"'; echo SHA256=$__SUM"
    assert_status 0
    assert_eq "looking" "$RUN_STDERR"
    assert_eq "" "$RUN_STDOUT"
    assert_eq "1.2|https://x/app.zip|$__SUM|3" \
        "${release[VERSION]}|${release[URL]}|${release[SHA256]}|${#release[@]}"

    __resolve 'printf "VERSION=1\nURL=https://x/app\nSHA512=%s\n" abc'
    assert_status 0
    assert_eq "abc|3" "${release[SHA512]}|${#release[@]}"

    # The checksum is optional.
    __resolve 'printf "VERSION=1\nURL=https://x/app\n"'
    assert_status 0
    assert_eq 2 "${#release[@]}"
    hook_cleanup
}

# shellcheck disable=SC2016 # expanded by the hook
test_environment() {
    use_lib vendor/resolve-hook.sh
    local -A release

    mock_reply dpkg 0 --args "--print-architecture" --stdout $'arm64\n'
    __resolve 'printf "VERSION=1\nURL=https://x/%s-%s-%s\n" "$MP_ACTION" "$MP_ARCH" "$MP_ID"
[[ "$PWD" == "$MP_WORK_DIR" ]]
[[ -z "$(compgen -e ANSWER_)" ]]'
    assert_status 0
    assert_eq https://x/resolve-arm64-app "${release[URL]}"
    hook_cleanup
}

# shellcheck disable=SC2016 # expanded by the hook
test_a_hook_can_use_the_libraries() {
    use_lib vendor/resolve-hook.sh
    local -A release

    mock_reply curl 0 --args "*-- https://x/stable.txt" --stdout $'HTTP/2 200 \r\n\r\nv1.5\n'
    __resolve 'source "$MP_LIB/fetch/http.sh"
http_get https://x/stable.txt version
printf "VERSION=%s\nURL=https://x/%s\n" "${version#v}" "$version"'
    assert_status 0
    assert_eq "1.5 https://x/v1.5" "${release[VERSION]} ${release[URL]}"
    hook_cleanup
}

test_output_that_is_no_release() {
    use_lib vendor/resolve-hook.sh
    local -A release

    __resolve 'echo VERSION=1'
    __assert_refused "[app] resolve.sh printed no URL"
    __resolve 'echo URL=https://x/a'
    __assert_refused "[app] resolve.sh printed no VERSION"
    __resolve true
    __assert_refused "[app] resolve.sh printed no VERSION"
    __resolve 'printf "VERSION=1\nURL=https://x/a\nSHA256=a\nSHA512=b\n"'
    __assert_refused "[app] resolve.sh printed SHA256 and SHA512"

    __resolve 'printf "looking\nVERSION=1\nURL=https://x/a\n"'
    __assert_refused "resolve.out:1: expected KEY=value"
    assert_contains "$RUN_STDERR" "[app] resolve.sh must print only VERSION, URL, and SHA256 or SHA512"
    __resolve 'printf "VERSION=1\nURL=https://x/a\nARCHIVE_ROOT=a\n"'
    __assert_refused "unknown key ARCHIVE_ROOT"
    __resolve 'printf "VERSION=1\nURL=https://x/a\nURL=https://x/b\n"'
    __assert_refused "duplicate key URL"
    hook_cleanup
}

test_a_hook_that_fails() {
    use_lib vendor/resolve-hook.sh
    local -A release=([OLD]=1)

    run_cmd resolve_hook_latest_release app release
    __assert_refused "[app] SOURCE=external needs a RESOLVER, or a resolve.sh in the module"

    __resolve 'printf "VERSION=1\nURL=https://x/a\n"; echo "no file for this system" >&2; exit 3'
    __assert_refused "[app] resolve.sh failed with status 3"
    assert_contains "$RUN_STDERR" "no file for this system"

    mock_reply timeout 124
    : > "$MOCK_LOG"
    __resolve true
    __assert_refused "[app] resolve.sh took longer than 60 seconds"
    assert_mock_log "timeout --kill-after=2 60 bash $MP_MODULES/app/resolve.sh"
    hook_cleanup
}

run_tests
