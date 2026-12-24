#!/usr/bin/env bash
#
# Runs the scripts a module ships next to its module.conf. A hook is a separate Bash process that starts in the module's
# private work directory (D58), gets its input as environment variables, and never prompts: its stdin is empty (D17).

if [[ -n "${__MP_CORE_HOOKS_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_HOOKS_LOADED=1

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/id.sh
source "$MP_LIB/core/id.sh"
# shellcheck source=lib/core/paths.sh
source "$MP_LIB/core/paths.sh"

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
    local hook_file="${MP_MODULES:-}/$1/$2"

    [[ -f "$hook_file" && ! -L "$hook_file" ]]
}

##
# hook_env <id> <action> <env_name> [--purge]
#
# Fills the variables every hook of a module gets, and creates the module's work directory on the first call. Call it
# in the shell whose EXIT trap runs hook_cleanup, not in a subshell, or the directory is never deleted.
#
# Parameters:
#   id          Module ID.
#   action      Value of MP_ACTION: install, remove, choices or detect.
#   env_name    Associative array to fill, reset first. Every path in it is absolute.
#   --purge     Sets MP_PURGE to 1.
#
# Returns:
#   1 when the ID is invalid, or a directory is not known or cannot be created.
#   2 when an option is unknown.
#
# shellcheck disable=SC2034 # hook_env_ref fills the caller's array
hook_env() {
    local hook_id="$1"
    local hook_action="$2"
    local -n hook_env_ref="$3"
    shift 3

    local hook_purge=0
    local hook_install_dir
    local hook_bin_dir

    hook_env_ref=()

    while (( $# > 0 )); do
        case "$1" in
            --purge) hook_purge=1 ;;
            *)
                log_error "hook_env: unknown option $1"

                return 2
                ;;
        esac

        shift
    done

    if ! id_is_valid "$hook_id"; then
        log_error "invalid module ID: $hook_id"

        return 1
    fi

    if [[ -z "${MP_MODULES:-}" ]]; then
        log_error "MP_MODULES is not set"

        return 1
    fi

    hook_install_dir="$(mp_install_dir)" || return $?
    hook_bin_dir="$(mp_bin_dir)" || return $?
    __hook_make_work_dir "$hook_id" || return $?

    hook_env_ref=(
        [MP_ID]="$hook_id"
        [MP_ACTION]="$hook_action"
        [MP_PURGE]="$hook_purge"
        [MP_LIB]="$(__hook_absolute "$MP_LIB")"
        [MP_MODULE_DIR]="$(__hook_absolute "$MP_MODULES/$hook_id")"
        [MP_WORK_DIR]="${__HOOKS_WORK_DIRS[$hook_id]}"
        [MP_INSTALL_DIR]="$hook_install_dir"
        [MP_BIN_DIR]="$hook_bin_dir"
        [MP_SYSTEM_ROOT]="${MP_SYSTEM_ROOT:-}"
    )
}

##
# hook_run <id> <hook> <env_name> [--timeout <seconds>] [arg...]
#
# Runs modules/<id>/<hook> with the variables of env_name, in the module's work directory, with an empty stdin. Its
# output is not changed. A module without this hook is a success.
#
# Parameters:
#   id           Module ID.
#   hook         File name, such as post-install.sh.
#   env_name     Associative array filled by hook_env, and by answers_env for the answers.
#   --timeout    Stops the hook and the programs it started after this many seconds; only before the first arg.
#   arg          Arguments for the hook.
#
# Output:
#   Whatever the hook writes to stdout.
#
# Returns:
#   The exit status of the hook, or 124 when the timeout stopped it.
#
hook_run() {
    local hook_id="$1"
    local hook_name="$2"
    local -n hook_run_env_ref="$3"
    shift 3

    local -a hook_command=(bash)
    local hook_timeout=0
    local hook_status=0

    if [[ "${1:-}" == "--timeout" ]]; then
        hook_timeout=1
        hook_command=(timeout --kill-after=2 "$2" bash)
        shift 2
    fi

    hook_exists "$hook_id" "$hook_name" || return 0

    # Exported in a subshell: as `env NAME=value` arguments, a secret would show in ps.
    (
        for hook_variable in "${!hook_run_env_ref[@]}"; do
            export "$hook_variable=${hook_run_env_ref[$hook_variable]}"
        done

        cd -- "$MP_WORK_DIR" || exit 1
        exec "${hook_command[@]}" "$MP_MODULE_DIR/$hook_name" "$@" </dev/null
    ) || hook_status=$?

    # timeout reports 137 instead of 124 when the hook ignored the first signal.
    if (( hook_timeout && hook_status == 137 )); then
        return 124
    fi

    return "$hook_status"
}

##
# hook_cleanup
#
# Deletes every work directory of this run. Never fails, so it can be called from an EXIT trap; a directory that cannot
# be deleted is a warning.
#
hook_cleanup() {
    local hook_id

    for hook_id in "${!__HOOKS_WORK_DIRS[@]}"; do
        if ! rm -rf -- "${__HOOKS_WORK_DIRS[$hook_id]:?}"; then
            log_warn "[$hook_id] cannot delete ${__HOOKS_WORK_DIRS[$hook_id]}"
        fi
    done

    __HOOKS_WORK_DIRS=()
}

# Creates the work directory of a module, unless this run already has one.
__hook_make_work_dir() {
    local hook_id="$1"

    local hook_dir

    if [[ -n "${__HOOKS_WORK_DIRS[$hook_id]:-}" ]]; then
        return 0
    fi

    if ! hook_dir="$(mktemp -d -- "${TMPDIR:-/tmp}/mp-$hook_id.XXXXXX")"; then
        log_error "[$hook_id] cannot create a work directory"

        return 1
    fi

    __HOOKS_WORK_DIRS[$hook_id]="$(__hook_absolute "$hook_dir")"
}

# Prints a path, made absolute from the current directory.
__hook_absolute() {
    if [[ "$1" == /* ]]; then
        printf '%s\n' "$1"
    else
        printf '%s\n' "$PWD/$1"
    fi
}
