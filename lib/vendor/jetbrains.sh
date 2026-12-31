#!/usr/bin/env bash
#
# Releases of JetBrains products, for RESOLVER=jetbrains.

if [[ -n "${__MP_VENDOR_JETBRAINS_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_VENDOR_JETBRAINS_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/fetch/http.sh"

readonly __JETBRAINS_API="https://data.services.jetbrains.com/products/releases"

##
# jetbrains_latest_release <id> <product> <architecture> <result_name>
#
# Finds the latest release of a product. EAP builds are left out (D138).
#
# Parameters:
#   id              Module ID, for errors.
#   product         PRODUCT of module.conf, a product code such as IIU.
#   architecture    Architecture as system_architecture names it.
#   result_name     Associative array to fill, reset first:
#                     VERSION     The version.
#                     URL         The archive for the architecture.
#                     SUMS_URL    The file with its SHA256 checksum.
#
# Returns:
#   1 when the release cannot be found, or has no archive for the architecture or no checksum (logged).
#
# shellcheck disable=SC2034 # release_ref fills the caller's array
jetbrains_latest_release() {
    local module_id="$1"
    local _product="$2"
    local _architecture="$3"
    local -n release_ref="$4"

    local -a _fields
    local _download
    local jetbrains_reply

    release_ref=()

    case "$_architecture" in
        amd64) _download=linux ;;
        arm64) _download=linuxARM64 ;;
        *)
            log_error "[$module_id] is not available for $_architecture"

            return 1
            ;;
    esac

    # The reply has one product, which may be under another code: IU gives IIU. An unknown code gives {} and status 200.
    http_get_json "$__JETBRAINS_API?code=$_product&latest=true&type=release" \
        "(first(.[]) | .[0]) // error(\"no release\") | (.version // error(\"no version\")),
            (.downloads.$_download | .link // \"\", .checksumLink // \"\")" jetbrains_reply || return 1

    mapfile -t _fields <<< "$jetbrains_reply"

    if [[ -z "${_fields[1]:-}" ]]; then
        log_error "[$module_id] is not available for $_architecture"

        return 1
    fi

    if [[ -z "${_fields[2]:-}" ]]; then
        log_error "[$module_id] $__JETBRAINS_API names no checksum file for ${_fields[0]}"

        return 1
    fi

    release_ref=(
        [VERSION]="${_fields[0]}"
        [URL]="${_fields[1]}"
        [SUMS_URL]="${_fields[2]}"
    )
}
