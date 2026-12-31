#!/usr/bin/env bash
#
# Runs the scripts a module ships next to its module.conf. A hook is a separate Bash process that starts in the module's
# private work directory (D58), gets its input as environment variables, and never prompts: its stdin is empty (D17).

if [[ -n "${__MP_CORE_HOOKS_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_HOOKS_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/id.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/paths.sh"
# shellcheck source=lib/core/registry.sh
source "$MP_LIB/core/registry.sh"
# shellcheck source=lib/core/lock.sh
source "$MP_LIB/core/lock.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/system.sh"

# Work directory of each module that had one in this run, keyed by module ID.
declare -gA __HOOKS_WORK_DIRS=()

##
# hook_exists <id> <hook>
#
# Parameters:
#   id      Module ID.
#   hook    File name, such as post-install.sh.
#
# Returns:
#   1 when modules/<id>/<hook> is not a regular file.
#
hook_exists() {
    local file="${MP_MODULES:-}/$1/$2"

    [[ -f "$file" && ! -L "$file" ]]
}

##
# hook_env <id> <action> <env_name> [--purge]
#
# Fills the variables every hook of a module gets, and creates the module's work directory on the first call.
# MP_INSTALL_DIR is the folder where the module is installed, also when the variable names another one by now (D130).
# Call it in the shell whose EXIT trap runs hook_cleanup, not in a subshell, or the directory is never deleted.
#
# Parameters:
#   id          Module ID.
#   action      Value of MP_ACTION: install, upgrade, remove, choices, detect or resolve.
#   env_name    Associative array to fill, reset first. Every path in it is absolute. MP_VERSION and MP_DOWNLOAD_DIR
#               are empty; the caller sets them after a download.
#   --purge     Sets MP_PURGE to 1.
#
# Returns:
#   1 when the ID is invalid, the registry entry is broken, the architecture is not known, or a directory is not known
#     or cannot be created.
#   2 when an option is unknown.
#
# shellcheck disable=SC2034 # env_ref fills the caller's array
hook_env() {
    local module_id="$1"
    local _action="$2"
    local -n env_ref="$3"
    shift 3

    local _purge=0
    local hook_architecture
    local hook_install_dir
    local _bin_dir

    env_ref=()

    while (( $# > 0 )); do
        case "$1" in
            --purge) _purge=1 ;;
            *)
                log_error "hook_env: unknown option $1"

                return 2
                ;;
        esac

        shift
    done

    if ! id_is_valid "$module_id"; then
        log_error "invalid module ID: $module_id"

        return 1
    fi

    if [[ -z "${MP_MODULES:-}" ]]; then
        log_error "MP_MODULES is not set"

        return 1
    fi

    system_architecture hook_architecture || return $?
    registry_install_dir "$module_id" hook_install_dir || return $?
    _bin_dir="$(mp_bin_dir)" || return $?
    __hook_make_work_dir "$module_id" || return $?

    env_ref=(
        [MP_ID]="$module_id"
        [MP_ACTION]="$_action"
        [MP_PURGE]="$_purge"
        [MP_VERSION]=""
        [MP_DOWNLOAD_DIR]=""
        [MP_ARCH]="$hook_architecture"
        [MP_LIB]="$(__hook_absolute "$MP_LIB")"
        [MP_MODULE_DIR]="$(__hook_absolute "$MP_MODULES/$module_id")"
        [MP_WORK_DIR]="${__HOOKS_WORK_DIRS[$module_id]}"
        [MP_INSTALL_DIR]="$hook_install_dir"
        [MP_BIN_DIR]="$_bin_dir"
        [MP_SYSTEM_ROOT]="${MP_SYSTEM_ROOT:-}"
    )
}

##
# hook_run <id> <hook> <env_name> [--timeout <seconds>] [--vars] [arg...]
#
# Runs modules/<id>/<hook> with the variables of env_name, in the module's work directory, with an empty stdin. Its
# output is not changed. A module without this hook is a success.
#
# Parameters:
#   id           Module ID.
#   hook         File name, such as post-install.sh.
#   env_name     Associative array filled by hook_env, and by answers_env for the answers.
#   --timeout    Stops the hook and the programs it started after this many seconds.
#   --vars       Adds the variables that the hook sends with mp_set to env_name, as HOOK_<NAME> (D57). Waits until every
#                program that the hook started has closed the descriptor. Not in a subshell, which would lose them.
#   arg          Arguments for the hook; options come before the first one.
#
# Output:
#   Whatever the hook writes to stdout.
#
# Returns:
#   The exit status of the hook, 124 when the timeout stopped it, or 1 when it sent a variable that is not valid
#   (logged).
#
# shellcheck disable=SC2034 # hook_records is read through a nameref
hook_run() {
    local module_id="$1"
    local _hook="$2"
    local _env_name="$3"
    shift 3

    local -a hook_records=()
    local _timeout=""
    local _vars=0
    local _out
    local _status=0

    while [[ "${1:-}" == @(--timeout|--vars) ]]; do
        if [[ "$1" == "--vars" ]]; then
            _vars=1
            shift
            continue
        fi

        _timeout="$2"
        shift 2
    done

    hook_exists "$module_id" "$_hook" || return 0

    if (( ! _vars )); then
        # Closed, or mp_set would write to a descriptor 3 that the caller of mp happens to have open.
        __hook_start "$_hook" "$_env_name" "$_timeout" "$@" 3>&- || _status=$?

        return "$_status"
    fi

    exec {_out}>&1

    # 3>&1 opens MP_VARS_FD (hook-api.sh) on the pipe mapfile reads; the literal 3 is required by Bash. >&"$_out" sends
    # the hook's normal output back to the real stdout. That copy is closed, or a program that the hook leaves running
    # would keep a pipe such as `mp install | tee log` open.
    mapfile -d '' -t hook_records < <(
        exec 3>&1 >&"$_out" {_out}>&-
        __hook_start "$_hook" "$_env_name" "$_timeout" "$@" || _status=$?
        printf '%s\0' "$_status" >&3
    )

    exec {_out}>&-

    __hook_store_vars "$module_id" "$_hook" "$_env_name" hook_records
}

##
# hook_run_step <id> <hook> <env_name>
#
# Runs a hook as one step of a command: with --vars, so its variables reach the later hooks of the module, and with an
# error when it fails.
#
# Parameters:
#   id          Module ID.
#   hook        File name, such as post-install.sh.
#   env_name    As for hook_run.
#
# Returns:
#   1 when the hook fails (logged).
#
hook_run_step() {
    local module_id="$1"
    local _hook="$2"
    local _env_name="$3"

    local _status=0

    hook_run "$module_id" "$_hook" "$_env_name" --vars || _status=$?

    # Ctrl-C while the hook runs sudo reaches only the command behind sudo (see __apt_run), so mp gets the signal here.
    if (( _status == 130 )); then
        kill -INT "$$"
    fi

    if (( _status != 0 )); then
        log_error "[$module_id] $_hook failed with status $_status"

        return 1
    fi
}

##
# hook_cleanup
#
# Deletes every work directory of this run. Never fails, so it can be called from an EXIT trap; a directory that cannot
# be deleted is a warning.
#
hook_cleanup() {
    local module_id

    for module_id in "${!__HOOKS_WORK_DIRS[@]}"; do
        if ! rm -rf -- "${__HOOKS_WORK_DIRS[$module_id]:?}"; then
            log_warn "[$module_id] cannot delete ${__HOOKS_WORK_DIRS[$module_id]}"
        fi
    done

    __HOOKS_WORK_DIRS=()
}

##
# __hook_start <hook> <env_name> <timeout> [arg...]
#
# Runs the hook. The timeout is in seconds, or empty for none.
#
# Returns:
#   The exit status of the hook, or 124 when the timeout stopped it.
#
# shellcheck disable=SC2178 # env_ref is a nameref
__hook_start() {
    local _hook="$1"
    local -n env_ref="$2"
    local _timeout="$3"
    shift 3

    local -a _command=(bash)
    local _status=0

    if [[ -n "$_timeout" ]]; then
        _command=(timeout --kill-after=2 "$_timeout" bash)
    fi

    # Exported in a subshell: as `env NAME=value` arguments, a secret would show in ps.
    (
        # A program that the hook leaves running must not keep the lock of mp.
        lock_release_child

        for _variable in "${!env_ref[@]}"; do
            export "$_variable=${env_ref[$_variable]}"
        done

        cd -- "$MP_WORK_DIR" || exit 1
        exec "${_command[@]}" "$MP_MODULE_DIR/$_hook" "$@" </dev/null
    ) || _status=$?

    # timeout reports 137 instead of 124 when the hook ignored the first signal.
    if [[ -n "$_timeout" ]] && (( _status == 137 )); then
        return 124
    fi

    return "$_status"
}

##
# __hook_store_vars <id> <hook> <env_name> <records_name>
#
# Adds the NAME=value records of a hook to its environment. The last record is the exit status. A value is never logged.
#
# Returns:
#   That exit status, or 1 when it is missing or a name is not valid (logged).
#
# shellcheck disable=SC2034,SC2178 # env_ref fills the caller's array
__hook_store_vars() {
    local module_id="$1"
    local _hook="$2"
    local -n env_ref="$3"
    local -n records_ref="$4"

    local LC_ALL=C
    local _count="${#records_ref[@]}"
    local _record
    local _failed=0

    if (( _count == 0 )) || [[ ! "${records_ref[_count - 1]}" =~ ^[0-9]+$ ]]; then
        log_error "[$module_id] $_hook ended without a status"

        return 1
    fi

    for _record in "${records_ref[@]:0:_count - 1}"; do
        if [[ "$_record" != *=* || ! "${_record%%=*}" =~ ^[A-Z][A-Z0-9_]*$ ]]; then
            log_error "[$module_id] $_hook sent a variable without a valid name; use mp_set"
            _failed=1
            continue
        fi

        env_ref["HOOK_${_record%%=*}"]="${_record#*=}"
    done

    if (( records_ref[_count - 1] != 0 )); then
        return "${records_ref[_count - 1]}"
    fi

    return "$_failed"
}

# Creates the work directory of a module, unless this run already has one.
__hook_make_work_dir() {
    local module_id="$1"

    local dir

    if [[ -n "${__HOOKS_WORK_DIRS[$module_id]:-}" ]]; then
        return 0
    fi

    if ! dir="$(mktemp -d -- "${TMPDIR:-/tmp}/mp-$module_id.XXXXXX")"; then
        log_error "[$module_id] cannot create a work directory"

        return 1
    fi

    __HOOKS_WORK_DIRS[$module_id]="$(__hook_absolute "$dir")"
}

# Prints a path, made absolute from the current directory.
__hook_absolute() {
    if [[ "$1" == /* ]]; then
        printf '%s\n' "$1"
    else
        printf '%s\n' "$PWD/$1"
    fi
}
