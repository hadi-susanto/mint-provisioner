#!/usr/bin/env bash
#
# Launchpad PPAs, added as ordinary APT repositories (apt-repo.sh). add-apt-repository is not used: Linux Mint has its
# own, which cannot skip the update and hides failures (D83).

if [[ -n "${__MP_PKG_PPA_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_PKG_PPA_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/jq.sh
source "$MP_LIB/core/jq.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/system.sh"
# shellcheck source=/dev/null
source "$MP_LIB/pkg/apt.sh"
# shellcheck source=lib/pkg/apt-repo.sh
source "$MP_LIB/pkg/apt-repo.sh"

##
# ppa_add <id> <ppa> <work_dir> <record_name>
#
# Adds a PPA for the Ubuntu release of the system. Its files are those of apt_repo_add, so apt_repo_check, apt_repo_undo
# and apt_repo_remove work for it too.
#
# Parameters:
#   id             Module ID.
#   ppa            PPA as owner/name.
#   work_dir       Work directory of the module.
#   record_name    Associative array that gets APT_SOURCE and APT_KEY, unless the user already has the PPA.
#
# Returns:
#   1 when the PPA does not exist, does not support the release, or cannot be added (logged).
#
ppa_add() {
    local module_id="$1"
    local _ppa="$2"
    local _work_dir="$3"
    local _record_name="$4"

    local _url="https://ppa.launchpadcontent.net/$_ppa/ubuntu"
    local ppa_codename
    local ppa_fingerprint
    local -A ppa_config

    if [[ ! "$_ppa" =~ ^[a-z0-9][a-z0-9.+-]*/[A-Za-z0-9][A-Za-z0-9._+-]*$ ]]; then
        log_error "[$module_id] not a PPA in the form owner/name: $_ppa"

        return 1
    fi

    apt_require "$module_id" curl || return $?
    jq_require "PPAs" --id "$module_id" || return $?
    ubuntu_codename ppa_codename || return $?
    __ppa_fingerprint "$module_id" "$_ppa" ppa_fingerprint || return $?

    if ! curl -fsSL -- "$_url/dists/$ppa_codename/InRelease" >/dev/null; then
        log_error "[$module_id] the PPA $_ppa has no packages for Ubuntu $ppa_codename, or cannot be reached"

        return 1
    fi

    # shellcheck disable=SC2034 # read through the nameref of apt_repo_add
    ppa_config=(
        [REPO_URL]="$_url"
        [REPO_SUITE]="$ppa_codename"
        [REPO_COMPONENT]=main
        [REPO_KEY_URL]="https://keyserver.ubuntu.com/pks/lookup?op=get&options=mr&search=0x$ppa_fingerprint"
        [REPO_KEY_FINGERPRINT]="$ppa_fingerprint"
    )

    apt_repo_add "$module_id" ppa_config "$_work_dir" "$_record_name"
}

# Asks Launchpad for the fingerprint of the key that signs a PPA.
# shellcheck disable=SC2034 # result_ref fills the caller's variable
__ppa_fingerprint() {
    local module_id="$1"
    local _ppa="$2"
    local -n result_ref="$3"

    local _url="https://api.launchpad.net/1.0/~${_ppa%%/*}/+archive/ubuntu/${_ppa#*/}"
    local _program='if .private then "private" else .signing_key_fingerprint // "" end'
    local _reply
    local _fingerprint

    result_ref=""

    if ! _reply="$(curl -fsSL -- "$_url")"; then
        log_error "[$module_id] cannot find the PPA $_ppa on Launchpad"

        return 1
    fi

    if ! _fingerprint="$(jq -r "$_program" <<< "$_reply" 2>/dev/null)"; then
        log_error "[$module_id] cannot read the reply of Launchpad for the PPA $_ppa"

        return 1
    fi

    if [[ "$_fingerprint" == "private" ]]; then
        log_error "[$module_id] the PPA $_ppa is private"

        return 1
    fi

    if [[ ! "$_fingerprint" =~ ^[0-9A-F]{40}$ ]]; then
        log_error "[$module_id] Launchpad has no signing key for the PPA $_ppa"

        return 1
    fi

    result_ref="$_fingerprint"
}
