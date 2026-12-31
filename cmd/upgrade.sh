#!/usr/bin/env bash
set -euo pipefail

# mp upgrade: upgrades outdated modules with their recorded answers, and never asks for new ones (D33). Without
# arguments it covers every recorded module, so a module with a problem does not stop the others (D99).

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/category.sh
source "$MP_LIB/core/category.sh"
# shellcheck source=lib/core/module.sh
source "$MP_LIB/core/module.sh"
# shellcheck source=lib/core/resolver.sh
source "$MP_LIB/core/resolver.sh"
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
# shellcheck source=lib/core/table.sh
source "$MP_LIB/core/table.sh"
# shellcheck source=lib/core/report.sh
source "$MP_LIB/core/report.sh"
# shellcheck source=lib/dispatch/strategy.sh
source "$MP_LIB/dispatch/strategy.sh"
# shellcheck source=lib/dispatch/source.sh
source "$MP_LIB/dispatch/source.sh"

# Module that is being upgraded and its work directory, for the EXIT trap; empty between two modules.
declare -g __UPGRADE_ID=""
declare -g __UPGRADE_WORK_DIR=""

# 1 while the new version of that module may be installed, but its post-install.sh has not finished.
declare -g __UPGRADE_HOOK_DUE=0

# 1 when this run has the lock, and when it has sudo.
declare -g __UPGRADE_LOCKED=0
declare -g __UPGRADE_SUDO=0

# What was wrong with a module before the confirmation, for the summary, keyed by module ID.
declare -gA __UPGRADE_PROBLEMS=()

##
# __parse_args <options_name> <args_name> [arg...]
#
# Stores the switches in options[HELP], options[YES] and options[SILENT] (--non-interactive) as 1 or 0, and the targets
# in args.
#
# Returns:
#   2 on an unknown option.
#
# shellcheck disable=SC2034,SC2153 # options_ref and args_ref fill the caller's arrays
__parse_args() {
    local -n options_ref="$1"
    local -n args_ref="$2"
    shift 2

    local _arg

    options_ref=(
        [HELP]=0
        [YES]=0
        [SILENT]=0
    )

    args_ref=()

    for _arg in "$@"; do
        case "$_arg" in
            -h | --help)
                options_ref[HELP]=1
                ;;
            -y | --yes)
                options_ref[YES]=1
                ;;
            --non-interactive)
                options_ref[SILENT]=1
                ;;
            -*)
                log_error "Unknown option: $_arg. Run 'mp help upgrade' for usage."

                return 2
                ;;
            *)
                args_ref+=("$_arg")
                ;;
        esac
    done
}

# Runs from the EXIT trap, also after Ctrl-C in the middle of a module. The undo comes first: it needs the copies in the
# work directory.
__cleanup() {
    # A second Ctrl-C must not stop the undo.
    trap '' INT

    if [[ -n "$__UPGRADE_ID" ]]; then
        log_warn "[$__UPGRADE_ID] interrupted"

        # Otherwise the next mp upgrade does all of it again.
        if (( __UPGRADE_HOOK_DUE )) && hook_exists "$__UPGRADE_ID" post-install.sh \
            && ! strategy_records_version "${MODULE_STRATEGY[$__UPGRADE_ID]}"; then
            log_warn "[$__UPGRADE_ID] if the new version is installed already, 'mp upgrade' does not run" \
                "post-install.sh again; 'mp install --force $__UPGRADE_ID' does"
        fi

        strategy_undo "$__UPGRADE_ID" "$__UPGRADE_WORK_DIR" || true
    fi

    sudo_stop
    source_cleanup
    hook_cleanup
}

# Takes the lock, unless this run has it. Returns 1 when it is refused (logged).
__take_lock() {
    if (( ! __UPGRADE_LOCKED )); then
        lock_acquire || return 1
        __UPGRADE_LOCKED=1
    fi
}

