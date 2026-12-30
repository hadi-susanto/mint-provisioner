#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __GITHUB=https://api.github.com/repos/a/b/releases/latest
readonly __GITLAB=https://gitlab.com/api/v4/projects/a%2Fb/releases/permalink/latest

# Reads a URL and expects an error: __assert_refused <url> <text>
__assert_refused() {
    local reply=old

    run_cmd http_get "$1" reply
    assert_status 1
    assert_eq "" "$reply"
    assert_contains "$RUN_STDERR" "$2"
}

test_get_returns_the_body_without_headers() {
    use_lib fetch/http.sh
    local reply

    mock_reply curl 0 --stdout $'HTTP/1.1 200 OK\r\nA: b\r\n\r\none\n\nHTTP/2 is not a header here\n'
    http_get https://example.com/x reply
    assert_eq $'one\n\nHTTP/2 is not a header here' "$reply"
    assert_mock_log \
        "curl -fsSLi --connect-timeout 10 --max-time 20 --retry 2 --retry-max-time 30 -- https://example.com/x"
}

test_headers_of_every_reply_are_cut_off() {
    use_lib fetch/http.sh
    local reply

    # A proxy, a retry and a redirect come before the last reply.
    mock_reply curl 0 --stdout $'HTTP/1.1 200 Connection established\r\n\r\nHTTP/2 503 \r\nretry-after: 1\r\n\r\nHTTP/2 302 \r\nlocation: /y\r\n\r\nHTTP/2 200 \r\n\r\nbody'
    http_get https://example.com/x reply
    assert_eq body "$reply"

    mock_reply curl 0 --stdout $'HTTP/2 200 \r\ncontent-length: 0\r\n\r\n'
    http_get https://example.com/x reply
    assert_eq "" "$reply"
}

test_long_body_with_other_characters() {
    use_lib fetch/http.sh
    local reply
    local body

    # Counted in bytes, also when the caller uses UTF-8.
    export LC_ALL=C.UTF-8
    body="$(head -c 300000 /dev/zero | tr '\0' x | sed 's/xx/xé/g')"
    mock_reply curl 0 --stdout $'HTTP/2 200 \r\nx-name: é\r\n\r\n'"$body"
    http_get https://example.com/x reply
    assert_eq "${#body}" "${#reply}"
    [[ "$reply" == "$body" ]]
}

test_failure_without_a_reply() {
    use_lib fetch/http.sh

    mock_reply curl 6
    __assert_refused https://example.com/x "cannot read https://example.com/x"
    mock_http https://example.com/x 22 github-404.txt
    __assert_refused https://example.com/x "cannot read https://example.com/x"
}

test_missing_curl_is_named() {
    use_lib fetch/http.sh

    mock_missing curl
    __assert_refused https://example.com/x "curl is not installed; install it with: sudo apt-get install curl"
    run_cmd http_redirect https://example.com/x reply
    assert_status 1
    assert_contains "$RUN_STDERR" "curl is not installed"
}

test_each_token_goes_only_to_its_own_api() {
    use_lib fetch/http.sh
    local reply
    local url

    export MP_GITHUB_TOKEN=hub-secret MP_GITLAB_TOKEN=lab-secret
    mock_reply curl 0 --stdout $'HTTP/2 200 \r\n\r\nx'

    for url in "$__GITHUB" "$__GITLAB" https://github.com/a/b https://gitlab.com/a/b/-/releases \
        https://api.github.com.example.com/x https://example.com/https://api.github.com/ http://api.github.com/x; do
        http_get "$url" reply
    done

    http_redirect https://github.com/a/b/releases/latest reply

    assert_eq "$__GITHUB Authorization: Bearer hub-secret
$__GITLAB Authorization: Bearer lab-secret" "$(< "$MOCK_HEADERS")"
    assert_not_contains "$(< "$MOCK_LOG")" "secret" "a token is an argument of curl"
}

test_the_variable_of_mp_wins_and_an_empty_one_is_ignored() {
    use_lib fetch/http.sh
    local reply

    mock_reply curl 0 --stdout $'HTTP/2 200 \r\n\r\nx'

    export GITHUB_TOKEN=general MP_GITHUB_TOKEN=own
    http_get "$__GITHUB" reply
    export MP_GITHUB_TOKEN=""
    http_get "$__GITHUB" reply
    http_has_token "$__GITHUB"
    export GITHUB_TOKEN=""
    http_get "$__GITHUB" reply
    run_cmd http_has_token "$__GITHUB"
    assert_status 1

    export GITLAB_TOKEN=general
    http_get "$__GITLAB" reply

    assert_eq "$__GITHUB Authorization: Bearer own
$__GITHUB Authorization: Bearer general
$__GITLAB Authorization: Bearer general" "$(< "$MOCK_HEADERS")"
}

