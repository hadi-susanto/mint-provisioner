#!/usr/bin/env bash
#
# Finds the installed and the latest version of modules, by their SOURCE. This is the only library that knows which
# sources exist, so commands never name one. A new source is a library and one line in each `case` here.

if [[ -n "${__MP_DISPATCH_SOURCE_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_DISPATCH_SOURCE_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/module.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/registry.sh"
# shellcheck source=lib/pkg/apt.sh
source "$MP_LIB/pkg/apt.sh"
# shellcheck source=/dev/null
source "$MP_LIB/pkg/dpkg.sh"
# shellcheck source=/dev/null
source "$MP_LIB/dispatch/strategy.sh"
# shellcheck source=lib/dispatch/detect.sh
source "$MP_LIB/dispatch/detect.sh"

# Results of source_find_states; see there.
declare -gA SOURCE_STATE=()
declare -gA SOURCE_INSTALLED=()
declare -gA SOURCE_LATEST=()

# Recorded packages of the modules of the current source_find_states call, newline-joined, keyed by module ID.
declare -gA __SOURCE_PACKAGES=()

# 1 when this run already warned about old package lists.
declare -g __SOURCE_WARNED=0

##
# source_check <id> <source>
#
# Checks that a source exists already. Not needed any more once all of them do (04), because module_load refuses unknown
# ones.
#
# Parameters:
#   id        Module ID, for errors.
#   source    Value of SOURCE.
#
# Returns:
#   1 when the source is not supported yet (logged).
#
source_check() {
    case "$2" in
        native | ppa | apt) ;;
        *)
            log_error "[$1] source $2 is not supported yet"

            return 1
            ;;
    esac
}

##
# source_find_states <ids_name>
#
# Finds out which modules have a newer version. Takes all modules in one call, so that those of one kind are looked up
# together (D113). Changes nothing and never uses sudo; warns once when the package lists are old. Call it in the shell
# whose EXIT trap runs hook_cleanup.
#
# Parameters:
#   ids_name    Indexed array of valid modules that module_load_all, resolve_targets or resolve_recorded has loaded.
#
# Results (library-owned, reset first, keyed by module ID; callers must not modify them):
#   SOURCE_STATE        up-to-date
#                       outdated     There is a newer version.
#                       held         There is one, but the module is on hold (D123, logged with the command that ends
#                                    the hold).
#                       missing      Not recorded, or not installed any more.
#                       error        The registry entry is broken, the strategy changed (D98), or a version cannot be
#                                    found (logged).
#   SOURCE_INSTALLED    The installed version, or empty.
#   SOURCE_LATEST       The latest version, or empty.
#
# Returns:
#   1 when a module has the state error. Every module is checked.
#
# shellcheck disable=SC2034,SC2178 # callers read the results; ids_ref is a nameref
source_find_states() {
    local -n ids_ref="$1"

    local -a _packages=()
    local -a _found=()
    local -a _recorded=()
    local -a _apt=()
    local module_id

    SOURCE_STATE=()
    SOURCE_INSTALLED=()
    SOURCE_LATEST=()
    __SOURCE_PACKAGES=()

    for module_id in "${ids_ref[@]}"; do
        SOURCE_INSTALLED[$module_id]=""
        SOURCE_LATEST[$module_id]=""

        if __source_read_record "$module_id"; then
            _recorded+=("$module_id")

            if [[ -n "${__SOURCE_PACKAGES[$module_id]}" ]]; then
                mapfile -t _found <<< "${__SOURCE_PACKAGES[$module_id]}"
                _packages+=("${_found[@]}")
            fi
        fi
    done

    # After a failure every package is asked for on its own, which reports the module.
    dpkg_load "${_packages[@]}" || true

    for module_id in "${_recorded[@]}"; do
        __source_detect "$module_id" || continue

        case "${MODULE_SOURCE[$module_id]}" in
            native | ppa | apt) _apt+=("$module_id") ;;
        esac
    done

    __source_compare_apt "${_apt[@]}"

    for module_id in "${_recorded[@]}"; do
        if [[ "${SOURCE_STATE[$module_id]}" == "outdated" ]]; then
            __source_check_hold "$module_id" || SOURCE_STATE[$module_id]=error
        fi
    done

    # What is installed later must not be answered from here.
    dpkg_forget

    for module_id in "${ids_ref[@]}"; do
        [[ "${SOURCE_STATE[$module_id]}" != "error" ]] || return 1
    done
}

##
# source_needs_refresh <ids_name>
#
# Checks whether the data on disk that source_find_states would use is too old: for APT sources, package lists of more
# than 7 days. Changes nothing.
#
# Parameters:
#   ids_name    As for source_find_states.
#
# Returns:
#   1 when it is not, or no recorded module uses such data.
#
# shellcheck disable=SC2178 # ids_ref is a nameref
source_needs_refresh() {
    local -n ids_ref="$1"

    local module_id

    for module_id in "${ids_ref[@]}"; do
        case "${MODULE_SOURCE[$module_id]}" in
            native | ppa | apt) ;;
            *) continue ;;
        esac

        if registry_exists "$module_id"; then
            apt_lists_old

            return $?
        fi
    done

    return 1
}

##
# source_refresh
#
# Updates the data that source_needs_refresh checks: the package lists of APT, with sudo. For a command that upgrades
# modules (D120). A failure is only a warning.
#
source_refresh() {
    apt_update_if_needed
}