##
# __start <silent> [<id>...]
#
# Takes the lock, unless this run has it, and starts sudo when a module needs it: for its strategy, or because it has an
# install hook, which may use it (D102). Without modules, sudo is for the package lists.
#
# Returns:
#   1 when one is refused (logged).
#
# shellcheck disable=SC2119 # sudo_start takes no arguments here
__start() {
    local silent="$1"
    shift

    local module_id
    local uses_apt=$(( $# == 0 ))
    local needs_sudo=$(( $# == 0 ))

    __take_lock || return 1

    for module_id in "$@"; do
        if strategy_needs_sudo "${MODULE_STRATEGY[$module_id]}"; then
            uses_apt=1
            needs_sudo=1
        elif hook_exists "$module_id" pre-install.sh || hook_exists "$module_id" post-install.sh; then
            needs_sudo=1
        fi
    done

    if (( __UPGRADE_SUDO || ! needs_sudo )); then
        return 0
    fi

    if (( silent && uses_apt )); then
        log_warn "--non-interactive covers only the questions of mp: sudo, APT, debconf and dpkg may still ask"
    fi

    sudo_start || return 1
    __UPGRADE_SUDO=1
}

##
# __check_states <ids_name> <named>
#
# Collects the problems that source_find_states found. A module that is not installed is one only when it was named;
# otherwise it is a warning.
#
# shellcheck disable=SC2178 # ids_ref is a nameref
__check_states() {
    local -n ids_ref="$1"
    local _named="$2"

    local module_id
    local missing_text

    for module_id in "${ids_ref[@]}"; do
        case "${SOURCE_STATE[$module_id]:-}" in
            error)
                __UPGRADE_PROBLEMS[$module_id]="version check"
                ;;
            missing)
                if ! source_explain_missing "$module_id" missing_text; then
                    __UPGRADE_PROBLEMS[$module_id]="detection"
                elif (( _named )); then
                    log_error "[$module_id] $missing_text"
                    __UPGRADE_PROBLEMS[$module_id]="not installed"
                else
                    log_warn "[$module_id] $missing_text"
                fi
                ;;
        esac
    done
}

##
# __check_answers <ids_name>
#
# Loads the questions of outdated modules, resolves their answers and finds the files to download. Collects the
# problems.
#
# shellcheck disable=SC2034,SC2178 # the arrays are filled and read through namerefs
__check_answers() {
    local _ids_name="$1"
    local -n ids_ref="$1"

    local -a upgrade_invalid=()
    local -a upgrade_loaded=()
    local module_id
    local _status

    for module_id in "${ids_ref[@]}"; do
        __UPGRADE_PROBLEMS[$module_id]="module files"
    done

    # The problems are logged, and those modules keep the entry from above.
    resolve_load "$_ids_name" upgrade_invalid upgrade_loaded || true

    for module_id in "${upgrade_loaded[@]}"; do
        if ! answers_resolve "$module_id" --strict || ! __check_missing "$module_id"; then
            __UPGRADE_PROBLEMS[$module_id]="answers"
            continue
        fi

        _status=0
        __find_files "$module_id" || _status=$?

        case "$_status" in
            0) unset '__UPGRADE_PROBLEMS[$module_id]' ;;
            2) __UPGRADE_PROBLEMS[$module_id]="check" ;;
            *) __UPGRADE_PROBLEMS[$module_id]="release" ;;
        esac
    done
}

# Finds the files that the upgrade of a module downloads (D101). Returns 1 when that fails, and 2 when the strategy
# cannot install the module (logged).
__find_files() {
    local module_id="$1"

    # shellcheck disable=SC2034 # filled and read through namerefs
    local -A files_config

    source_needs_resolve "$module_id" || return 0
    __load_config "$module_id" files_config || return 1
    strategy_check_install "$module_id" files_config || return 2
    source_resolve "$module_id" files_config
}

##
# __load_config <id> <config_name>
#
# Loads module.conf and replaces the placeholders that the upgrade needs. Without files to download, it uses what is
# recorded, so a placeholder in another key than PURGE_PATH may have no answer.
#
# Returns:
#   1 when that fails (logged).
#
__load_config() {
    local module_id="$1"
    local _config_name="$2"

    local -a _only=(--only PURGE_PATH)

    if source_needs_resolve "$module_id"; then
        _only=()
    fi

    module_load "$module_id" "$_config_name" || return 1
    answers_substitute "$module_id" "$_config_name" "${_only[@]}"
}

