#!/usr/bin/env bash
#
# Finds the installed and the latest version of modules, by their SOURCE, and downloads their files. This is the only
# library that knows which sources exist, so commands never name one. A new source is a library and one line in each
# `case` here.

if [[ -n "${__MP_DISPATCH_SOURCE_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_DISPATCH_SOURCE_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/color.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/hooks.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/lock.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/module.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/registry.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/system.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/paths.sh"
# shellcheck source=/dev/null
source "$MP_LIB/fetch/checksum.sh"
# shellcheck source=/dev/null
source "$MP_LIB/fetch/download.sh"
# shellcheck source=/dev/null
source "$MP_LIB/fetch/github.sh"
# shellcheck source=/dev/null
source "$MP_LIB/fetch/gitlab.sh"
# shellcheck source=/dev/null
source "$MP_LIB/fetch/http.sh"
# shellcheck source=/dev/null
source "$MP_LIB/fetch/pypi.sh"
# shellcheck source=/dev/null
source "$MP_LIB/pkg/apt.sh"
# shellcheck source=/dev/null
source "$MP_LIB/pkg/dpkg.sh"
# shellcheck source=/dev/null
source "$MP_LIB/pkg/git.sh"
# shellcheck source=/dev/null
source "$MP_LIB/vendor/hashicorp.sh"
# shellcheck source=/dev/null
source "$MP_LIB/vendor/jetbrains.sh"
# shellcheck source=/dev/null
source "$MP_LIB/vendor/resolve-hook.sh"
# shellcheck source=/dev/null
source "$MP_LIB/dispatch/strategy.sh"
# shellcheck source=/dev/null
source "$MP_LIB/dispatch/detect.sh"

# Most lookups that may run at the same time, and how many do by default (D32).
# shellcheck disable=SC2034 # commands check their --jobs with it
readonly SOURCE_MAX_JOBS=16
readonly __SOURCE_JOBS=6

# Results of source_find_states; see there.
declare -gA SOURCE_STATE=()
declare -gA SOURCE_INSTALLED=()
declare -gA SOURCE_RECORDED=()
declare -gA SOURCE_LATEST=()

# Results of source_resolve, keyed by <id>.<KEY>; see there.
declare -gA SOURCE_RELEASE=()

# Recorded packages of the modules of the current source_find_states call, newline-joined, keyed by module ID.
declare -gA __SOURCE_PACKAGES=()

# Process IDs and work directory of the lookups that are running, for source_cleanup.
declare -ga __SOURCE_WORKERS=()
declare -g __SOURCE_WORK_DIR=""

# 1 while the terminal shows the progress line.
declare -g __SOURCE_PROGRESS=0

# 1 when this run already warned about old package lists.
declare -g __SOURCE_WARNED=0

##
# source_find_states <ids_name> [--jobs <n>]
#
# Finds out which modules have a newer version. Takes all modules in one call, so that those of one kind are looked up
# together (D113), and those that need the network at the same time (D32). Changes nothing and never uses sudo; warns
# once when the package lists are old. Call it in the shell whose EXIT trap runs source_cleanup and hook_cleanup, and
# which has an INT trap that exits.
#
# Parameters:
#   ids_name    Indexed array of valid modules that module_load_all, resolve_targets or resolve_recorded has loaded.
#   --jobs      Most network lookups at the same time, from 1 to SOURCE_MAX_JOBS.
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
#   SOURCE_RECORDED     The recorded version, or empty. It is another one when the module was upgraded without mp.
#   SOURCE_LATEST       The latest version, or empty.
#
# Returns:
#   1 when a module has the state error. Every module is checked.
#   2 when an option is unknown or has no value.
#
# shellcheck disable=SC2034,SC2178 # callers read the results; ids_ref is a nameref
source_find_states() {
    local -n ids_ref="$1"
    shift

    local -a _packages=()
    local -a _found=()
    local -a _recorded=()
    local -a _apt=()
    local -a _network=()
    local _jobs="$__SOURCE_JOBS"
    local module_id

    while (( $# > 0 )); do
        if [[ "$1" != "--jobs" || $# -lt 2 ]]; then
            log_error "source_find_states: unknown option or missing value: $1"

            return 2
        fi

        _jobs="$2"
        shift 2
    done

    SOURCE_STATE=()
    SOURCE_INSTALLED=()
    SOURCE_RECORDED=()
    SOURCE_LATEST=()
    __SOURCE_PACKAGES=()

    for module_id in "${ids_ref[@]}"; do
        SOURCE_INSTALLED[$module_id]=""
        SOURCE_RECORDED[$module_id]=""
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
            external)
                if __source_prepare_hook "$module_id"; then
                    _network+=("$module_id")
                else
                    SOURCE_STATE[$module_id]=error
                fi
                ;;
            *) _network+=("$module_id") ;;
        esac
    done

    __source_compare_apt "${_apt[@]}"
    __source_compare_network "$_jobs" "${_network[@]}"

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
# source_latest <id> <config_name> <registry_name> <result_name>
#
# Finds the latest version of a module whose source needs the network. Not for native, ppa and apt:
# source_find_states looks those up together with __source_compare_apt, because one apt-cache call for all packages is
# much faster than one for each module (D113). It runs in a worker, whose folders of hook_env nobody deletes, so
# source_find_states calls hook_env before. A later source is one more line here.
#
# Parameters:
#   id               Module ID, for errors.
#   config_name      Associative array filled by module_load.
#   registry_name    Associative array filled by registry_load.
#   result_name      Variable to fill.
#
# Returns:
#   1 when the version cannot be found (logged).
#
# shellcheck disable=SC2034 # registry_ref is for later sources, and result_ref fills the caller's variable
source_latest() {
    local module_id="$1"
    local -n config_ref="$2"
    local -n registry_ref="$3"
    local -n result_ref="$4"

    local -A latest_release=()
    local found_version=""
    local _status=0

    result_ref=""

    case "${config_ref[SOURCE]}" in
        github)
            github_latest_version "${config_ref[REPOSITORY]}" found_version || _status=1
            ;;
        gitlab)
            gitlab_latest_release "${config_ref[REPOSITORY]}" latest_release || _status=1
            found_version="${latest_release[VERSION]:-}"
            ;;
        external)
            __source_find_external "$module_id" "$2" latest_release || _status=1
            found_version="${latest_release[VERSION]:-}"
            ;;
        pypi | git)
            __source_find_ref "$module_id" "$2" latest_release || _status=1
            found_version="${latest_release[VERSION]:-}"
            ;;
        *)
            # An APT source never gets here (see above).
            log_error "source_latest: unexpected source ${config_ref[SOURCE]}"
            _status=1
            ;;
    esac

    if (( _status != 0 )); then
        log_error "[$module_id] cannot find the latest version"

        return 1
    fi

    result_ref="$found_version"
}

