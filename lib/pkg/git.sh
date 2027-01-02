#!/usr/bin/env bash
#
# Git repositories on any host: their latest release tag, or the latest commit of a branch (D162), and a checkout of it.

if [[ -n "${__MP_PKG_GIT_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_PKG_GIT_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/pkg/apt.sh"

# Seconds that a server gets to list its tags or branches.
readonly __GIT_TIMEOUT=20

##
# git_latest_tag <id> <url> <format> <result_name>
#
# Finds the highest release tag of a repository.
#
# Parameters:
#   id             Module ID, for errors.
#   url            Address of the repository.
#   format         RELEASE_TAG: the tag, with {VERSION} for numbers with dots between them. Any other tag, such as that
#                  of a pre-release, is skipped.
#   result_name    Associative array to fill, reset first:
#                    TAG        The tag.
#                    VERSION    What {VERSION} stands for in it.
#
# Returns:
#   1 when git is missing, the repository cannot be read, or no tag has this format (logged).
#
# shellcheck disable=SC2034 # release_ref fills the caller's array
git_latest_tag() {
    local module_id="$1"
    local _url="$2"
    local _format="$3"
    local -n release_ref="$4"

    local _before="${_format%%"{VERSION}"*}"
    local _after="${_format#*"{VERSION}"}"
    local git_rows
    local _row
    local _tag
    local _version

    release_ref=()
    __git_list "$module_id" "$_url" git_rows --tags --refs --sort=-v:refname || return 1

    # The highest version comes first.
    while IFS= read -r _row; do
        _tag="${_row#*$'\t'refs/tags/}"
        _version="${_tag#"$_before"}"
        _version="${_version%"$_after"}"

        if [[ "$_before$_version$_after" == "$_tag" && "$_version" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
            release_ref[TAG]="$_tag"
            release_ref[VERSION]="$_version"

            return 0
        fi
    done <<< "$git_rows"

    log_error "[$module_id] $_url has no tag like RELEASE_TAG=$_format"

    return 1
}

##
# git_latest_commit <id> <url> <branch> <result_name>
#
# Finds the latest commit of a branch.
#
# Parameters:
#   id             Module ID, for errors.
#   url            Address of the repository.
#   branch         Name of the branch, or empty for the default branch of the repository.
#   result_name    Variable to fill; empty after a failure.
#
# Returns:
#   1 when git is missing, the repository cannot be read, or it has no such branch (logged).
#
# shellcheck disable=SC2034 # commit_ref fills the caller's variable
git_latest_commit() {
    local module_id="$1"
    local _url="$2"
    local _branch="$3"
    local -n commit_ref="$4"

    local _name="${_branch:+refs/heads/$_branch}"
    local git_rows
    local _row

    commit_ref=""
    _name="${_name:-HEAD}"
    __git_list "$module_id" "$_url" git_rows -- "$_name" || return 1

    # Git also lists longer names that end like this one.
    while IFS= read -r _row; do
        if [[ "${_row#*$'\t'}" == "$_name" ]]; then
            commit_ref="${_row%%$'\t'*}"

            return 0
        fi
    done <<< "$git_rows"

    log_error "[$module_id] $_url has no ${_name/#refs\/heads\//branch }"

    return 1
}

##
# git_checkout <id> <url> <ref> <folder>
#
# Fills an empty folder with one commit of a repository, without its history (D165).
#
# Parameters:
#   id        Module ID, for errors.
#   url       Address of the repository.
#   ref       Full name of a tag (refs/tags/<tag>), or a commit. A short name could be that of a tag and of a branch
#             (D166).
#   folder    The folder, which exists.
#
# Returns:
#   1 when a step fails (logged; git says why).
#
git_checkout() {
    local module_id="$1"
    local url="$2"
    local ref="$3"
    local folder="$4"

    log_info "[$module_id] fetching ${ref#refs/tags/} of $url"

    if ! __git_run "$folder" init --quiet; then
        log_error "[$module_id] cannot create a repository in $folder"

        return 1
    fi

    if ! __git_run "$folder" fetch --depth 1 -- "$url" "$ref"; then
        log_error "[$module_id] cannot fetch ${ref#refs/tags/} of $url"

        return 1
    fi

    if ! __git_run "$folder" checkout --quiet --detach FETCH_HEAD; then
        log_error "[$module_id] cannot check out ${ref#refs/tags/} in $folder"

        return 1
    fi
}

# Runs git in a folder: __git_run <folder> <argument>... The variables would make it work on another repository (D167),
# and core.hooksPath keeps the Git hooks of the user out. It never asks, and gives up when the server sends almost
# nothing for a minute.
__git_run() {
    env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_OBJECT_DIRECTORY -u GIT_COMMON_DIR \
        GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=true \
        git -C "$1" -c core.hooksPath=/dev/null -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=60 "${@:2}" \
        </dev/null >&2
}

##
# __git_list <id> <url> <result_name> [option...] [-- <name>]
#
# Lists tags or branches of a repository, as "<commit><TAB><full name>" lines. Never asks for a login, neither in the
# terminal nor in a window: hosts such as GitHub want one when a repository does not exist. A worker of
# source_find_states may run it, so it must not hang either.
#
# Returns:
#   1 when git is missing, or the repository cannot be read (logged; git says why).
#
# shellcheck disable=SC2034 # rows_ref fills the caller's variable
__git_list() {
    local module_id="$1"
    local _url="$2"
    local -n rows_ref="$3"
    shift 3

    local -a _options=()
    local _status=0

    rows_ref=""
    apt_require "$module_id" git || return 1

    while (( $# > 0 )) && [[ "$1" != "--" ]]; do
        _options+=("$1")
        shift
    done

    # In the foreground, so that Ctrl-C also ends git.
    rows_ref="$(GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=true timeout --foreground "$__GIT_TIMEOUT" \
        git ls-remote "${_options[@]}" -- "$_url" "${@:2}" </dev/null)" || _status=$?

    if (( _status == 124 )); then
        log_error "[$module_id] $_url did not answer within $__GIT_TIMEOUT seconds"
    elif (( _status != 0 )); then
        log_error "[$module_id] cannot read the repository $_url"
    fi

    return "$(( _status != 0 ))"
}
