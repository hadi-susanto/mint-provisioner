#!/usr/bin/env bash
#
# Releases of HashiCorp products, for RESOLVER=hashicorp.

if [[ -n "${__MP_VENDOR_HASHICORP_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_VENDOR_HASHICORP_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/fetch/http.sh"

readonly __HASHICORP_API="https://api.releases.hashicorp.com/v1/releases"

# jq: the release with the highest version. The newest one may be a fix of an older line (D143).
# shellcheck disable=SC2016 # nothing to expand
readonly __HASHICORP_HIGHEST='[.[] | select((.is_prerelease | not) and (.version | test("^[0-9]+([.][0-9]+)*$")))]
    | max_by(.version | split(".") | map(tonumber)) // error("no release")'

##
# hashicorp_latest_release <id> <product> <architecture> <result_name>
#
# Finds the highest version of a product among its last 20 releases. Prereleases and enterprise builds are left out.
#
# Parameters:
#   id              Module ID, for errors.
#   product         PRODUCT of module.conf, such as vault.
#   architecture    Architecture as system_architecture names it.
#   result_name     Associative array to fill, reset first:
#                     VERSION     The version.
#                     URL         The archive for the architecture.
#                     SUMS_URL    The file with the SHA256 checksums of the release.
#
# Returns:
#   1 when the release cannot be found, or has no archive for the architecture or no checksum (logged).
#
# shellcheck disable=SC2034 # release_ref fills the caller's array
hashicorp_latest_release() {
    local module_id="$1"
    local _product="$2"
    local _architecture="$3"
    local -n release_ref="$4"

    local -a _fields
    local hashicorp_reply

    release_ref=()

    # It becomes a part of the jq program.
    if [[ "$_architecture" != @(amd64|arm64) ]]; then
        log_error "[$module_id] is not available for $_architecture"

        return 1
    fi

    http_get_json "$__HASHICORP_API/$_product?license_class=oss&limit=20" \
        "$__HASHICORP_HIGHEST | .version,
            (first(.builds[] | select(.os == \"linux\" and .arch == \"$_architecture\") | .url) // \"\"),
            .url_shasums // \"\"" hashicorp_reply || return 1

    mapfile -t _fields <<< "$hashicorp_reply"

    if [[ -z "${_fields[1]:-}" ]]; then
        log_error "[$module_id] is not available for $_architecture"

        return 1
    fi

    if [[ -z "${_fields[2]:-}" ]]; then
        log_error "[$module_id] $__HASHICORP_API names no checksum file for ${_fields[0]}"

        return 1
    fi

    release_ref=(
        [VERSION]="${_fields[0]}"
        [URL]="${_fields[1]}"
        [SUMS_URL]="${_fields[2]}"
    )
}
