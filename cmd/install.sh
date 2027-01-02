#!/usr/bin/env bash
set -euo pipefail

# mp install: installs modules. Everything that can be known before the system changes is checked and asked first (D89);
# after the confirmation, a module that fails does not stop the others (D24).

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/category.sh
source "$MP_LIB/core/category.sh"
# shellcheck source=lib/core/module.sh
source "$MP_LIB/core/module.sh"
# shellcheck source=lib/core/resolver.sh
source "$MP_LIB/core/resolver.sh"
# shellcheck source=lib/core/notes.sh
source "$MP_LIB/core/notes.sh"
# shellcheck source=lib/core/questions.sh
source "$MP_LIB/core/questions.sh"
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
# shellcheck source=lib/core/report.sh
source "$MP_LIB/core/report.sh"
# shellcheck source=lib/dispatch/strategy.sh
source "$MP_LIB/dispatch/strategy.sh"
# shellcheck source=lib/dispatch/source.sh
source "$MP_LIB/dispatch/source.sh"
# shellcheck source=lib/dispatch/plan.sh
source "$MP_LIB/dispatch/plan.sh"

# Module that is being installed and its work directory, for the EXIT trap; empty between two modules.
declare -g __INSTALL_ID=""
declare -g __INSTALL_WORK_DIR=""

##
# __parse_args <options_name> <args_name> <sets_name> <secrets_name> [arg...]
#
# Stores the switches in options[HELP], options[YES], options[SILENT] (--non-interactive) and options[FORCE] (1 or 0),
# the file in options[FILE] (empty when not given), the targets in args, and the --set and --set-file values, which may
# repeat, in sets and secrets.
#
# Returns:
#   2 on an unknown option, --answers given twice, or a value that is missing, empty or starts with -.
#
# shellcheck disable=SC2034,SC2153 # the namerefs fill the caller's arrays
__parse_args() {
    local -n options_ref="$1"
    local -n args_ref="$2"
    local -n sets_ref="$3"
    local -n secrets_ref="$4"
    shift 4

    options_ref=(
        [HELP]=0
        [YES]=0
        [SILENT]=0
        [FORCE]=0
        [FILE]=""
    )

    args_ref=()
    sets_ref=()
    secrets_ref=()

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
            --force)
                options_ref[FORCE]=1
                ;;
            --answers | --set | --set-file)
                if [[ "$1" == "--answers" && -n "${options_ref[FILE]}" ]]; then
                    log_error "Option $1 is given twice. Run 'mp help install' for usage."

                    return 2
                fi

                if (( $# < 2 )) || [[ -z "$2" || "$2" == -* ]]; then
                    log_error "Option $1 needs a value. Run 'mp help install' for usage."

                    return 2
                fi

                case "$1" in
                    --answers) options_ref[FILE]="$2" ;;
                    --set) sets_ref+=("$2") ;;
                    --set-file) secrets_ref+=("$2") ;;
                esac

                shift
                ;;
            -*)
                log_error "Unknown option: $1. Run 'mp help install' for usage."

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
        log_error "No module given. Run 'mp help install' for usage."

        return 2
    fi
}

# Runs from the EXIT trap, also after Ctrl-C in the middle of a module. The undo comes first: it needs the copies in the
# work directory.
__cleanup() {
    # A second Ctrl-C must not stop the undo.
    trap '' INT

    if [[ -n "$__INSTALL_ID" ]]; then
        log_warn "[$__INSTALL_ID] interrupted"
        strategy_undo "$__INSTALL_ID" "$__INSTALL_WORK_DIR" || true
    fi

    sudo_stop
    hook_cleanup
}

# Returns 2 when a planned module has a question without an answer (logged). A skipped module was not resolved.
__check_missing() {
    local module_id
    local name
    local failed=0

    for module_id in "${PLAN_IDS[@]}"; do
        while IFS= read -r name; do
            if [[ -z "$name" ]]; then
                continue
            fi

            failed=2

            if [[ "${QUESTION_TYPE[$module_id.$name]}" == "secret" ]]; then
                log_error "[$module_id] $name has no answer; use --set-file $module_id.$name=<path>"
            else
                log_error "[$module_id] $name has no answer; use --set $module_id.$name=<value>"
            fi
        done <<< "${ANSWERS_MISSING[$module_id]:-}"
    done

    return "$failed"
}

# Returns 1 when every planned module is skipped.
__has_work() {
    local module_id

    for module_id in "${PLAN_IDS[@]}"; do
        if [[ "${PLAN_ACTION[$module_id]}" != "skip" ]]; then
            return 0
        fi
    done

    return 1
}

