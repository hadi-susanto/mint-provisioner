#!/usr/bin/env bash
set -euo pipefail

# mp remove: removes what mp install recorded. Everything that can be known before the system changes is checked and
# shown first (D90); after the confirmation, a module that fails does not stop the others (D24) and stays recorded, so a
# second run can finish it.

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/category.sh
source "$MP_LIB/core/category.sh"
# shellcheck source=lib/core/module.sh
source "$MP_LIB/core/module.sh"
# shellcheck source=lib/core/resolver.sh
source "$MP_LIB/core/resolver.sh"
# shellcheck source=lib/core/registry.sh
source "$MP_LIB/core/registry.sh"
# shellcheck source=lib/core/hooks.sh
source "$MP_LIB/core/hooks.sh"
# shellcheck source=lib/core/answers.sh
source "$MP_LIB/core/answers.sh"
# shellcheck source=lib/core/prompt.sh
source "$MP_LIB/core/prompt.sh"
# shellcheck source=lib/core/lock.sh
source "$MP_LIB/core/lock.sh"
# shellcheck source=lib/core/sudo.sh
source "$MP_LIB/core/sudo.sh"
# shellcheck source=lib/core/purge.sh
source "$MP_LIB/core/purge.sh"
# shellcheck source=lib/core/report.sh
source "$MP_LIB/core/report.sh"
# shellcheck source=lib/core/table.sh
source "$MP_LIB/core/table.sh"
# shellcheck source=lib/dispatch/strategy.sh
source "$MP_LIB/dispatch/strategy.sh"

# Module that is being removed, for the EXIT trap; empty between two modules.
declare -g __REMOVE_ID=""

# Rows of the plan, as filled by strategy_remove_plan, with those of the hooks and purge paths added.
declare -gA __REMOVE_ROWS=()

# The purge paths of the plan and the module of each: two arrays, because a path may hold any character.
declare -ga __REMOVE_PATHS=()
declare -ga __REMOVE_PATH_IDS=()

##
# __parse_args <options_name> <args_name> [arg...]
#
# Stores the switches in options[HELP], options[YES], options[SILENT] (--non-interactive) and options[PURGE] (1 or 0),
# and the targets in args.
#
# Returns:
#   2 on an unknown option.
#
# shellcheck disable=SC2034,SC2153 # the namerefs fill the caller's arrays
__parse_args() {
    local -n options_ref="$1"
    local -n args_ref="$2"
    shift 2

    options_ref=(
        [HELP]=0
        [YES]=0
        [SILENT]=0
        [PURGE]=0
    )

    args_ref=()

    while (( $# > 0 )); do
        case "$1" in
            -h | --help)
                options_ref[HELP]=1
                ;;
            -y | --yes)
                options_ref[YES]=1
                ;;
            --non-interactive)
                options_ref[SILENT]=1
                ;;
            --purge)
                options_ref[PURGE]=1
                ;;
            -*)
                log_error "Unknown option: $1. Run 'mp help remove' for usage."

                return 2
                ;;
            *)
                args_ref+=("$1")
                ;;
        esac

        shift
    done
}

