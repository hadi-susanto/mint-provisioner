#!/usr/bin/env bash
#
# Releases of projects on GitHub.

if [[ -n "${__MP_FETCH_GITHUB_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_FETCH_GITHUB_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/fetch/http.sh
source "$MP_LIB/fetch/http.sh"

readonly __GITHUB_API="https://api.github.com"
readonly __GITHUB_WEB="https://github.com"

# jq: the tag of a release, or a failure.
# shellcheck disable=SC2016 # nothing to expand
readonly __GITHUB_TAG='(.tag_name | strings | select(. != "")) // error("no tag")'

##
# github_latest_release <repo> <result_name>
#
# Finds the latest release of a repository and its assets.
#
# Parameters:
#   repo           Repository as <owner>/<name>.
#   result_name    Associative array to fill, reset first:
#                    TAG        Tag of the release.
#                    VERSION    The tag, without a "v" before a digit.
#                    ASSETS     One "<name><TAB><url><TAB><digest>" line per asset. The digest is sha256:<checksum> or
#                               empty.
#
# Returns:
#   1 when there is no release or it cannot be found (logged).
#
# shellcheck disable=SC2034 # release_ref fills the caller's array
github_latest_release() {
    local _repo="$1"
    local -n release_ref="$2"

    local github_reply

    release_ref=()
    http_get_json "$__GITHUB_API/repos/$_repo/releases/latest" \
        "$__GITHUB_TAG, (.assets[] | [.name, .browser_download_url, .digest // \"\"] | @tsv)" github_reply || return 1

    release_ref[TAG]="${github_reply%%$'\n'*}"
    release_ref[VERSION]="$(__github_version "${release_ref[TAG]}")"
    release_ref[ASSETS]=""

    if [[ "$github_reply" == *$'\n'* ]]; then
        release_ref[ASSETS]="${github_reply#*$'\n'}"
    fi
}

##
# github_latest_version <repo> <result_name>
#
# Finds the version of the latest release alone. Without a token it comes from the address of the release page, which
# does not count against the limit of the API (D114).
#
# Parameters:
#   repo           Repository as <owner>/<name>.
#   result_name    Variable to fill; empty after a failure.
#
# Returns:
#   1 when there is no release or it cannot be found (logged).
#
# shellcheck disable=SC2034 # version_ref fills the caller's variable
github_latest_version() {
    local _repo="$1"
    local -n version_ref="$2"

    local _url="$__GITHUB_API/repos/$_repo/releases/latest"
    local github_tag

    version_ref=""

    if http_has_token "$_url"; then
        http_get_json "$_url" "$__GITHUB_TAG" github_tag || return 1
    else
        __github_find_tag "$_repo" github_tag || return 1
    fi

    version_ref="$(__github_version "$github_tag")"
}

##
# __github_find_tag <repo> <result_name>
#
# Reads the tag from the redirect of the page of the latest release. A renamed repository first redirects to the same
# page under its new name.
#
# Returns:
#   1 when there is no release or it cannot be found (logged).
#
__github_find_tag() {
    local _repo="$1"
    local _tag_name="$2"

    local _url="$__GITHUB_WEB/$_repo/releases/latest"
    local github_target
    local _step

    for (( _step = 0; _step <= 3; _step++ )); do
        http_redirect "$_url" github_target || return 1

        case "$github_target" in
            "$__GITHUB_WEB"/*/releases/tag/?*)
                http_decode "${github_target#*/releases/tag/}" "$_tag_name"

                return 0
                ;;
            "$__GITHUB_WEB"/*/releases/latest)
                _url="$github_target"
                ;;
            "$__GITHUB_WEB"/*/releases)
                log_error "$_repo has no release on GitHub"

                return 1
                ;;
            *) break ;;
        esac
    done

    log_error "cannot find the latest release of $_repo on GitHub: unexpected redirect to ${github_target:-nothing}"

    return 1
}

# Prints the version of a tag: without a "v" before a digit.
__github_version() {
    if [[ "$1" == v[0-9]* ]]; then
        printf '%s' "${1#v}"
    else
        printf '%s' "$1"
    fi
}