##
# __confirm <ask>
#
# Asks whether to install the plan that was printed. With ask 0, there is nobody to ask.
#
# Returns:
#   1 when the user says no or cancels, 2 when nobody can be asked (logged).
#
# shellcheck disable=SC2119 # plan_print takes no arguments here
__confirm() {
    local ask="$1"

    local confirmed=0
    local status=0

    if (( ask )); then
        # The plan went to a file or a pipe, so the user has not seen it (D81).
        if [[ ! -t 1 ]]; then
            prompt_print "$(plan_print)" || status=$?
        fi

        if (( status == 0 )); then
            ask_confirm "Install?" confirmed --default 0 || status=$?
        fi
    else
        status=2
    fi

    if (( status == 2 )); then
        log_error "cannot ask for the confirmation; use -y to install without it"

        return 2
    fi

    if (( ! confirmed )); then
        log_info "nothing was installed"

        return 1
    fi
}

##
# __install_module <id> <detail_name>
#
# Installs one module of the plan and records it. After a failure, the strategy undoes its changes and the registry
# stays as it was.
#
# Parameters:
#   id             Module ID.
#   detail_name    Variable to fill with the installed version, or with the step that failed.
#
# Returns:
#   1 when a step fails (logged).
#
# shellcheck disable=SC2034 # detail_ref fills the caller's variable
__install_module() {
    local module_id="$1"
    local -n detail_ref="$2"

    local -A install_env
    local -A install_record=()

    log_info "[$module_id] installing"
    detail_ref="preparation"
    hook_env "$module_id" install install_env || return 1
    __INSTALL_WORK_DIR="${install_env[MP_WORK_DIR]}"
    __INSTALL_ID="$module_id"

    if ! __install_steps "$module_id" install_env install_record "$2"; then
        trap 'trap "" INT; exit 130' INT

        # Cleared after the undo: when Ctrl-C ends it, __cleanup runs it again (D132).
        strategy_undo "$module_id" "$__INSTALL_WORK_DIR" || true
        __INSTALL_ID=""

        return 1
    fi

    __INSTALL_ID=""

    # Still without Ctrl-C: nothing records a link that is left here.
    strategy_commit "$module_id" "$__INSTALL_WORK_DIR"
    trap 'trap "" INT; exit 130' INT
    source_delete_download "$module_id"
    detail_ref="${install_record[VERSION]:-}"
    log_success "[$module_id] installed"
}

##
# __install_steps <id> <env_name> <record_name> <detail_name>
#
# Downloads the files, runs the hooks and the strategy, and writes the registry. Sets the detail to the name of each step
# before it starts. Ctrl-C is ignored from the last step on; the caller sets the trap again.
#
# Returns:
#   1 when a step fails (logged).
#
# shellcheck disable=SC2034,SC2178 # the namerefs fill the caller's variables
__install_steps() {
    local module_id="$1"
    local -n env_ref="$2"
    local _env_name="$2"
    local -n record_ref="$3"
    local -n detail_ref="$4"

    local -A steps_config
    local -A steps_registry
    local -A steps_recorded

    # Checked again, now that no other run can change it (D119).
    if registry_exists "$module_id"; then
        detail_ref="registry"
        registry_load "$module_id" steps_registry || return 1
        strategy_check_held "$module_id" steps_registry || return 1
    fi

    detail_ref="preparation"
    module_load "$module_id" steps_config || return 1
    answers_substitute "$module_id" steps_config || return 1
    answers_env "$module_id" "$_env_name" || return 1

    detail_ref="download"
    source_download "$module_id" steps_config || return 1
    env_ref[MP_VERSION]="${steps_config[VERSION]:-}"
    env_ref[MP_DOWNLOAD_DIR]="${steps_config[DOWNLOAD_DIR]:-}"

    detail_ref="pre-install.sh"
    hook_run_step "$module_id" pre-install.sh "$_env_name" || return 1

    detail_ref="${steps_config[STRATEGY]} installation"
    strategy_install "$module_id" steps_config "$__INSTALL_WORK_DIR" "$3" || return 1

    detail_ref="post-install.sh"
    hook_run_step "$module_id" post-install.sh "$_env_name" || return 1

    detail_ref="installed files"
    strategy_finish "$module_id" steps_config "$__INSTALL_WORK_DIR" "$3" || return 1

    detail_ref="registry"
    record_ref[INSTALLED_AT]="$(date -Iseconds)" || return 1
    record_ref[SOURCE]="${steps_config[SOURCE]}"
    record_ref[STRATEGY]="${steps_config[STRATEGY]}"

    if [[ -n "${steps_config[PURGE_PATH]:-}" ]]; then
        record_ref[PURGE_PATH]="${steps_config[PURGE_PATH]}"
    fi

    answers_record "$module_id" steps_recorded || return 1

    # An undo after this step would put the old files back under the new entry (D132).
    trap '' INT
    registry_write "$module_id" "$3" steps_recorded
}