##
# source_needs_resolve <id>
#
# Checks whether source_resolve has to find the version of a module, and its files, before the confirmation. For native,
# ppa and apt, APT does that later.
#
# Parameters:
#   id    ID of a module that module_load_all or resolve_load has loaded.
#
# Returns:
#   1 when it does not.
#
source_needs_resolve() {
    [[ "${MODULE_SOURCE[$1]}" != @(native|ppa|apt) ]]
}

##
# source_resolve <id> <config_name>
#
# Finds the latest version and the files that installing it downloads, and keeps them for source_download, so that it
# takes what the user confirmed. Also checks what would otherwise fail after the confirmation: that aria2c or git is
# installed, and that the strategy can install the file. Changes nothing. A source whose files APT downloads has none.
#
# Parameters:
#   id             Module ID.
#   config_name    Associative array filled by module_load, with the placeholders replaced except {VERSION}.
#
# Results (library-owned; callers must not modify them):
#   SOURCE_RELEASE    Keyed by <id>.<KEY>. The entries of this module are replaced; it has none for an APT source and
#                     after a failure. The keys are:
#                       VERSION                                  The version.
#                       URL, FILE, CHECKSUM                      The asset for the architecture of the system (D125),
#                                                                its file name, and its SHA256 or SHA512 checksum or
#                                                                nothing.
#                       EXTRA_URL, EXTRA_FILE, EXTRA_CHECKSUM    The same for further files, newline-joined in one
#                                                                order.
#                       REQUIREMENT                              For the strategy venv, instead of the files: what pip
#                                                                has to install for this version.
#                       REF                                      For the strategy git, instead of the files: the full
#                                                                name of the tag, or the commit (D166).
#
# Returns:
#   1 when the version or a file cannot be found, there is none for this architecture, or it cannot be installed
#     (logged).
#
# shellcheck disable=SC2178 # _found is an array only in source_find_states
source_resolve() {
    local module_id="$1"
    local -n config_ref="$2"

    # shellcheck disable=SC2034 # filled and read through namerefs
    local -A source_release
    local resolve_asset
    local resolve_sums
    local _key
    local _found=1

    for _key in VERSION URL FILE CHECKSUM EXTRA_URL EXTRA_FILE EXTRA_CHECKSUM REQUIREMENT REF; do
        unset 'SOURCE_RELEASE[$module_id.$_key]'
    done

    case "${config_ref[SOURCE]}" in
        native | ppa | apt) return 0 ;;
        pypi | git)
            __source_resolve_ref "$module_id" "$2"

            return $?
            ;;
    esac

    download_require "$module_id" || return 1

    if [[ "${config_ref[SOURCE]}" == "external" ]]; then
        __source_resolve_external "$module_id" "$2"

        return $?
    fi

    __source_find_keys "$module_id" "$2" resolve_asset resolve_sums || return 1

    # mp install shows nothing else until the plan, and a slow server takes a while.
    log_info "[$module_id] looking up the latest release"

    case "${config_ref[SOURCE]}" in
        github) github_latest_release "${config_ref[REPOSITORY]}" source_release || _found=0 ;;
        gitlab) gitlab_latest_release "${config_ref[REPOSITORY]}" source_release || _found=0 ;;
    esac

    if (( ! _found )); then
        log_error "[$module_id] cannot find the latest version"

        return 1
    fi

    __source_fill_files "$module_id" "$2" source_release "$resolve_asset" "$resolve_sums"
}