# Returns 2 when there is no target.
# shellcheck disable=SC2178 # args_ref is a nameref
__validate_options() {
    local -n args_ref="$1"

    if (( ${#args_ref[@]} == 0 )); then
        log_error "No module given. Run 'mp help remove' for usage."

        return 2
    fi
}

# Runs from the EXIT trap, also after Ctrl-C in the middle of a module. Nothing is undone: the module is still recorded.
__cleanup() {
    trap '' INT

    if [[ -n "$__REMOVE_ID" ]]; then
        log_warn "[$__REMOVE_ID] interrupted; run the same command again to finish"
    fi

    sudo_stop
    hook_cleanup
}

##
# __find_recorded <ids_name> <recorded_name>
#
# Keeps the modules that mp installed, and warns about the others: mp removes only what it recorded (D15).
#
# shellcheck disable=SC2034,SC2178 # recorded_ref fills the caller's array
__find_recorded() {
    local -n ids_ref="$1"
    local -n recorded_ref="$2"

    local module_id

    recorded_ref=()

    for module_id in "${ids_ref[@]}"; do
        if registry_exists "$module_id"; then
            recorded_ref+=("$module_id")
        else
            log_warn "[$module_id] was not installed by mp, so there is nothing to remove"
        fi
    done
}

##
# __load_modules <recorded_name> <invalid_name> <loaded_name>
#
# Loads the modules that the catalog still has. The others are removed from their registry entry alone (D64).
#
# Returns:
#   1 when a module is in the catalog but broken (logged): its hooks and purge paths may matter (D91).
#
# shellcheck disable=SC2034,SC2178 # load_catalog is read through a nameref
__load_modules() {
    local -n recorded_ref="$1"
    local _invalid_name="$2"
    local _loaded_name="$3"

    local -a load_catalog=()
    local module_id

    for module_id in "${recorded_ref[@]}"; do
        if module_exists "$module_id"; then
            load_catalog+=("$module_id")
        fi
    done

    resolve_load load_catalog "$_invalid_name" "$_loaded_name"
}

# Adds the KEEP_PATH files of a module to the plan. They survive an upgrade, so the user may expect that here too.
# Returns 1 when the module or its registry entry cannot be read (logged).
__plan_kept() {
    local module_id="$1"

    local -A kept_config
    local -A kept_registry
    local path

    module_load "$module_id" kept_config || return 1
    registry_load "$module_id" kept_registry || return 1
    answers_substitute "$module_id" kept_config --only KEEP_PATH || return 1

    while IFS= read -r path; do
        path="${kept_registry[INSTALL_PATH]:-}/$path"

        if [[ -n "${kept_config[KEEP_PATH]:-}" && -n "${kept_registry[INSTALL_PATH]:-}" && -e "$path" ]]; then
            __REMOVE_ROWS["$module_id"]+="your files"$'\t'"$path (deleted with the folder)"$'\n'
        fi
    done <<< "${kept_config[KEEP_PATH]:-}"
}

##
# __plan_module <id> <in_catalog> <purge>
#
# Adds the files that an upgrade keeps, the remove hooks and, with purge 1, the purge paths of a module to the plan.
#
# Returns:
#   1 when the recorded answers cannot be read or a purge path is refused (logged).
#
__plan_module() {
    local module_id="$1"
    local in_catalog="$2"
    local purge="$3"

    local -A config=()
    local -a paths
    local hooks=""
    local hook
    local home
    local path

    if (( in_catalog )); then
        answers_load_recorded "$module_id" || return 1
        __plan_kept "$module_id" || return 1

        for hook in pre-remove.sh post-remove.sh; do
            if hook_exists "$module_id" "$hook"; then
                hooks+="${hooks:+, }$hook"
            fi
        done

        if [[ -n "$hooks" ]] && (( purge )); then
            hooks+=" (may delete data outside the home folder)"
        fi
    else
        hooks="not available: the module is not in the catalog any more"
    fi

    if [[ -n "$hooks" ]]; then
        __REMOVE_ROWS["$module_id"]+="hooks"$'\t'"$hooks"$'\n'
    fi

    if (( ! purge )); then
        return 0
    fi

    # The catalog first, so a corrected path also applies to earlier installs (D65).
    if (( in_catalog )); then
        module_load "$module_id" config || return 1
        answers_substitute "$module_id" config --only PURGE_PATH || return 1
    else
        registry_load "$module_id" config || return 1
    fi

    purge_find "$module_id" "${config[PURGE_PATH]:-}" paths || return 1

    for path in "${paths[@]}"; do
        __REMOVE_PATH_IDS+=("$module_id")
        __REMOVE_PATHS+=("$path")
        home="$(realpath -- "$HOME")" || return 1
        path="${path#"$home"/}"
        __REMOVE_ROWS["$module_id"]+="purge"$'\t'"~/${path//[[:cntrl:]]/ }"$'\n'
    done
}

##
# __build_plan <recorded_name> <loaded_name> <purge>
#
# Fills __REMOVE_ROWS, __REMOVE_PATHS and __REMOVE_PATH_IDS. Every module is checked, so the problems are reported
# together.
#
# Returns:
#   1 when a module cannot be removed (logged).
#
# shellcheck disable=SC2034,SC2178 # the arrays are read through namerefs
__build_plan() {
    local -n recorded_ref="$1"
    local -n loaded_ref="$2"
    local _purge="$3"
    local _recorded_name="$1"

    local -a _args=()
    local -A _in_catalog=()
    local module_id
    local _failed=0

    if (( _purge )); then
        _args=(--purge)
    fi

    strategy_remove_plan "$_recorded_name" __REMOVE_ROWS "${_args[@]}" || _failed=1

    for module_id in "${loaded_ref[@]}"; do
        _in_catalog[$module_id]=1
    done

    for module_id in "${recorded_ref[@]}"; do
        # Without a row, its registry entry is broken. A broken module is not loaded, but still in the catalog.
        if [[ -z "${__REMOVE_ROWS[$module_id]+set}" ]] \
            || { [[ -z "${_in_catalog[$module_id]:-}" ]] && module_exists "$module_id"; }; then
            continue
        fi

        __plan_module "$module_id" "${_in_catalog[$module_id]:-0}" "$_purge" || _failed=1
    done

    return "$_failed"
}

# Prints the plan of the recorded modules as a table: __print_plan <recorded_name>.
# shellcheck disable=SC2034,SC2178 # plan_rows is read through a nameref
__print_plan() {
    local -n recorded_ref="$1"

    local -a plan_rows=($'ID\tITEM\tDETAIL')
    local _key
    local _row

    for _key in "${recorded_ref[@]}" -; do
        while IFS= read -r _row; do
            if [[ -n "$_row" ]]; then
                plan_rows+=("$_key"$'\t'"$_row")
            fi
        done <<< "${__REMOVE_ROWS["$_key"]:-}"
    done

    table_render plan_rows
}

# Whether the plan has a program that runs from the install folder of a module: __is_running <id>.
__is_running() {
    [[ $'\n'"${__REMOVE_ROWS["$1"]:-}" == *$'\nrunning\t'* ]]
}

# Warns about each module that is removed while it runs, because -y skips the question (D135): __warn_running <id>...
__warn_running() {
    local module_id

    for module_id in "$@"; do
        if __is_running "$module_id"; then
            log_warn "[$module_id] is running and is removed anyway"
        fi
    done
}

##
# __confirm <recorded_name> <ask> <purge>
#
# Asks whether to remove what the plan shows; with purge 1, for the word PURGE. The question says when a program of a
# module is running (D135). With ask 0, there is nobody to ask.
#
# Returns:
#   1 when the user says no or cancels, 2 when nobody can be asked (logged).
#
# shellcheck disable=SC2178 # recorded_ref is a nameref
__confirm() {
    local _recorded_name="$1"
    local _ask="$2"
    local _purge="$3"

    local -n recorded_ref="$1"

    local remove_confirmed=0
    local module_id
    local _question="Remove?"
    local _word_question="Type PURGE to delete all of this"
    local _status=0

    for module_id in "${recorded_ref[@]}"; do
        if __is_running "$module_id"; then
            _question="Programs are running. Remove anyway?"
            _word_question="Programs are running. $_word_question"
            break
        fi
    done

    if (( _ask )); then
        # The plan went to a file or a pipe, so the user has not seen it (D81).
        if [[ ! -t 1 ]]; then
            prompt_print "$(__print_plan "$_recorded_name")" || _status=$?
        fi

        if (( _status == 0 && _purge )); then
            ask_word "$_word_question" PURGE || _status=$?
            remove_confirmed=$(( _status == 0 ))
        elif (( _status == 0 )); then
            ask_confirm "$_question" remove_confirmed --default 0 || _status=$?
        fi
    else
        _status=2
    fi

    if (( _status == 2 )); then
        log_error "cannot ask for the confirmation; use -y to remove without it"

        return 2
    fi

    if (( ! remove_confirmed )); then
        log_info "nothing was removed"

        return 1
    fi
}

##
# __remove_module <id> <in_catalog> <purge> <detail_name>
#
# Removes one module and forgets it. After a failure it stays recorded.
#
# Parameters:
#   id             Module ID.
#   in_catalog     1 when the module was loaded, so its hooks can run.
#   purge          1 to delete the configuration and the purge paths too.
#   detail_name    Variable to fill with the result, or with the step that failed.
#
# Returns:
#   1 when a step fails (logged).
#
# shellcheck disable=SC2034 # detail_ref fills the caller's variable
__remove_module() {
    local module_id="$1"
    local _in_catalog="$2"
    local _purge="$3"
    local -n detail_ref="$4"

    local _status=0

    log_info "[$module_id] removing"
    __REMOVE_ID="$module_id"
    __remove_steps "$module_id" "$_in_catalog" "$_purge" "$4" || _status=1
    __REMOVE_ID=""

    if (( _status != 0 )); then
        return 1
    fi

    detail_ref="removed"

    if (( _purge )); then
        detail_ref="purged"
    fi

    log_success "[$module_id] $detail_ref"
}

##
# __remove_steps <id> <in_catalog> <purge> <detail_name>
#
# Runs the hooks and the strategy, deletes the purge paths and the registry entry. Sets the detail to the name of each
# step before it starts. Every step accepts that its work is already done.
#
# Returns:
#   1 when a step fails (logged).
#
# shellcheck disable=SC2034,SC2178 # the namerefs fill the caller's variables
__remove_steps() {
    local module_id="$1"
    local _in_catalog="$2"
    local _purge="$3"
    local -n detail_ref="$4"

    local -A steps_registry
    local -A steps_env
    local -a steps_paths=()
    local -a _args=()
    local _index

    if (( _purge )); then
        _args=(--purge)
    fi

    # Read again, now that no other run can change it.
    detail_ref="registry"
    registry_load "$module_id" steps_registry || return 1
    strategy_check_held "$module_id" steps_registry || return 1

    if (( _in_catalog )); then
        answers_load_recorded "$module_id" || return 1
        hook_env "$module_id" remove steps_env "${_args[@]}" || return 1
        answers_env "$module_id" steps_env || return 1

        detail_ref="pre-remove.sh"
        hook_run_step "$module_id" pre-remove.sh steps_env || return 1
    fi

    detail_ref="${steps_registry[STRATEGY]} removal"
    strategy_remove "$module_id" steps_registry "${_args[@]}" || return 1

    detail_ref="purge paths"

    for _index in "${!__REMOVE_PATHS[@]}"; do
        if [[ "${__REMOVE_PATH_IDS[_index]}" == "$module_id" ]]; then
            steps_paths+=("${__REMOVE_PATHS[_index]}")
        fi
    done

    purge_delete "$module_id" steps_paths || return 1

    if (( _in_catalog )); then
        detail_ref="post-remove.sh"
        hook_run_step "$module_id" post-remove.sh steps_env || return 1
    fi

    detail_ref="registry"
    registry_delete "$module_id"
}

##
# __start <recorded_name> <silent>
#
# Takes the lock, and starts sudo when a module needs it: for its recorded strategy, for a recorded system file of a
# hook, or because it has a remove hook, which may use it (D102).
#
# Returns:
#   1 when one is refused (logged).
#
# shellcheck disable=SC2034,SC2119,SC2178 # start_registry is filled through a nameref; sudo_start needs no arguments
__start() {
    local -n recorded_ref="$1"
    local _silent="$2"

    local -A start_registry
    local module_id
    local _uses_apt=0
    local _needs_sudo=0

    lock_acquire || return $?

    for module_id in "${recorded_ref[@]}"; do
        # A broken entry is reported when the module is removed.
        if registry_load "$module_id" start_registry 2>/dev/null; then
            if strategy_needs_sudo "${start_registry[STRATEGY]}"; then
                _uses_apt=1
                _needs_sudo=1
            elif strategy_files_need_sudo start_registry; then
                _needs_sudo=1
            fi
        fi

        if module_exists "$module_id" \
            && { hook_exists "$module_id" pre-remove.sh || hook_exists "$module_id" post-remove.sh; }; then
            _needs_sudo=1
        fi
    done

    if (( _needs_sudo )); then
        sudo_start || return $?
    fi

    if (( _silent && _uses_apt )); then
        log_warn "--non-interactive covers only the questions of mp: APT, debconf and dpkg may still ask"
    fi
}

##
# __remove_all <ids_name> <recorded_name> <loaded_name> <purge>
#
# Removes the recorded modules in the order of the arguments and prints the summary of all of them.
#
# Returns:
#   1 when a module failed.
#
# shellcheck disable=SC2178 # the namerefs are read only
__remove_all() {
    local -n ids_ref="$1"
    local -n recorded_ref="$2"
    local -n loaded_ref="$3"
    local _purge="$4"

    local -A _is_recorded=()
    local -A _in_catalog=()
    local module_id
    local remove_detail

    for module_id in "${recorded_ref[@]}"; do
        _is_recorded[$module_id]=1
    done

    for module_id in "${loaded_ref[@]}"; do
        _in_catalog[$module_id]=1
    done

    for module_id in "${ids_ref[@]}"; do
        if [[ -z "${_is_recorded[$module_id]:-}" ]]; then
            report_add "$module_id" SKIPPED --message "not installed by mp"
        elif __remove_module "$module_id" "${_in_catalog[$module_id]:-0}" "$_purge" remove_detail; then
            report_add "$module_id" OK --message "$remove_detail"
        else
            report_add "$module_id" FAILED --message "$remove_detail"
        fi
    done

    report_print
}

# shellcheck disable=SC2034 # the arrays are filled and read through namerefs
main() {
    local -A options
    local -a args
    local -a categories
    local -a ids
    local -a invalid
    local -a recorded
    local -a loaded
    local ask=0
    local status=0

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$MP_CMD/help.sh" remove
    fi

    __validate_options args || return $?
    sudo_refuse_root || return $?

    # Listing the categories first makes a bad MP_CATEGORIES one error, not one per module.
    category_ids categories || return $?
    resolve_targets ids invalid --recorded "${args[@]}" || return $?
    trap __cleanup EXIT

    # Without this trap, Bash goes on with the next module when a program turns Ctrl-C into a normal exit status. It
    # ignores further signals first: one that arrives before the EXIT trap starts would end mp without a cleanup.
    trap 'trap "" INT; exit 130' INT

    __find_recorded ids recorded

    if (( ${#recorded[@]} == 0 )); then
        return 0
    fi

    # Both steps change nothing and always run, so all problems are reported at once.
    __load_modules recorded invalid loaded || status=1
    __build_plan recorded loaded "${options[PURGE]}" || status=1

    if (( status != 0 )); then
        log_error "nothing was removed"

        return 1
    fi

    __print_plan recorded

    if (( ! options[SILENT] )) && [[ -t 0 ]]; then
        ask=1
    fi

    if (( ! options[YES] )); then
        __confirm recorded "$ask" "${options[PURGE]}" || return $?
    else
        __warn_running "${recorded[@]}"
    fi

    __start recorded "${options[SILENT]}" || return $?
    __remove_all ids recorded loaded "${options[PURGE]}"
}

main "$@"