##
# __start <silent>
#
# Takes the lock, and starts sudo when a planned module needs it: for its strategy, or because it has an install hook,
# which may use it (D102).
#
# Returns:
#   1 when one is refused (logged).
#
# shellcheck disable=SC2119 # sudo_start takes no arguments here
__start() {
    local silent="$1"

    local module_id
    local uses_apt=0
    local needs_sudo=0

    lock_acquire || return $?

    for module_id in "${PLAN_IDS[@]}"; do
        if [[ "${PLAN_ACTION[$module_id]}" == "skip" ]]; then
            continue
        fi

        if strategy_needs_sudo "${MODULE_STRATEGY[$module_id]}"; then
            uses_apt=1
            needs_sudo=1
        elif hook_exists "$module_id" pre-install.sh || hook_exists "$module_id" post-install.sh; then
            needs_sudo=1
        fi
    done

    if (( needs_sudo )); then
        sudo_start || return $?
    fi

    if (( silent && uses_apt )); then
        log_warn "--non-interactive covers only the questions of mp: APT, debconf and dpkg may still ask"
    fi
}

# Installs every module of the plan in order, and prints the summary and the notes of those that were installed. Returns
# 1 when a module failed.
__install_plan() {
    local -a installed=()
    local module_id
    local module_detail
    local status=0

    for module_id in "${PLAN_IDS[@]}"; do
        if [[ "${PLAN_ACTION[$module_id]}" == "skip" ]]; then
            report_add "$module_id" SKIPPED --message "already installed"
        elif __install_module "$module_id" module_detail; then
            report_add "$module_id" OK --message "$module_detail"
            installed+=("$module_id")
        else
            report_add "$module_id" FAILED --message "$module_detail"
        fi
    done

    report_print || status=$?
    notes_print "${installed[@]}"

    return "$status"
}

# shellcheck disable=SC2034,SC2119 # the arrays are filled and read through namerefs, and plan_print needs no arguments
main() {
    local -A options
    local -a args
    local -a sets
    local -a secrets
    local -a categories
    local -a ids
    local -a invalid
    local -a loaded
    local -a build_args=(--resolve)
    local text
    local ask=0
    local status=0

    __parse_args options args sets secrets "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$MP_CMD/help.sh" install
    fi

    __validate_options args || return $?
    sudo_refuse_root || return $?

    # Listing the categories first makes a bad MP_CATEGORIES one error, not one per module.
    category_ids categories || return $?
    resolve_targets ids invalid "${args[@]}" || return $?
    trap __cleanup EXIT

    # Without this trap, Bash goes on with the next module when a program turns Ctrl-C into a normal exit status. It
    # ignores further signals first: one that arrives before the EXIT trap starts would end mp without a cleanup.
    trap 'trap "" INT; exit 130' INT

    # A target that does not load is not ignored: status keeps the failure, and the check after plan_build ends the run.
    # The steps in between change nothing. They run so that the problems of the options and of the other targets are
    # reported too, and the user can fix everything at once.
    resolve_load ids invalid loaded || status=1

    # One answers file can serve many commands, so it may hold a target that did not load. The options may not (D70).
    if [[ -n "${options[FILE]}" ]]; then
        answers_read_file "${options[FILE]}" loaded || return $?
    fi

    for text in "${sets[@]}"; do
        answers_read_set "$text" ids || return $?
    done

    for text in "${secrets[@]}"; do
        answers_read_secret "$text" ids || return $?
    done

    # Somebody can answer questions. -y does not matter here: it skips only the confirmation.
    if (( ! options[SILENT] )) && [[ -t 0 ]]; then
        ask=1
    fi

    if (( options[FORCE] )); then
        build_args+=(--force)
    fi

    # --ask is an option of plan_build, not of mp install. With it, every answer that is not given is asked for, and
    # the first problem ends the plan. Without it, the recorded answers and the defaults are used, all problems are
    # reported, and __check_missing refuses what is left open. When a target did not load, nothing will be installed,
    # so nothing is asked.
    if (( ask && status == 0 )); then
        build_args+=(--ask)
    fi

    plan_build loaded "${build_args[@]}" || status=1

    # The run ends here when a target did not load (resolve_load) or could not be planned (plan_build). Both have logged
    # the reason.
    if (( status != 0 )); then
        log_error "nothing was installed"

        return 1
    fi

    __check_missing || return $?

    if ! __has_work; then
        log_info "every module is already installed; --force installs them again"

        return 0
    fi

    plan_print || return $?

    if (( ! options[YES] )); then
        __confirm "$ask" || return $?
    fi

    __start "${options[SILENT]}" || return $?
    __install_plan
}

main "$@"
