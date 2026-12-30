#!/usr/bin/env bash
#
# Reads text over HTTP with curl: API replies, release pages and checksum files. Artifacts are downloaded with aria2c
# instead. The only library that knows the tokens of the user (D115).

if [[ -n "${__MP_FETCH_HTTP_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_FETCH_HTTP_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/jq.sh
source "$MP_LIB/core/jq.sh"

# Limits of every call. --max-time counts for each attempt, so a server that stops answering costs less than a minute.
declare -gra __HTTP_LIMITS=(--connect-timeout 10 --max-time 20 --retry 2 --retry-max-time 30)

##
# http_get <url> <result_name>
#
# Reads a text. Follows redirects, and sends the token of the user when the URL belongs to an API that has one.
#
# Parameters:
#   url            URL, starting with https://.
#   result_name    Variable to fill with the text, without newlines at its end; empty after a failure.
#
# Returns:
#   1 when it cannot be read (logged).
#
# shellcheck disable=SC2034 # body_ref fills the caller's variable
http_get() {
    local _url="$1"
    local -n body_ref="$2"

    local -a _command=(curl -fsSLi "${__HTTP_LIMITS[@]}")
    local -A http_headers
    local http_token
    local http_body
    local _reply
    local _status=0

    body_ref=""
    __http_require_curl || return 1
    __http_find_token "$_url" http_token || return 1

    # curl reads the header from a descriptor: as an argument, the token would show in ps. It never sends the header
    # Authorization to another host after a redirect.
    if [[ -n "$http_token" ]]; then
        _reply="$("${_command[@]}" -H @/dev/fd/3 -- "$_url" 3<<< "Authorization: Bearer ${!http_token}")" || _status=$?
    else
        _reply="$("${_command[@]}" -- "$_url")" || _status=$?
    fi

    __http_split "$_reply" http_headers http_body

    if (( _status != 0 )); then
        __http_explain "$_url" "$http_token" http_headers

        return 1
    fi

    body_ref="$http_body"
}

##
# http_get_json <url> <jq_filter> <result_name>
#
# Reads a JSON reply with http_get and passes it through `jq -r`.
#
# Parameters:
#   url            URL, starting with https://.
#   jq_filter      jq program. It should fail with error() when the reply does not hold what is needed.
#   result_name    Variable to fill with the output of jq; empty after a failure.
#
# Returns:
#   1 when jq is missing, or the reply cannot be read or is not the expected JSON (logged).
#
# shellcheck disable=SC2034 # output_ref fills the caller's variable
http_get_json() {
    local _url="$1"
    local _filter="$2"
    local -n output_ref="$3"

    local json_reply
    local _output

    output_ref=""
    jq_require "the reply of $_url" || return 1
    http_get "$_url" json_reply || return 1

    if ! _output="$(jq -r "$_filter" 2>/dev/null <<< "$json_reply")"; then
        log_error "$_url did not send the expected JSON"

        return 1
    fi

    output_ref="$_output"
}

##
# http_redirect <url> <result_name>
#
# Finds out where a page redirects to, without following it. Never sends a token.
#
# Parameters:
#   url            URL, starting with https://.
#   result_name    Variable to fill with the absolute URL; empty when the page does not redirect.
#
# Returns:
#   1 when the page cannot be read (logged).
#
# shellcheck disable=SC2034 # target_ref fills the caller's variable
http_redirect() {
    local _url="$1"
    local -n target_ref="$2"

    local _target

    target_ref=""
    __http_require_curl || return 1

    if ! _target="$(curl -fsS "${__HTTP_LIMITS[@]}" -o /dev/null -w '%{redirect_url}' -- "$_url")"; then
        log_error "cannot read $_url"

        return 1
    fi

    target_ref="$_target"
}

##
# http_has_token <url>
#
# Checks whether http_get would send a token to a URL.
#
# Returns:
#   1 when it would not.
#
http_has_token() {
    local http_variable

    __http_find_token "$1" http_variable 2>/dev/null || return 0

    [[ -n "$http_variable" ]]
}

##
# http_decode <text> <result_name>
#
# Replaces every %XX of a part of a URL with its byte.
#
# shellcheck disable=SC2034 # decoded_ref fills the caller's variable
http_decode() {
    local _rest="$1"
    local -n decoded_ref="$2"

    local LC_ALL=C
    local _done=""
    local _byte

    while [[ "$_rest" =~ %([0-9A-Fa-f][0-9A-Fa-f]) ]]; do
        printf -v _byte '%b' "\\x${BASH_REMATCH[1]}"
        _done+="${_rest%%"${BASH_REMATCH[0]}"*}$_byte"
        _rest="${_rest#*"${BASH_REMATCH[0]}"}"
    done

    decoded_ref="$_done$_rest"
}

##
# http_file_name <url> <result_name>
#
# Finds the name of the file that a URL points to: its last part, without a query and percent-decoded. It can hold any
# character, so check it before using it as a path.
#
http_file_name() {
    local _path="${1%%[?#]*}"
    local _result_name="$2"

    http_decode "${_path##*/}" "$_result_name"
}

# Returns 1 when curl is missing (logged).
__http_require_curl() {
    if ! command -v curl >/dev/null 2>&1; then
        log_error "curl is not installed; install it with: sudo apt-get install curl"

        return 1
    fi
}

##
# __http_find_token <url> <result_name>
#
# Fills a variable with the name of the environment variable that holds the token for a URL, or with nothing. Only the
# APIs of GitHub and GitLab get one (D115).
#
# Returns:
#   1 when the token has a line break, which would add a header of its own (logged).
#
# shellcheck disable=SC2034 # name_ref fills the caller's variable
__http_find_token() {
    local _url="$1"
    local -n name_ref="$2"

    local -a _candidates=()
    local _candidate

    name_ref=""

    case "$_url" in
        https://api.github.com/*) _candidates=(MP_GITHUB_TOKEN GITHUB_TOKEN) ;;
        https://gitlab.com/api/*) _candidates=(MP_GITLAB_TOKEN GITLAB_TOKEN) ;;
    esac

    for _candidate in "${_candidates[@]}"; do
        if [[ -z "${!_candidate:-}" ]]; then
            continue
        fi

        if [[ "${!_candidate}" == *[$'\r\n']* ]]; then
            log_error "the token in $_candidate has a line break"

            return 1
        fi

        name_ref="$_candidate"

        return 0
    done
}

##
# __http_split <reply> <headers_name> <body_name>
#
# Splits what `curl -i` printed. Every redirect, retry and proxy adds a block of headers before the body; those of the
# last block count.
#
# Parameters:
#   reply           Output of curl.
#   headers_name    Associative array to fill, reset first: the headers with lowercase names, and STATUS.
#   body_name       Variable to fill with the text after the headers.
#
# shellcheck disable=SC2034 # the namerefs fill the caller's variables
__http_split() {
    local _rest="$1"
    local -n headers_ref="$2"
    local -n text_ref="$3"

    # Lengths in bytes, which is also much faster in a long body.
    local LC_ALL=C
    local _line
    local _length
    local _value

    headers_ref=()

    while [[ "$_rest" == HTTP/* ]]; do
        headers_ref=()
        _length=0

        while IFS= read -r _line; do
            _length=$(( _length + ${#_line} + 1 ))
            _line="${_line%$'\r'}"
            [[ -n "$_line" ]] || break

            if [[ "$_line" =~ ^HTTP/[0-9.]+\ ([0-9]+) ]]; then
                headers_ref[STATUS]="${BASH_REMATCH[1]}"
            elif [[ "$_line" == ?*:* ]]; then
                _value="${_line#*:}"
                _line="${_line%%:*}"
                headers_ref["${_line,,}"]="${_value#"${_value%%[! ]*}"}"
            fi
        done <<< "$_rest"

        _rest="${_rest:_length}"
    done

    text_ref="$_rest"
}

##
# __http_explain <url> <token_variable> <headers_name>
#
# Logs why http_get failed. curl has already logged its own message, which is all there is without a reply.
#
# shellcheck disable=SC2178 # headers_ref is a nameref
__http_explain() {
    local _url="$1"
    local _variable="$2"
    local -n headers_ref="$3"

    local _host="${_url#https://}"
    local _status="${headers_ref[STATUS]:-}"
    local http_until
    local _text

    _host="${_host%%/*}"

    if [[ "$_status" == "401" && -n "$_variable" ]]; then
        log_error "$_host refused the token in $_variable"
    elif [[ "$_status" == @(403|429) ]]; then
        _text="$_host refused the request (HTTP status $_status)"
        __http_limit_end "$3" http_until

        if [[ -n "$http_until" ]]; then
            _text="$_host allows no more requests until $http_until"
        fi

        if [[ -z "$_variable" ]]; then
            case "$_url" in
                https://api.github.com/*) _text+="; a token in MP_GITHUB_TOKEN raises the limit" ;;
                https://gitlab.com/api/*) _text+="; a token in MP_GITLAB_TOKEN raises the limit" ;;
            esac
        fi

        log_error "$_text"
    else
        log_error "cannot read $_url"
    fi
}

# Fills a variable with the local time when the limit of a refused request ends, or with nothing.
# shellcheck disable=SC2034,SC2178 # headers_ref is a nameref, and until_ref fills the caller's variable
__http_limit_end() {
    local -n headers_ref="$1"
    local -n until_ref="$2"

    local _end=""

    until_ref=""

    if [[ "${headers_ref[x-ratelimit-remaining]:-}" == "0" ]]; then
        _end="${headers_ref[x-ratelimit-reset]:-}"
    elif [[ -n "${headers_ref[ratelimit-reset]:-}" ]]; then
        _end="${headers_ref[ratelimit-reset]}"
    elif [[ "${headers_ref[retry-after]:-}" =~ ^[0-9]{1,9}$ ]]; then
        printf -v _end '%(%s)T' -1
        _end=$(( _end + 10#${headers_ref[retry-after]} ))
    fi

    if [[ "$_end" =~ ^[0-9]{1,12}$ ]]; then
        printf -v until_ref '%(%F %H:%M)T' "$_end"
    fi
}
