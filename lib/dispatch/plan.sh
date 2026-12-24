#!/usr/bin/env bash
#
# What installing modules would do: whether each one is installed, the action that follows, and its answers. Read-only.
# This is the only library that picks a strategy's functions for a module.

if [[ -n "${__MP_DISPATCH_PLAN_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_DISPATCH_PLAN_LOADED=1

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/jq.sh
source "$MP_LIB/core/jq.sh"
# shellcheck source=lib/core/module.sh
source "$MP_LIB/core/module.sh"
# shellcheck source=lib/core/registry.sh
source "$MP_LIB/core/registry.sh"
# shellcheck source=lib/core/hooks.sh
source "$MP_LIB/core/hooks.sh"
# shellcheck source=lib/core/questions.sh
source "$MP_LIB/core/questions.sh"
# shellcheck source=lib/core/answers.sh
source "$MP_LIB/core/answers.sh"
# shellcheck source=lib/core/table.sh
source "$MP_LIB/core/table.sh"
# shellcheck source=lib/strategy/package.sh
source "$MP_LIB/strategy/package.sh"

# Results of plan_build; see there.
declare -ga PLAN_IDS=()
declare -gA PLAN_ACTION=()
declare -gA PLAN_ANSWERS=()
declare -gA PLAN_MISSING=()

##
# plan_detect <id>
#
# Checks whether a module is installed: by its installed.sh when it has one, else by its registry entry and the
# strategy recorded there. Call it in the shell whose EXIT trap runs hook_cleanup.
#
# Parameters:
#   id    Module ID.
#
# Returns:
#   1 when the module is not installed.
#   2 when that cannot be found out (logged).
#
plan_detect() {
    local plan_id="$1"

    # shellcheck disable=SC2034 # filled and read through namerefs
    local -A plan_registry

    if hook_exists "$plan_id" installed.sh; then
        __plan_run_installed "$plan_id"

        return $?
    fi

    registry_exists "$plan_id" || return 1
    registry_load "$plan_id" plan_registry || return 2

    case "${plan_registry[STRATEGY]}" in
        package) package_detect "$plan_id" plan_registry ;;
        *)
            log_error "[$plan_id] strategy ${plan_registry[STRATEGY]} is not supported yet"

            return 2
            ;;
    esac
}

##
# plan_version <registry_name> <result_name>
#
# Finds the version of a recorded module that is installed now. APT updates packages without mp, so it can differ from
# the recorded one; every other strategy has only the recorded one.
#
# Parameters:
#   registry_name    Associative array filled by registry_load.
#   result_name      Variable to fill; empty when the version is not known.
#
# Returns:
#   1 when the version is not known.
#   2 when it cannot be found out (logged).
#
# shellcheck disable=SC2034 # plan_result_ref fills the caller's variable
plan_version() {
    local -n plan_registry_ref="$1"
    local -n plan_result_ref="$2"

    case "${plan_registry_ref[STRATEGY]}" in
        package) package_version "$1" "$2" ;;
        *)
            plan_result_ref="${plan_registry_ref[VERSION]:-}"
            [[ -n "$plan_result_ref" ]]
            ;;
    esac
}