##
# source_explain_missing <id> <text_name>
#
# Describes a module with the state "missing", and names the command that installs it. An installed.sh can find a module
# that mp did not install; mp install skips it without --force. Call it in the shell whose EXIT trap runs hook_cleanup.
#
# Parameters:
#   id           Module ID.
#   text_name    Variable to fill, for a message that starts with [<id>].
#
# Returns:
#   1 when it cannot be found out whether the module is installed (logged).
#
# shellcheck disable=SC2034 # text_ref fills the caller's variable
source_explain_missing() {
    local module_id="$1"
    local -n text_ref="$2"

    local _status=0

    text_ref="is not installed; 'mp install $module_id' installs it"

    # A recorded module is missing only when it was not detected.
    if registry_exists "$module_id"; then
        return 0
    fi

    detect_module "$module_id" || _status=$?
    (( _status <= 1 )) || return 1

    if (( _status == 0 )); then
        text_ref="was not installed by mp; 'mp install --force $module_id' installs it with mp"
    fi
}

# Reads the registry entry of a module into __SOURCE_PACKAGES. Returns 1 when the state is known already.
__source_read_record() {
    local module_id="$1"

    # shellcheck disable=SC2034 # filled and read through namerefs
    local -A registry

    if ! registry_exists "$module_id"; then
        SOURCE_STATE[$module_id]=missing

        return 1
    fi

    if ! registry_load "$module_id" registry || ! strategy_check_change "$module_id" registry; then
        SOURCE_STATE[$module_id]=error

        return 1
    fi

    __SOURCE_PACKAGES[$module_id]="${registry[PACKAGE]:-}"
}

# Checks that a recorded module is still installed and its source is supported. Returns 1 when that already decides its
# state; otherwise the state stays unset until the lookup.
__source_detect() {
    local module_id="$1"

    local status=0

    detect_module "$module_id" || status=$?

    if (( status == 1 )); then
        SOURCE_STATE[$module_id]=missing

        return 1
    fi

    if (( status != 0 )) || ! source_check "$module_id" "${MODULE_SOURCE[$module_id]}"; then
        SOURCE_STATE[$module_id]=error

        return 1
    fi
}

# Gives an outdated module that is on hold the state "held" (D123). Returns 1 when its entry cannot be read (logged).
# shellcheck disable=SC2034 # registry is filled and read through namerefs, and callers read SOURCE_STATE
__source_check_hold() {
    local module_id="$1"

    local -A registry

    registry_load "$module_id" registry || return 1

    if strategy_held registry; then
        SOURCE_STATE[$module_id]=held
        log_info "[$module_id] is on hold, so it is not upgraded; end the hold with: mp unhold $module_id"
    fi
}

# Fills the results of installed modules with an APT source, with one lookup for all: __source_compare_apt <id>...
# shellcheck disable=SC2034 # candidates is filled and read through namerefs, and callers read SOURCE_STATE
__source_compare_apt() {
    local -A candidates
    local -a packages=()
    local -a found
    local module_id

    if (( $# == 0 )); then
        return 0
    fi

    if (( ! __SOURCE_WARNED )) && apt_lists_old; then
        __SOURCE_WARNED=1
        log_warn "the APT package lists are more than 7 days old, so newer versions may be missing; update them with:" \
            "sudo apt-get update"
    fi

    for module_id in "$@"; do
        if [[ -n "${__SOURCE_PACKAGES[$module_id]}" ]]; then
            mapfile -t found <<< "${__SOURCE_PACKAGES[$module_id]}"
            packages+=("${found[@]}")
        fi
    done

    if ! apt_candidates candidates "${packages[@]}"; then
        for module_id in "$@"; do
            SOURCE_STATE[$module_id]=error
        done

        return 0
    fi

    for module_id in "$@"; do
        __source_compare_packages "$module_id" candidates || SOURCE_STATE[$module_id]=error
    done
}

##
# __source_compare_packages <id> <candidates_name>
#
# Compares the recorded packages of a module with their candidates. The versions of the first package are the result,
# unless another one has a newer candidate: then those of the first outdated one. A package that is not installed is
# ignored; only installed.sh can find a module without it.
#
# Returns:
#   1 when a version cannot be found, or no package is installed (logged).
#
# shellcheck disable=SC2034,SC2178 # callers read the results; candidates_ref is a nameref
__source_compare_packages() {
    local module_id="$1"
    local -n candidates_ref="$2"

    local -a _packages
    local source_version
    local _package
    local _latest
    local _status
    local _state=""

    mapfile -t _packages <<< "${__SOURCE_PACKAGES[$module_id]}"

    for _package in "${_packages[@]}"; do
        [[ -n "$_package" ]] || continue
        _status=0
        dpkg_version "$_package" source_version || _status=$?
        (( _status != 1 )) || continue
        (( _status == 0 )) || return 1

        _latest="${candidates_ref[$_package]:-}"

        if [[ -z "$_latest" ]]; then
            log_error "[$module_id] APT has no version of package $_package to install"
            SOURCE_INSTALLED[$module_id]="$source_version"
            SOURCE_LATEST[$module_id]=""

            return 1
        fi

        if [[ -z "$_state" ]]; then
            _state=up-to-date
            SOURCE_INSTALLED[$module_id]="$source_version"
            SOURCE_LATEST[$module_id]="$_latest"
        fi

        dpkg_newer "$_latest" "$source_version" || continue

        if [[ "$_state" == "up-to-date" ]]; then
            _state=outdated
            SOURCE_INSTALLED[$module_id]="$source_version"
            SOURCE_LATEST[$module_id]="$_latest"
        fi
    done

    if [[ -z "$_state" ]]; then
        log_error "[$module_id] none of the recorded packages is installed"

        return 1
    fi

    SOURCE_STATE[$module_id]="$_state"
}
