#!/usr/bin/env bash
#
# Runs resolve.sh, the hook of a SOURCE=external module without a RESOLVER, which finds the latest release itself.

if [[ -n "${__MP_VENDOR_RESOLVE_HOOK_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_VENDOR_RESOLVE_HOOK_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/conf.sh"
# shellcheck source=lib/core/hooks.sh
source "$MP_LIB/core/hooks.sh"

# Seconds. http_get takes less for a server that does not answer, so its own error is shown.
readonly __RESOLVE_HOOK_TIMEOUT=60

##
# resolve_hook_latest_release <id> <result_name>
#
# Runs modules/<id>/resolve.sh and reads what it prints as data (D34). It gets no answers, because a version check has
# none. Call it in the shell whose EXIT trap runs hook_cleanup; in a worker, call hook_env before the worker starts.
#
# Parameters:
#   id             Module ID.
#   result_name    Associative array to fill, reset first: VERSION, URL, and SHA256 or SHA512 when the hook printed one.
#
# Returns:
#   1 when the hook is missing, fails, takes too long or does not print a release (logged).
#
# shellcheck disable=SC2034 # the arrays are filled and read through namerefs
resolve_hook_latest_release() {
    local module_id="$1"
    local _result_name="$2"
    local -n release_ref="$2"

    local -a resolve_keys=(VERSION URL SHA256 SHA512)
    local -a resolve_repeatable=()
    local -A resolve_env
    local _output
    local _key
    local _status=0

    release_ref=()

    if ! hook_exists "$module_id" resolve.sh; then
        log_error "[$module_id] SOURCE=external needs a RESOLVER, or a resolve.sh in the module"

        return 1
    fi

    hook_env "$module_id" resolve resolve_env || return 1
    _output="${resolve_env[MP_WORK_DIR]}/resolve.out"
    hook_run "$module_id" resolve.sh resolve_env --timeout "$__RESOLVE_HOOK_TIMEOUT" > "$_output" || _status=$?

    if (( _status == 124 )); then
        log_error "[$module_id] resolve.sh took longer than $__RESOLVE_HOOK_TIMEOUT seconds"

        return 1
    fi

    if (( _status != 0 )); then
        log_error "[$module_id] resolve.sh failed with status $_status"

        return 1
    fi

    if ! conf_read "$_output" "$_result_name" resolve_keys resolve_repeatable; then
        log_error "[$module_id] resolve.sh must print only VERSION, URL, and SHA256 or SHA512; messages go to stderr"

        return 1
    fi

    for _key in VERSION URL; do
        if [[ -z "${release_ref[$_key]:-}" ]]; then
            log_error "[$module_id] resolve.sh printed no $_key"
            release_ref=()

            return 1
        fi
    done

    if [[ -n "${release_ref[SHA256]:-}" && -n "${release_ref[SHA512]:-}" ]]; then
        log_error "[$module_id] resolve.sh printed SHA256 and SHA512; only one is allowed"
        release_ref=()

        return 1
    fi
}