##
# source_download <id> <config_name>
#
# Downloads and verifies the files that source_resolve found, into the cache. A pypi or git module has none, because pip
# or git fetches what it needs, and for an APT source this does nothing. A file that is complete there already is not
# downloaded again when it has a checksum. After a failure, the files stay for the next run (D26).
#
# Parameters:
#   id             ID of a module after source_resolve.
#   config_name    Associative array filled by module_load. It gets VERSION, DOWNLOAD_DIR and DOWNLOAD_FILE, the path of
#                  the asset; for pypi and git, VERSION and REQUIREMENT or REF. module.conf cannot have these keys.
#
# Returns:
#   1 when a file cannot be downloaded or has another checksum (logged).
#
# shellcheck disable=SC2034 # config_ref fills the caller's array
source_download() {
    local module_id="$1"
    local -n config_ref="$2"

    local -a _urls
    local -a _files
    local -a _sums
    local -a _more
    local -a _resume
    local _version="${SOURCE_RELEASE[$module_id.VERSION]:-}"
    local _dir
    local _index

    if [[ -z "$_version" ]]; then
        return 0
    fi

    if [[ -n "${SOURCE_RELEASE[$module_id.REQUIREMENT]:-}" ]]; then
        config_ref[VERSION]="$_version"
        config_ref[REQUIREMENT]="${SOURCE_RELEASE[$module_id.REQUIREMENT]}"

        return 0
    fi

    if [[ -n "${SOURCE_RELEASE[$module_id.REF]:-}" ]]; then
        config_ref[VERSION]="$_version"
        config_ref[REF]="${SOURCE_RELEASE[$module_id.REF]}"

        return 0
    fi

    _urls=("${SOURCE_RELEASE[$module_id.URL]}")
    _files=("${SOURCE_RELEASE[$module_id.FILE]}")
    _sums=("${SOURCE_RELEASE[$module_id.CHECKSUM]}")

    if [[ -n "${SOURCE_RELEASE[$module_id.EXTRA_URL]:-}" ]]; then
        mapfile -t _more <<< "${SOURCE_RELEASE[$module_id.EXTRA_URL]}"
        _urls+=("${_more[@]}")
        mapfile -t _more <<< "${SOURCE_RELEASE[$module_id.EXTRA_FILE]}"
        _files+=("${_more[@]}")
        mapfile -t _more <<< "${SOURCE_RELEASE[$module_id.EXTRA_CHECKSUM]}"
        _sums+=("${_more[@]}")
    fi

    # A tag may hold a slash.
    _dir="$(mp_cache_dir)" || return 1
    _dir+="/$module_id/${_version//\//_}"

    if ! mkdir -p -- "$_dir"; then
        log_error "[$module_id] cannot create $_dir"

        return 1
    fi

    for _index in "${!_files[@]}"; do
        _resume=()

        if [[ -n "${_sums[_index]}" ]]; then
            _resume=(--resume)
        fi

        download_file "$module_id" "${_urls[_index]}" "$_dir" "${_files[_index]}" "${_resume[@]}" || return 1

        if [[ -n "${_sums[_index]}" ]] && ! checksum_verify "$_dir/${_files[_index]}" "${_sums[_index]}"; then
            log_error "[$module_id] the download of ${_files[_index]} is not what the project published"

            return 1
        fi
    done

    config_ref[VERSION]="$_version"
    config_ref[DOWNLOAD_DIR]="$_dir"
    config_ref[DOWNLOAD_FILE]="$_dir/${_files[0]}"
}

##
# source_delete_download <id>
#
# Deletes the downloads of a module, also those of other versions that an earlier run left. Never fails: the module is
# installed by then, so a file that cannot be deleted is a warning.
#
# Parameters:
#   id    Module ID.
#
source_delete_download() {
    local module_id="$1"

    local dir

    dir="$(mp_cache_dir)" || return 0
    dir+="/${module_id:?}"

    if ! rm -rf -- "$dir"; then
        log_warn "[$module_id] cannot delete $dir"
    fi
}

