#!/usr/bin/env bash
#
# Releases of projects on gitlab.com.

if [[ -n "${__MP_FETCH_GITLAB_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_FETCH_GITLAB_LOADED=1

# shellcheck source=lib/fetch/http.sh
source "$MP_LIB/fetch/http.sh"

readonly __GITLAB_API="https://gitlab.com/api/v4"

##
# gitlab_latest_release <project> <result_name>
#
# Finds the latest release of a project and its assets.
#
# Parameters:
#   project        Project path, such as <group>/<project>.
#   result_name    Associative array to fill, as for github_latest_release. The name of an asset is that of the file in
#                  its URL, because GitLab lets a project write any title. The digest is always empty.
#
# Returns:
#   1 when there is no release or it cannot be found (logged).
#
# shellcheck disable=SC2034 # release_ref fills the caller's array
gitlab_latest_release() {
    local _project="$1"
    local -n release_ref="$2"

    local -a _lines
    local gitlab_reply
    local gitlab_name
    local _url

    release_ref=()
    http_get_json "$__GITLAB_API/projects/${_project//\//%2F}/releases/permalink/latest" \
        '((.tag_name | strings | select(. != "")) // error("no tag")),
            (.assets.links[] | .direct_asset_url // .url)' gitlab_reply || return 1

    mapfile -t _lines <<< "$gitlab_reply"
    release_ref[TAG]="${_lines[0]}"
    release_ref[VERSION]="${_lines[0]}"
    release_ref[ASSETS]=""

    if [[ "${_lines[0]}" == v[0-9]* ]]; then
        release_ref[VERSION]="${_lines[0]#v}"
    fi

    for _url in "${_lines[@]:1}"; do
        http_file_name "$_url" gitlab_name
        release_ref[ASSETS]+="${release_ref[ASSETS]:+$'\n'}$gitlab_name"$'\t'"$_url"$'\t'
    done
}