# Returns 1 when a question has no answer (logged). A secret is never recorded, so it does not count (D100).
__check_missing() {
    local module_id="$1"

    local name
    local failed=0

    while IFS= read -r name; do
        if [[ -z "$name" || "${QUESTION_TYPE[$module_id.$name]}" == "secret" ]]; then
            continue
        fi

        log_error "[$module_id] $name has no recorded answer and no default;" \
            "'mp install --force $module_id' asks for it"
        failed=1
    done <<< "${ANSWERS_MISSING[$module_id]}"

    return "$failed"
}

# Prints the versions of the modules to upgrade.
__print_versions() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a rows=($'ID\tINSTALLED\tLATEST')
    local module_id
    local latest

    for module_id in "$@"; do
        # What source_resolve found is what will be installed.
        latest="${SOURCE_RELEASE[$module_id.VERSION]:-${SOURCE_LATEST[$module_id]}}"
        rows+=("$module_id"$'\t'"${SOURCE_INSTALLED[$module_id]}"$'\t'"$latest")
    done

    table_render rows
}

##
# __confirm <ask> <id>...
#
# Asks whether to upgrade the modules whose versions were printed. With ask 0, there is nobody to ask.
#
# Returns:
#   1 when the user says no or cancels, 2 when nobody can be asked (logged).
#
__confirm() {
    local ask="$1"
    shift

    local confirmed=0
    local status=0

    if (( ask )); then
        # The versions went to a file or a pipe, so the user has not seen them (D81).
        if [[ ! -t 1 ]]; then
            prompt_print "$(__print_versions "$@")" || status=$?
        fi

        if (( status == 0 )); then
            ask_confirm "Upgrade?" confirmed --default 0 || status=$?
        fi
    else
        status=2
    fi

    if (( status == 2 )); then
        log_error "cannot ask for the confirmation; use -y to upgrade without it"

        return 2
    fi

    if (( ! confirmed )); then
        log_info "nothing was upgraded"

        return 1
    fi
}

##
# __upgrade_module <id> <detail_name>
#
# Upgrades one module and records it. After a failure, the strategy undoes what it can and the registry stays as it was.
#
# Parameters:
#   id             Module ID, after answers_resolve.
#   detail_name    Variable to fill with the installed version, or with the step that failed.
#
# Returns:
#   1 when a step fails (logged).
#
# shellcheck disable=SC2034 # detail_ref fills the caller's variable
__upgrade_module() {
    local module_id="$1"
    local -n detail_ref="$2"

    local -A upgrade_env
    local -A upgrade_record=()

    log_info "[$module_id] upgrading"
    detail_ref="preparation"
    hook_env "$module_id" upgrade upgrade_env || return 1
    __UPGRADE_WORK_DIR="${upgrade_env[MP_WORK_DIR]}"
    __UPGRADE_HOOK_DUE=0
    __UPGRADE_ID="$module_id"

    if ! __upgrade_steps "$module_id" upgrade_env upgrade_record "$2"; then
        trap 'trap "" INT; exit 130' INT

        # Cleared after the undo: when Ctrl-C ends it, __cleanup runs it again (D132).
        strategy_undo "$module_id" "$__UPGRADE_WORK_DIR" || true
        __UPGRADE_ID=""

        return 1
    fi

    __UPGRADE_ID=""

    # Still without Ctrl-C: nothing records a link that is left here.
    strategy_commit "$module_id" "$__UPGRADE_WORK_DIR"
    trap 'trap "" INT; exit 130' INT
    source_delete_download "$module_id"
    detail_ref="${upgrade_record[VERSION]:-}"
    log_success "[$module_id] upgraded"
}