##
# plan_build <ids_name> <given_name> [--force]
#
# Decides what installing each module would do, and finds its answers without asking. Call it in the shell whose EXIT
# trap runs hook_cleanup.
#
# Parameters:
#   ids_name      Indexed array of module IDs, loaded with resolve_load.
#   given_name    Associative array filled by the answers_read_* functions.
#   --force       Reinstall modules that are installed, instead of skipping them.
#
# Results (library-owned; callers must not modify them):
#   PLAN_IDS        The planned modules, in the order of ids_name. A module that failed is left out.
#   PLAN_ACTION     Keyed by ID: install, skip or reinstall.
#   PLAN_ANSWERS    Keyed by <id>.<NAME>: the answers as text, secrets included. None for a skipped module.
#   PLAN_MISSING    Keyed by ID: the questions that need an answer and have none, newline-joined; empty without any.
#
# Returns:
#   1 when a module failed (logged).
#   2 when an option is unknown.
#
# shellcheck disable=SC2034 # callers read the PLAN_* arrays
plan_build() {
    local -n plan_ids_ref="$1"
    local plan_given_name="$2"
    shift 2

    local -A plan_answers
    local -a plan_missing
    local plan_force=0
    local plan_id
    local plan_name
    local plan_status
    local plan_failed=0

    PLAN_IDS=()
    PLAN_ACTION=()
    PLAN_ANSWERS=()
    PLAN_MISSING=()

    while (( $# > 0 )); do
        case "$1" in
            --force) plan_force=1 ;;
            *)
                log_error "plan_build: unknown option $1"

                return 2
                ;;
        esac

        shift
    done

    for plan_id in "${plan_ids_ref[@]}"; do
        # The strategy of the catalog, which would install the module; plan_detect checks the recorded one, which can
        # differ. Not needed any more once every strategy exists (04), because module_load refuses unknown ones.
        if [[ "${MODULE_STRATEGY[$plan_id]}" != "package" ]]; then
            log_error "[$plan_id] strategy ${MODULE_STRATEGY[$plan_id]} is not supported yet"
            plan_failed=1
            continue
        fi

        plan_status=0
        plan_detect "$plan_id" || plan_status=$?

        if (( plan_status > 1 )); then
            plan_failed=1
            continue
        fi

        if (( plan_status == 0 && ! plan_force )); then
            __plan_warn_given "$plan_id" "$plan_given_name"
            PLAN_IDS+=("$plan_id")
            PLAN_ACTION[$plan_id]=skip
            PLAN_MISSING[$plan_id]=""
            continue
        fi

        if ! answers_resolve "$plan_id" "$plan_given_name" plan_answers plan_missing; then
            plan_failed=1
            continue
        fi

        PLAN_IDS+=("$plan_id")
        PLAN_ACTION[$plan_id]=install

        if (( plan_status == 0 )); then
            PLAN_ACTION[$plan_id]=reinstall
        fi

        for plan_name in "${!plan_answers[@]}"; do
            PLAN_ANSWERS["$plan_id.$plan_name"]="${plan_answers[$plan_name]}"
        done

        printf -v plan_name '%s\n' "${plan_missing[@]}"
        PLAN_MISSING[$plan_id]="${plan_name%$'\n'}"
    done

    return "$plan_failed"
}