##
# source_cleanup
#
# Stops the lookups of source_find_states and deletes their files. Never fails, so it can be called from an EXIT trap.
# A curl that is still running ends by its time limit.
#
source_cleanup() {
    __source_clear_progress

    if (( ${#__SOURCE_WORKERS[@]} > 0 )); then
        # The braces hide the message of Bash about a stopped job.
        {
            kill "${__SOURCE_WORKERS[@]}" || true
            wait "${__SOURCE_WORKERS[@]}" || true
        } 2>/dev/null

        __SOURCE_WORKERS=()
    fi

    if [[ -n "$__SOURCE_WORK_DIR" ]]; then
        rm -rf -- "${__SOURCE_WORK_DIR:?}" || log_warn "cannot delete $__SOURCE_WORK_DIR"
        __SOURCE_WORK_DIR=""
    fi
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

# Creates the folder in which the resolve.sh of a module runs in a worker, so that hook_cleanup of this shell deletes
# it. Returns 1 when that fails (logged).
# shellcheck disable=SC2034 # filled through a nameref, and not needed here
__source_prepare_hook() {
    local module_id="$1"

    local -A hook_folder_env

    if hook_exists "$module_id" resolve.sh; then
        hook_env "$module_id" resolve hook_folder_env || return 1
    fi
}

# Reads the registry entry of a module into __SOURCE_PACKAGES and SOURCE_RECORDED. Returns 1 when the state is known
# already.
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
    SOURCE_RECORDED[$module_id]="${registry[VERSION]:-}"
}

# Checks that a recorded module is still installed. Returns 1 when that already decides its state; otherwise the state
# stays unset until the lookup.
__source_detect() {
    local module_id="$1"

    local status=0

    detect_module "$module_id" || status=$?

    if (( status == 1 )); then
        SOURCE_STATE[$module_id]=missing

        return 1
    fi

    if (( status != 0 )); then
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

##
# __source_compare_network <jobs> [<id>...]
#
# Fills the results of installed modules whose latest version comes from the network. A version that differs from the
# recorded one is newer, also when it looks older (D29), and so is any version when none is recorded. A .deb that APT
# upgraded to the latest version is up to date, although the record is old, unless the module has a post-install.sh.
#
# shellcheck disable=SC2034 # callers read the results, and registry is read through namerefs
__source_compare_network() {
    local jobs="$1"
    shift

    local -A registry
    local module_id
    local latest
    local index=0

    if (( $# == 0 )); then
        return 0
    fi

    if ! __source_run_workers "$jobs" "$@"; then
        for module_id in "$@"; do
            SOURCE_STATE[$module_id]=error
        done

        source_cleanup

        return 0
    fi

    # In the order of the modules, whatever finished first.
    for module_id in "$@"; do
        SOURCE_INSTALLED[$module_id]="${SOURCE_RECORDED[$module_id]}"
        cat -- "$__SOURCE_WORK_DIR/log.$index" >&2 2>/dev/null || true

        if [[ ! -s "$__SOURCE_WORK_DIR/result.$index" ]]; then
            SOURCE_STATE[$module_id]=error

            if [[ ! -s "$__SOURCE_WORK_DIR/log.$index" ]]; then
                log_error "[$module_id] the lookup of the latest version ended without a result"
            fi
        else
            latest="$(< "$__SOURCE_WORK_DIR/result.$index")"
            SOURCE_LATEST[$module_id]="$latest"
            SOURCE_STATE[$module_id]=outdated

            if registry_load "$module_id" registry && strategy_has_version "$module_id" registry "$latest"; then
                SOURCE_STATE[$module_id]=up-to-date
                SOURCE_INSTALLED[$module_id]="$latest"
            fi
        fi

        index=$(( index + 1 ))
    done

    source_cleanup
}

##
# __source_run_workers <jobs> <id>...
#
# Looks up the latest versions with several processes, and waits for them. The one with the index i in the list goes to
# result.<i> in __SOURCE_WORK_DIR, and its messages to log.<i>. Call source_cleanup afterwards.
#
# Returns:
#   1 when the lookups cannot be started (logged).
#
__source_run_workers() {
    local jobs="$1"
    shift

    local pipe
    local progress
    local finished=0
    local index

    if ! __SOURCE_WORK_DIR="$(mktemp -d -- "${TMPDIR:-/tmp}/mp-source.XXXXXX")" \
        || ! printf '0\n' > "$__SOURCE_WORK_DIR/next" || ! mkfifo -- "$__SOURCE_WORK_DIR/progress"; then
        log_error "cannot create a work directory for the version checks"

        return 1
    fi

    # Opened for both directions first, so that no side waits for the other one.
    exec {pipe}<> "$__SOURCE_WORK_DIR/progress"

    for (( index = 0; index < jobs && index < $#; index++ )); do
        __source_work "$pipe" "$@" </dev/null &
        __SOURCE_WORKERS+=("$!")
    done

    # The end of this one comes when the last worker has ended, also when one of them dies.
    exec {progress}< "$__SOURCE_WORK_DIR/progress"
    exec {pipe}>&-

    if [[ -t 2 ]]; then
        __SOURCE_PROGRESS=1
        printf '\rchecking versions: 0/%s' "$#" >&2
    fi

    while read -r -u "$progress" _; do
        finished=$(( finished + 1 ))

        if (( __SOURCE_PROGRESS )); then
            printf '\rchecking versions: %s/%s' "$finished" "$#" >&2
        fi
    done

    exec {progress}<&-
    wait "${__SOURCE_WORKERS[@]}" || true
    __SOURCE_WORKERS=()
    __source_clear_progress
}

# Deletes the progress line, if there is one.
__source_clear_progress() {
    if (( __SOURCE_PROGRESS )); then
        __SOURCE_PROGRESS=0
        printf '\r\e[K' >&2 || true
    fi
}

##
# __source_work <pipe> <id>...
#
# One worker: looks up modules until none is left, and writes a line to the pipe after each one.
#
# shellcheck disable=SC2034 # the arrays are filled and read through namerefs
__source_work() {
    local pipe="$1"
    shift

    local -a ids=("$@")
    local -A config
    local -A registry
    local index
    local module_id
    local work_latest

    # A curl that outlives the run must not keep the lock of mp.
    lock_release_child
    exec >&"$pipe" {pipe}>&-

    # The messages go to a file first, and to the terminal later.
    if color_enabled 2; then
        export FORCE_COLOR=1
    fi

    while true; do
        index="$(__source_take)" || return 1
        (( index < ${#ids[@]} )) || return 0
        module_id="${ids[index]}"

        if module_load "$module_id" config && registry_load "$module_id" registry \
            && source_latest "$module_id" config registry work_latest; then
            printf '%s\n' "$work_latest" > "$__SOURCE_WORK_DIR/result.$index"
        fi 2> "$__SOURCE_WORK_DIR/log.$index"

        printf '\n'
    done
}

# Prints the index of the next module that no worker has taken. Returns 1 when that fails.
__source_take() {
    local queue
    local index

    exec {queue}<> "$__SOURCE_WORK_DIR/next"
    flock "$queue" || return 1
    read -r index < "$__SOURCE_WORK_DIR/next" || return 1
    printf '%s\n' "$(( index + 1 ))" > "$__SOURCE_WORK_DIR/next" || return 1
    printf '%s\n' "$index"
}

##
# __source_find_ref <id> <config_name> <release_name>
#
# Finds the latest version of a pypi or git module.
#
# Parameters:
#   id              Module ID, for errors.
#   config_name     Associative array filled by module_load.
#   release_name    Associative array to fill, reset first: VERSION, and for git REF: refs/tags/<tag>, or the commit.
#
# Returns:
#   1 when it cannot be found (logged).
#
# shellcheck disable=SC2034,SC2178 # config_ref is a nameref, and release_ref fills the caller's array
__source_find_ref() {
    local module_id="$1"
    local -n config_ref="$2"
    local -n release_ref="$3"

    local -A git_release=()
    local found_value
    local _package

    release_ref=()

    if [[ "${config_ref[SOURCE]}" == "pypi" ]]; then
        # The first package is the application (D158). Its extras are not a part of the name.
        _package="${config_ref[PIP_PACKAGE]%%$'\n'*}"
        pypi_latest_version "${_package%%[*}" found_value || return 1
        release_ref[VERSION]="$found_value"
    elif [[ -n "${config_ref[RELEASE_TAG]:-}" ]]; then
        git_latest_tag "$module_id" "${config_ref[REPOSITORY_URL]}" "${config_ref[RELEASE_TAG]}" git_release || return 1
        release_ref[VERSION]="${git_release[VERSION]}"
        release_ref[REF]="refs/tags/${git_release[TAG]}"
    else
        git_latest_commit "$module_id" "${config_ref[REPOSITORY_URL]}" "${config_ref[BRANCH]:-}" found_value || return 1
        release_ref[VERSION]="$found_value"
        release_ref[REF]="$found_value"
    fi
}

##
# __source_resolve_ref <id> <config_name>
#
# Does the work of source_resolve for pypi and git, whose files pip or git fetches. A branch gives the commit and not
# its name, so they install what the user confirmed (D101).
#
# Returns:
#   1 when the version cannot be found (logged).
#
# shellcheck disable=SC2178 # config_ref is a nameref
__source_resolve_ref() {
    local module_id="$1"
    local -n config_ref="$2"

    local -A ref_release=()
    local _package="${config_ref[PIP_PACKAGE]:-}"
    local _tag

    log_info "[$module_id] looking up the latest release"

    if ! __source_find_ref "$module_id" "$2" ref_release; then
        log_error "[$module_id] cannot find the latest version"

        return 1
    fi

    SOURCE_RELEASE[$module_id.VERSION]="${ref_release[VERSION]}"
    _package="${_package%%$'\n'*}"

    if [[ "${config_ref[SOURCE]}" == "pypi" ]]; then
        SOURCE_RELEASE[$module_id.REQUIREMENT]="$_package==${ref_release[VERSION]}"
    elif [[ "${config_ref[STRATEGY]}" == "venv" ]]; then
        # pip takes the name of a tag.
        _tag="${ref_release[REF]#refs/tags/}"
        SOURCE_RELEASE[$module_id.REQUIREMENT]="$_package @ git+${config_ref[REPOSITORY_URL]}@$_tag"
    else
        SOURCE_RELEASE[$module_id.REF]="${ref_release[REF]}"
    fi
}

##
# __source_find_keys <id> <config_name> <asset_name> <sums_name>
#
# Fills two variables with the keys of module.conf that name the asset and the sums file for the architecture of the
# system. The second one is empty when the module has no sums file.
#
# Returns:
#   1 when the module has no asset for it (logged).
#
# shellcheck disable=SC2034,SC2178 # config_ref is a nameref, and the others fill the caller's variables
__source_find_keys() {
    local module_id="$1"
    local -n config_ref="$2"
    local -n asset_ref="$3"
    local -n sums_ref="$4"

    local source_architecture
    local _key

    system_architecture source_architecture || return 1
    asset_ref=""
    sums_ref=""

    case "$source_architecture" in
        amd64) asset_ref=ASSET ;;
        arm64) asset_ref=ASSET_ARM64 ;;
    esac

    if [[ -z "$asset_ref" || -z "${config_ref[$asset_ref]:-}" ]]; then
        log_error "[$module_id] is not available for $source_architecture"

        return 1
    fi

    # Most projects have one sums file for all architectures.
    for _key in "SHA256_$asset_ref" SHA256_ASSET; do
        if [[ -n "${config_ref[$_key]:-}" ]]; then
            sums_ref="$_key"

            return 0
        fi
    done
}

##
# __source_find_external <id> <config_name> <release_name>
#
# Finds the latest release of a SOURCE=external module, with its RESOLVER or its resolve.sh, and checks what they found.
# A new resolver is a library, a value in schema.sh and one line here.
#
# Parameters:
#   id              Module ID, for errors.
#   config_name     Associative array filled by module_load.
#   release_name    Associative array to fill, reset first: VERSION, URL, and at most one of SHA256, SHA512 and
#                   SUMS_URL.
#
# Returns:
#   1 when the release cannot be found, or a value is not valid (logged).
#
# shellcheck disable=SC2178 # config_ref is a nameref
__source_find_external() {
    local module_id="$1"
    local -n config_ref="$2"
    local _release_name="$3"

    local source_architecture

    system_architecture source_architecture || return 1

    case "${config_ref[RESOLVER]:-}" in
        jetbrains)
            jetbrains_latest_release "$module_id" "${config_ref[PRODUCT]}" "$source_architecture" \
                "$_release_name" || return 1
            ;;
        hashicorp)
            hashicorp_latest_release "$module_id" "${config_ref[PRODUCT]}" "$source_architecture" \
                "$_release_name" || return 1
            ;;
        *) resolve_hook_latest_release "$module_id" "$_release_name" || return 1 ;;
    esac

    __source_check_external "$module_id" "$_release_name"
}

# Checks the values of a release that __source_find_external found: __source_check_external <id> <release_name>. Returns
# 1 when one is not valid (logged).
# shellcheck disable=SC2178 # release_ref is a nameref
__source_check_external() {
    local module_id="$1"
    local -n release_ref="$2"

    local LC_ALL=C
    local _key
    local _digits

    # It becomes a folder in the cache.
    if [[ ! "${release_ref[VERSION]}" =~ ^[A-Za-z0-9][A-Za-z0-9._+~-]*$ ]]; then
        log_error "[$module_id] the latest release has a VERSION that is not valid"

        return 1
    fi

    for _key in URL SUMS_URL; do
        if [[ -n "${release_ref[$_key]:-}" && ! "${release_ref[$_key]}" =~ ^https://[^[:space:][:cntrl:]]+$ ]]; then
            log_error "[$module_id] the $_key of ${release_ref[VERSION]} is not a https:// address"

            return 1
        fi
    done

    for _key in SHA256 SHA512; do
        _digits=64

        if [[ "$_key" == "SHA512" ]]; then
            _digits=128
        fi

        if [[ -n "${release_ref[$_key]:-}" && ! "${release_ref[$_key]}" =~ ^[0-9A-Fa-f]{$_digits}$ ]]; then
            log_error "[$module_id] the $_key of ${release_ref[VERSION]} does not have $_digits hexadecimal digits"

            return 1
        fi
    done
}

##
# __source_resolve_external <id> <config_name>
#
# Does the work of source_resolve for SOURCE=external.
#
# Returns:
#   1 when the release or its checksum cannot be found, or the strategy cannot install the file (logged).
#
# shellcheck disable=SC2178 # config_ref is a nameref
__source_resolve_external() {
    local module_id="$1"
    local -n config_ref="$2"

    local -A external_release=()
    local external_file
    local external_sum
    local sums_text

    log_info "[$module_id] looking up the latest release"

    if ! __source_find_external "$module_id" "$2" external_release; then
        log_error "[$module_id] cannot find the latest version"

        return 1
    fi

    http_file_name "${external_release[URL]}" external_file

    if ! __source_is_file_name "$external_file"; then
        log_error "[$module_id] ${external_release[URL]} does not end in a file name"

        return 1
    fi

    strategy_check_file "$module_id" "${config_ref[STRATEGY]}" "$external_file" || return 1
    external_sum="${external_release[SHA256]:-${external_release[SHA512]:-}}"
    external_sum="${external_sum,,}"

    if [[ -n "${external_release[SUMS_URL]:-}" ]]; then
        if ! http_get "${external_release[SUMS_URL]}" sums_text; then
            log_error "[$module_id] cannot read the checksums in ${external_release[SUMS_URL]}"

            return 1
        fi

        if ! checksum_from_sums "$sums_text" "$external_file" external_sum; then
            log_error "[$module_id] ${external_release[SUMS_URL]} has no checksum of $external_file"

            return 1
        fi
    fi

    if [[ -z "$external_sum" ]]; then
        log_warn "[$module_id] $external_file: no checksum published"
    fi

    SOURCE_RELEASE[$module_id.VERSION]="${external_release[VERSION]}"
    SOURCE_RELEASE[$module_id.URL]="${external_release[URL]}"
    SOURCE_RELEASE[$module_id.FILE]="$external_file"
    SOURCE_RELEASE[$module_id.CHECKSUM]="$external_sum"
}

# Checks that a text from the network can be a file in the cache: __source_is_file_name <text>. Returns 1 when not.
__source_is_file_name() {
    [[ -n "$1" && "$1" != @(.|..) && "$1" != *[/[:cntrl:]]* ]]
}

##
# __source_fill_files <id> <config_name> <release_name> <asset_key> <sums_key>
#
# Finds the assets of a release and their checksums, and fills SOURCE_RELEASE.
#
# Returns:
#   1 when a file or a checksum that the module relies on cannot be found, or the strategy cannot install the asset
#     (logged).
#
# shellcheck disable=SC2034,SC2153,SC2178 # the namerefs read and fill the caller's arrays
__source_fill_files() {
    local module_id="$1"
    local -n config_ref="$2"
    local -n release_ref="$3"
    local _release_name="$3"
    local _asset_key="$4"
    local _sums_key="$5"

    # The asset comes first, then the extra files.
    local -a asset_globs=("${config_ref[$_asset_key]}")
    local -a _files=()
    local -a _urls=()
    local -a _sums=()
    local -a found_asset
    local sums_text=""
    local found_sum
    local _key="$_asset_key"
    local _index
    local _unchecked=0

    if [[ -n "${config_ref[ASSET_EXTRA]:-}" ]]; then
        mapfile -t -O 1 asset_globs <<< "${config_ref[ASSET_EXTRA]}"
    fi

    for _index in "${!asset_globs[@]}"; do
        __source_match_asset "$module_id" "$_key" "${asset_globs[_index]}" "$_release_name" found_asset || return 1
        _files+=("${found_asset[0]}")
        _urls+=("${found_asset[1]}")
        _sums+=("${found_asset[2]}")
        _key=ASSET_EXTRA

        if [[ -z "${found_asset[2]}" ]]; then
            _unchecked=1
        fi
    done

    strategy_check_file "$module_id" "${config_ref[STRATEGY]}" "${_files[0]}" || return 1

    # Not read when GitHub has every checksum itself.
    if [[ -n "$_sums_key" ]] && (( _unchecked )); then
        __source_match_asset "$module_id" "$_sums_key" "${config_ref[$_sums_key]}" "$_release_name" found_asset \
            || return 1

        if ! http_get "${found_asset[1]}" sums_text; then
            log_error "[$module_id] cannot read the checksums in ${found_asset[0]}"

            return 1
        fi
    fi

    for _index in "${!_files[@]}"; do
        if [[ -n "${_sums[_index]}" ]]; then
            continue
        fi

        if checksum_from_sums "$sums_text" "${_files[_index]}" found_sum; then
            _sums[_index]="$found_sum"
        elif [[ -n "$_sums_key" ]] && (( _index == 0 )); then
            log_error "[$module_id] ${found_asset[0]} has no checksum of ${_files[0]}"

            return 1
        else
            log_warn "[$module_id] ${_files[_index]}: no checksum published"
        fi
    done

    SOURCE_RELEASE[$module_id.VERSION]="${release_ref[VERSION]}"
    SOURCE_RELEASE[$module_id.URL]="${_urls[0]}"
    SOURCE_RELEASE[$module_id.FILE]="${_files[0]}"
    SOURCE_RELEASE[$module_id.CHECKSUM]="${_sums[0]}"

    if (( ${#_files[@]} > 1 )); then
        local IFS=$'\n'
        SOURCE_RELEASE[$module_id.EXTRA_URL]="${_urls[*]:1}"
        SOURCE_RELEASE[$module_id.EXTRA_FILE]="${_files[*]:1}"
        SOURCE_RELEASE[$module_id.EXTRA_CHECKSUM]="${_sums[*]:1}"
    fi
}

##
# __source_match_asset <id> <key> <glob> <release_name> <result_name>
#
# Finds the one asset of a release that a glob matches (D27).
#
# Parameters:
#   id              Module ID, for errors.
#   key             Key of module.conf that has the glob, for errors.
#   glob            Glob for the file name, which may contain {VERSION}.
#   release_name    Associative array filled by github_latest_release or gitlab_latest_release.
#   result_name     Indexed array to fill, reset first: file name, URL, and SHA256 checksum or nothing.
#
# Returns:
#   1 when no asset or more than one matches, or its name cannot be a file name (logged).
#
# shellcheck disable=SC2034,SC2178 # release_ref is a nameref, and match_ref fills the caller's array
__source_match_asset() {
    local module_id="$1"
    local _key="$2"
    local _glob="$3"
    local -n release_ref="$4"
    local -n match_ref="$5"

    local -a _all=()
    local -a _matches=()
    local _version="${release_ref[VERSION]}"
    local _pattern
    local _char
    local _name
    local _url
    local _digest
    local found_names

    match_ref=()

    # The version is text, not a part of the glob.
    # shellcheck disable=SC1003 # a backslash, not an escaped quote
    for _char in '\' '*' '?' '[' ']' '(' ')' '|'; do
        _version="${_version//"$_char"/"\\$_char"}"
    done

    _pattern="${_glob//"{VERSION}"/"$_version"}"

    while IFS=$'\t' read -r _name _url _digest; do
        [[ -n "$_url" ]] || continue
        _all+=("$_name")

        # shellcheck disable=SC2053 # a glob
        if [[ "$_name" == $_pattern ]]; then
            _matches+=("$_name")
            match_ref=("$_name" "$_url" "")

            if [[ "$_digest" =~ ^sha256:([0-9a-f]{64})$ ]]; then
                match_ref[2]="${BASH_REMATCH[1]}"
            fi
        fi
    done <<< "${release_ref[ASSETS]}"

    if (( ${#_matches[@]} == 0 )); then
        match_ref=()
        __source_join_names found_names "${_all[@]}"
        log_error "[$module_id] $_key=$_glob matches no asset of the release ${release_ref[TAG]}, which has:" \
            "${found_names:-none}"

        return 1
    fi

    if (( ${#_matches[@]} > 1 )); then
        match_ref=()
        __source_join_names found_names "${_matches[@]}"
        log_error "[$module_id] $_key=$_glob matches ${#_matches[@]} assets of the release ${release_ref[TAG]}:" \
            "$found_names"

        return 1
    fi

    if ! __source_is_file_name "${match_ref[0]}"; then
        log_error "[$module_id] the release ${release_ref[TAG]} has an asset whose name is not a file name"
        match_ref=()

        return 1
    fi
}

# Joins the first 20 names for a message: __source_join_names <result_name> [<name>...]
# shellcheck disable=SC2034,SC2178 # list_ref fills the caller's variable
__source_join_names() {
    local -n list_ref="$1"
    shift

    local _list=""

    if (( $# > 0 )); then
        printf -v _list '%s, ' "${@:1:20}"
        _list="${_list%, }"
    fi

    if (( $# > 20 )); then
        _list+=" and $(( $# - 20 )) more"
    fi

    list_ref="$_list"
}