##
# __upgrade_steps <id> <env_name> <record_name> <detail_name>
#
# Downloads the files, runs the hooks and the strategy, and writes the registry. Sets the detail to the name of each step
# before it starts. Ctrl-C is ignored from the last step on; the caller sets the trap again.
#
# Returns:
#   1 when a step fails (logged).
#
# shellcheck disable=SC2034,SC2178 # the namerefs fill the caller's variables
__upgrade_steps() {
    local module_id="$1"
    local -n env_ref="$2"
    local _env_name="$2"
    local -n record_ref="$3"
    local -n detail_ref="$4"

    local -A steps_config
    local -A steps_registry
    local -A steps_recorded
    local _key

    # Read again, now that no other run can change it.
    detail_ref="registry"
    registry_load "$module_id" steps_registry || return 1
    strategy_check_change "$module_id" steps_registry || return 1
    strategy_check_held "$module_id" steps_registry || return 1

    # What the strategy does not record again is kept.
    for _key in "${!steps_registry[@]}"; do
        record_ref["$_key"]="${steps_registry[$_key]}"
    done

    detail_ref="preparation"
    __load_config "$module_id" steps_config || return 1
    answers_env "$module_id" "$_env_name" || return 1

    detail_ref="download"
    source_download "$module_id" steps_config || return 1
    env_ref[MP_VERSION]="${steps_config[VERSION]:-}"
    env_ref[MP_DOWNLOAD_DIR]="${steps_config[DOWNLOAD_DIR]:-}"

    detail_ref="pre-install.sh"
    hook_run_step "$module_id" pre-install.sh "$_env_name" || return 1

    detail_ref="${steps_registry[STRATEGY]} upgrade"
    __UPGRADE_HOOK_DUE=1
    strategy_upgrade "$module_id" steps_config "$__UPGRADE_WORK_DIR" "$3" || return 1

    detail_ref="post-install.sh"

    if ! hook_run_step "$module_id" post-install.sh "$_env_name"; then
        if strategy_records_version "${steps_config[STRATEGY]}"; then
            log_error "[$module_id] the next 'mp upgrade' runs post-install.sh again"
        else
            log_error "[$module_id] the new version is installed, so 'mp upgrade' does not run post-install.sh again;" \
                "'mp install --force $module_id' does"
        fi

        return 1
    fi

    # The hook succeeded, but it may not have created a file that BIN or the menu entry names, such as a wrapper.
    detail_ref="installed files"
    strategy_finish "$module_id" steps_config "$__UPGRADE_WORK_DIR" "$3" || return 1

    __UPGRADE_HOOK_DUE=0
    detail_ref="registry"
    record_ref[INSTALLED_AT]="$(date -Iseconds)" || return 1
    unset 'record_ref[PURGE_PATH]'

    if [[ -n "${steps_config[PURGE_PATH]:-}" ]]; then
        record_ref[PURGE_PATH]="${steps_config[PURGE_PATH]}"
    fi

    answers_record "$module_id" steps_recorded || return 1

    # An undo after this step would put the old files back under the new entry (D132).
    trap '' INT
    registry_write "$module_id" "$3" steps_recorded
}

##
# __upgrade_or_report <id>...
#
# Goes through all targets in order and collects their results for the summary: upgrades the outdated ones without a
# problem, and only reports those that failed before the confirmation or are on hold.
#
__upgrade_or_report() {
    local module_id
    local module_detail

    for module_id in "$@"; do
        if [[ -n "${__UPGRADE_PROBLEMS[$module_id]:-}" ]]; then
            report_add "$module_id" FAILED --message "${__UPGRADE_PROBLEMS[$module_id]}"
        elif [[ "${SOURCE_STATE[$module_id]}" == "held" ]]; then
            report_add "$module_id" SKIPPED --message "on hold"
        elif [[ "${SOURCE_STATE[$module_id]}" != "outdated" ]]; then
            continue
        elif ! registry_exists "$module_id"; then
            # Removed by another run while the confirmation waited.
            report_add "$module_id" SKIPPED --message "not installed any more"
        elif __upgrade_module "$module_id" module_detail; then
            report_add "$module_id" OK --message "$module_detail"
        else
            report_add "$module_id" FAILED --message "$module_detail"
        fi
    done
}