##
# plan_print [--porcelain]
#
# Prints the plan of the last plan_build call. A secret is shown as ***.
#
# Parameters:
#   --porcelain    Tab-separated rows without a header: id, action, source, strategy and answers, one JSON object or -.
#
# Output:
#   One line per module; a table with a header without --porcelain.
#
# Returns:
#   1 when jq is missing or fails (logged).
#   2 when an option is unknown.
#
# shellcheck disable=SC2034 # plan_rows is read through a nameref
plan_print() {
    local -a plan_rows=($'ID\tACTION\tSOURCE\tSTRATEGY\tANSWERS')
    local plan_porcelain=0
    local plan_id
    local plan_cell
    local plan_row

    if (( $# > 0 )); then
        if [[ "$1" != "--porcelain" || $# -ne 1 ]]; then
            log_error "plan_print: unknown option $*"

            return 2
        fi

        plan_porcelain=1
        plan_rows=()
    fi

    for plan_id in "${PLAN_IDS[@]}"; do
        if (( plan_porcelain )); then
            __plan_answers_json "$plan_id" plan_cell || return $?
        else
            __plan_answers_text "$plan_id" plan_cell
        fi

        printf -v plan_row '%s\t%s\t%s\t%s\t%s' "$plan_id" "${PLAN_ACTION[$plan_id]}" "${MODULE_SOURCE[$plan_id]}" \
            "${MODULE_STRATEGY[$plan_id]}" "$plan_cell"
        plan_rows+=("$plan_row")
    done

    if (( ! plan_porcelain )); then
        table_render plan_rows
    elif (( ${#plan_rows[@]} > 0 )); then
        printf '%s\n' "${plan_rows[@]}"
    fi
}

# Runs installed.sh and returns 0, 1 or 2 as plan_detect does. It gets no answers, because reading them needs jq (D74),
# and its output goes to stderr, because stdout may be --porcelain.
__plan_run_installed() {
    local plan_id="$1"

    # shellcheck disable=SC2034 # filled and read through namerefs
    local -A plan_env
    local plan_status=0

    hook_env "$plan_id" detect plan_env || return 2
    hook_run "$plan_id" installed.sh plan_env >&2 || plan_status=$?

    if (( plan_status > 1 )); then
        log_error "[$plan_id] installed.sh failed with status $plan_status"

        return 2
    fi

    return "$plan_status"
}

# Warns when an answer was given for a module that is skipped (D73).
__plan_warn_given() {
    local plan_id="$1"
    local -n plan_given_ref="$2"

    local plan_key

    for plan_key in "${!plan_given_ref[@]}"; do
        if [[ "$plan_key" == "$plan_id".* ]]; then
            log_warn "[$plan_id] is already installed, so the answers given for it are not used;" \
                "--force installs it again"

            return 0
        fi
    done
}

##
# __plan_records <id> <result_name>
#
# Fills an array with the name, type and text of each answer to show, in the order of the questions. The type of a
# question without an answer is "missing". A secret is masked here, so its text goes no further.
#
# shellcheck disable=SC2034 # plan_records_ref fills the caller's array
__plan_records() {
    local plan_id="$1"
    local -n plan_records_ref="$2"

    local plan_name
    local plan_key

    plan_records_ref=()

    while IFS= read -r plan_name; do
        plan_key="$plan_id.$plan_name"

        if [[ -n "$plan_name" && $'\n'"${PLAN_MISSING[$plan_id]}"$'\n' == *$'\n'"$plan_name"$'\n'* ]]; then
            plan_records_ref+=("$plan_name" missing "")
        elif [[ -n "${PLAN_ANSWERS[$plan_key]+set}" && "${QUESTION_TYPE[$plan_key]}" == "secret" ]]; then
            plan_records_ref+=("$plan_name" secret "***")
        elif [[ -n "${PLAN_ANSWERS[$plan_key]+set}" ]]; then
            plan_records_ref+=("$plan_name" "${QUESTION_TYPE[$plan_key]}" "${PLAN_ANSWERS[$plan_key]}")
        fi
    done <<< "${QUESTION_NAMES[$plan_id]}"
}

# Fills a variable with the table cell of a module's answers, or "-".
# shellcheck disable=SC2034 # plan_cell_ref fills the caller's variable
__plan_answers_text() {
    local -n plan_cell_ref="$2"

    local -a plan_records
    local plan_index
    local plan_text=""

    __plan_records "$1" plan_records

    for (( plan_index = 0; plan_index < ${#plan_records[@]}; plan_index += 3 )); do
        plan_text+="${plan_text:+, }${plan_records[plan_index]}="

        if [[ "${plan_records[plan_index + 1]}" == "missing" ]]; then
            plan_text+="?"
        else
            plan_text+="${plan_records[plan_index + 2]}"
        fi
    done

    # A tab would shift the columns.
    plan_cell_ref="${plan_text//[[:cntrl:]]/ }"
    plan_cell_ref="${plan_cell_ref:--}"
}

# Fills a variable with the --porcelain cell of a module's answers, or "-". Returns 1 when jq is missing or fails
# (logged).
# shellcheck disable=SC2034 # plan_cell_ref fills the caller's variable
__plan_answers_json() {
    local -n plan_cell_ref="$2"

    local -a plan_records

    plan_cell_ref="-"
    __plan_records "$1" plan_records
    (( ${#plan_records[@]} > 0 )) || return 0
    jq_require "the answers of --porcelain" --id "$1" || return $?

    if ! plan_cell_ref="$(jq -L "$MP_LIB/jq" -nc --rawfile records <(printf '%s\0' "${plan_records[@]}") \
        -f "$MP_LIB/jq/plan-answers.jq")"; then
        log_error "[$1] cannot print the answers"

        return 1
    fi
}