test_token_with_a_line_break_is_refused() {
    use_lib fetch/http.sh

    export GITHUB_TOKEN=$'secret\nX-Other: 1'
    __assert_refused "$__GITHUB" "the token in GITHUB_TOKEN has a line break"
    assert_not_contains "$RUN_STDERR" "secret"
    assert_mock_log ""
}

test_refused_token_names_its_variable() {
    use_lib fetch/http.sh

    mock_http "$__GITHUB" 22 github-401.txt
    export GITHUB_TOKEN=secret
    __assert_refused "$__GITHUB" "api.github.com refused the token in GITHUB_TOKEN"
    assert_not_contains "$RUN_STDERR" "secret"
    assert_eq 1 "$(wc -l < "$MOCK_LOG")" "the request was repeated"

    unset GITHUB_TOKEN
    __assert_refused "$__GITHUB" "cannot read $__GITHUB"
}

test_limits_name_the_time_and_the_variable() {
    use_lib fetch/http.sh

    export TZ=UTC
    mock_http "$__GITHUB" 22 github-limit.txt
    __assert_refused "$__GITHUB" "api.github.com allows no more requests until 2026-12-30 02:17; a token in MP_GITHUB_TOKEN raises the limit"
    mock_http "$__GITLAB" 22 gitlab-429.txt
    __assert_refused "$__GITLAB" "gitlab.com allows no more requests until 2026-12-30 01:18; a token in MP_GITLAB_TOKEN raises the limit"

    export GITHUB_TOKEN=secret
    __assert_refused "$__GITHUB" "api.github.com allows no more requests until 2026-12-30 02:17"
    assert_not_contains "$RUN_STDERR" "MP_GITHUB_TOKEN"
}

test_refused_request_without_a_time() {
    use_lib fetch/http.sh

    mock_http "$__GITHUB" 22 github-403.txt
    __assert_refused "$__GITHUB" "api.github.com refused the request (HTTP status 403); a token in MP_GITHUB_TOKEN"

    mock_reply curl 22 --stdout $'HTTP/2 429 \r\nretry-after: Wed, 30 Dec 2026 07:28:00 GMT\r\n\r\n'
    __assert_refused https://example.com/x "example.com refused the request (HTTP status 429)"
    assert_not_contains "$RUN_STDERR" "TOKEN"

    mock_reply curl 22 --stdout $'HTTP/2 429 \r\nretry-after: 0060\r\n\r\n'
    __assert_refused https://example.com/x "example.com allows no more requests until 20"
}

test_json_goes_through_jq() {
    use_lib fetch/http.sh
    local value

    mock_http "$__GITHUB" 0 github-lazygit.txt
    http_get_json "$__GITHUB" '.tag_name' value
    assert_eq v0.69.0 "$value"

    run_cmd http_get_json "$__GITHUB" 'error("x")' value
    assert_status 1
    assert_eq "" "$value"
    assert_eq "[ERR ] $__GITHUB did not send the expected JSON" "$RUN_STDERR"

    mock_reply curl 0 --stdout $'HTTP/2 200 \r\n\r\n<html>'
    run_cmd http_get_json "$__GITHUB" '.tag_name' value
    assert_status 1

    mock_missing jq
    run_cmd http_get_json "$__GITHUB" '.tag_name' value
    assert_status 1
    assert_contains "$RUN_STDERR" "jq is not installed"
}

test_redirect_is_not_followed() {
    use_lib fetch/http.sh
    local target

    mock_redirect https://example.com/x https://example.com/y
    http_redirect https://example.com/x target
    assert_eq https://example.com/y "$target"
    assert_mock_log \
        "curl -fsS --connect-timeout 10 --max-time 20 --retry 2 --retry-max-time 30 -o /dev/null -w %\\{redirect_url\\} -- https://example.com/x"

    mock_http https://example.com/x 22
    run_cmd http_redirect https://example.com/x target
    assert_status 1
    assert_eq "" "$target"
    assert_eq "[ERR ] cannot read https://example.com/x" "$RUN_STDERR"
}

test_decode_and_file_name() {
    use_lib fetch/http.sh
    local text

    # shellcheck disable=SC1003 # a backslash, not an escaped quote
    http_decode 'a%2Fb%20c%2fd%zz%%41\n%25' text
    # shellcheck disable=SC1003 # as above
    assert_eq 'a/b c/d%zz%A\n%' "$text"

    http_file_name 'https://example.com/a/glab_1%2E141%2E0%2Edeb?x=/y#z' text
    assert_eq glab_1.141.0.deb "$text"
    http_file_name 'https://example.com/a/' text
    assert_eq "" "$text"
}

run_tests