##
# __correct_versions <id>...
#
# Records the version of every up-to-date module whose record has another one (D122): it was upgraded without mp, or an
# upgrade ended before it was recorded. Takes the lock only when there is one. A version that cannot be recorded is a
# warning.
#
# Returns:
#   1 when the lock is refused (logged).
#
# shellcheck disable=SC2034 # the arrays are filled and read through namerefs
__correct_versions() {
    local -A registry
    local -A recorded
    local module_id
    local installed_version
    local old

    for module_id in "$@"; do
        if [[ "${SOURCE_STATE[$module_id]:-}" != "up-to-date" ]] || ! registry_exists "$module_id" \
            || ! registry_load "$module_id" registry \
            || [[ "${registry[VERSION]:-}" == "${SOURCE_INSTALLED[$module_id]}" ]]; then
            continue
        fi

        __take_lock || return 1

        # Read again, now that no other run can change it.
        if ! registry_exists "$module_id"; then
            continue
        fi

        if registry_load "$module_id" registry && registry_answers "$module_id" recorded \
            && strategy_version registry installed_version; then
            old="${registry[VERSION]:-}"
            registry[VERSION]="$installed_version"

            if registry_write "$module_id" registry recorded; then
                log_info "[$module_id] the recorded version is corrected${old:+ from $old} to $installed_version"
                continue
            fi
        fi

        log_warn "[$module_id] the recorded version could not be corrected"
    done
}

# shellcheck disable=SC2034 # the arrays are filled and read through namerefs
main() {
    local -A options
    local -a args
    local -a categories
    local -a ids
    local -a invalid
    local -a valid=()
    local -a outdated=()
    local -a ready=()
    local module_id
    local named=0
    local ask=0

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$MP_CMD/help.sh" upgrade
    fi

    sudo_refuse_root || return $?

    # Listing the categories first makes a bad MP_CATEGORIES one error, not one per module.
    category_ids categories || return $?

    if (( ${#args[@]} > 0 )); then
        named=1
        resolve_targets ids invalid "${args[@]}" || return $?
    else
        resolve_recorded ids invalid || return $?
    fi

    if (( ${#ids[@]} == 0 )); then
        log_info "no module is installed with mp"

        return 0
    fi

    trap __cleanup EXIT

    # Without this trap, Bash goes on with the next module when a program turns Ctrl-C into a normal exit status. It
    # ignores further signals first: one that arrives before the EXIT trap starts would end mp without a cleanup.
    trap 'trap "" INT; exit 130' INT

    # Their problems are logged already.
    for module_id in "${invalid[@]}"; do
        __UPGRADE_PROBLEMS[$module_id]="module files"
    done

    for module_id in "${ids[@]}"; do
        if [[ -z "${__UPGRADE_PROBLEMS[$module_id]:-}" ]]; then
            valid+=("$module_id")
        fi
    done

    if (( ! options[SILENT] )) && [[ -t 0 ]]; then
        ask=1
    fi

    # Before the lookup, so that the confirmation shows the versions that will be installed (D120). Without anybody to
    # confirm, nothing can be upgraded, and source_find_states only warns about the old lists.
    if (( options[YES] || ask )) && source_needs_refresh valid; then
        __start "${options[SILENT]}" || return $?
        source_refresh
    fi

    # A failure is the state "error" of a module.
    source_find_states valid || true
    __check_states valid "$named"

    for module_id in "${valid[@]}"; do
        if [[ "${SOURCE_STATE[$module_id]}" == "outdated" ]]; then
            outdated+=("$module_id")
        fi
    done

    __check_answers outdated

    if (( named && ${#__UPGRADE_PROBLEMS[@]} > 0 )); then
        log_error "nothing was upgraded"

        return 1
    fi

    for module_id in "${outdated[@]}"; do
        if [[ -z "${__UPGRADE_PROBLEMS[$module_id]:-}" ]]; then
            ready+=("$module_id")
        fi
    done

    if (( ${#ready[@]} == 0 )); then
        __correct_versions "${valid[@]}" || return $?

        if (( ${#__UPGRADE_PROBLEMS[@]} == 0 )); then
            log_info "nothing to upgrade"

            return 0
        fi

        # No module is ready, so this only reports.
        __upgrade_or_report "${ids[@]}"
        report_print

        return $?
    fi

    __print_versions "${ready[@]}"

    if (( ! options[YES] )); then
        __confirm "$ask" "${ready[@]}" || return $?
    fi

    __start "${options[SILENT]}" "${ready[@]}" || return $?
    __upgrade_or_report "${ids[@]}"
    __correct_versions "${valid[@]}" || return $?
    report_print
}

main "$@"
