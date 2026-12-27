#!/usr/bin/env bash
#
# What installing modules would do: whether each one is installed, the action that follows, and its answers. Changes
# nothing, and asks only with --ask.

if [[ -n "${__MP_DISPATCH_PLAN_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_DISPATCH_PLAN_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/jq.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/module.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/registry.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/hooks.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/questions.sh"
# shellcheck source=lib/core/answers.sh
source "$MP_LIB/core/answers.sh"
# shellcheck source=lib/core/table.sh
source "$MP_LIB/core/table.sh"
# shellcheck source=lib/dispatch/strategy.sh
source "$MP_LIB/dispatch/strategy.sh"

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
    local module_id="$1"

    # shellcheck disable=SC2034 # filled and read through namerefs
    local -A registry

    if hook_exists "$module_id" installed.sh; then
        __plan_run_installed "$module_id"

        return $?
    fi

    registry_exists "$module_id" || return 1
    registry_load "$module_id" registry || return 2

    strategy_detect "$module_id" registry
}

##
# plan_build <ids_name> <given_name> [--force] [--ask]
#
# Decides what installing each module would do, and finds its answers. Every module is detected before the answers of
# the first one are resolved. Call it in the shell whose EXIT trap runs hook_cleanup.
#
# Parameters:
#   ids_name      Indexed array of module IDs, loaded with resolve_load.
#   given_name    Associative array filled by the answers_read_* functions.
#   --force       Reinstall modules that are installed, instead of skipping them.
#   --ask         Somebody is at the terminal: ask for the answers that are not given. A module that fails then ends the
#                 function at once, before the first question when it is not about an answer (D89), and the results are
#                 incomplete. mp plan never uses it; mp install does, unless --non-interactive is given or stdin is not
#                 a terminal.
#
# Results (library-owned; callers must not modify them):
#   PLAN_IDS        The planned modules, in the order of ids_name. A module that failed is left out.
#   PLAN_ACTION     Keyed by ID: install, skip or reinstall.
#   PLAN_ANSWERS    Keyed by <id>.<NAME>: the answers as text, secrets included. None for a skipped module.
#   PLAN_MISSING    Keyed by ID: the questions that need an answer and have none, newline-joined; empty without any.
#
# Returns:
#   1 when a module failed (logged), or the user cancelled a prompt.
#   2 when an option is unknown.
#
# shellcheck disable=SC2034,SC2178 # callers read the PLAN_* arrays
plan_build() {
    local -n ids_ref="$1"
    local _given_name="$2"
    shift 2

    local -a _targets=()
    local -a _resolve_args=()
    local _force=0
    local module_id
    local _failed=0

    PLAN_IDS=()
    PLAN_ACTION=()
    PLAN_ANSWERS=()
    PLAN_MISSING=()

    while (( $# > 0 )); do
        case "$1" in
            --force) _force=1 ;;
            --ask) _resolve_args=(--ask) ;;
            *)
                log_error "plan_build: unknown option $1"

                return 2
                ;;
        esac

        shift
    done

    for module_id in "${ids_ref[@]}"; do
        if __plan_find_action "$module_id" "$_force"; then
            _targets+=("$module_id")
        else
            _failed=1
        fi
    done

    if (( _failed && ${#_resolve_args[@]} > 0 )); then
        return 1
    fi

    for module_id in "${_targets[@]}"; do
        if [[ "${PLAN_ACTION[$module_id]}" == "skip" ]]; then
            __plan_warn_given "$module_id" "$_given_name"
            PLAN_MISSING[$module_id]=""
        elif ! __plan_find_answers "$module_id" "$_given_name" "${_resolve_args[@]}"; then
            if (( ${#_resolve_args[@]} > 0 )); then
                return 1
            fi

            _failed=1
            continue
        fi

        PLAN_IDS+=("$module_id")
    done

    return "$_failed"
}

##
# plan_answers <id> <answers_name>
#
# Copies the answers of one module out of the plan.
#
# Parameters:
#   id              Module ID from PLAN_IDS.
#   answers_name    Associative array to fill, reset first, keyed by question name.
#
# shellcheck disable=SC2034,SC2178 # answers_ref fills the caller's array
plan_answers() {
    local module_id="$1"
    local -n answers_ref="$2"

    local _name

    answers_ref=()

    while IFS= read -r _name; do
        if [[ -n "$_name" && -n "${PLAN_ANSWERS[$module_id.$_name]+set}" ]]; then
            answers_ref["$_name"]="${PLAN_ANSWERS[$module_id.$_name]}"
        fi
    done <<< "${QUESTION_NAMES[$module_id]:-}"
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
# shellcheck disable=SC2034 # rows is read through a nameref
plan_print() {
    local -a rows=($'ID\tACTION\tSOURCE\tSTRATEGY\tANSWERS')
    local porcelain=0
    local module_id
    local cell
    local row

    if (( $# > 0 )); then
        if [[ "$1" != "--porcelain" || $# -ne 1 ]]; then
            log_error "plan_print: unknown option $*"

            return 2
        fi

        porcelain=1
        rows=()
    fi

    for module_id in "${PLAN_IDS[@]}"; do
        if (( porcelain )); then
            __plan_answers_json "$module_id" cell || return $?
        else
            __plan_answers_text "$module_id" cell
        fi

        printf -v row '%s\t%s\t%s\t%s\t%s' "$module_id" "${PLAN_ACTION[$module_id]}" "${MODULE_SOURCE[$module_id]}" \
            "${MODULE_STRATEGY[$module_id]}" "$cell"
        rows+=("$row")
    done

    if (( ! porcelain )); then
        table_render rows
    elif (( ${#rows[@]} > 0 )); then
        printf '%s\n' "${rows[@]}"
    fi
}

# Detects a module and sets its PLAN_ACTION: __plan_find_action <id> <force>. Returns 1 when that fails (logged).
__plan_find_action() {
    local module_id="$1"
    local force="$2"

    local status=0

    # The strategy of the catalog, which would install the module; plan_detect checks the recorded one, which can
    # differ.
    strategy_check "$module_id" "${MODULE_STRATEGY[$module_id]}" || return 1

    plan_detect "$module_id" || status=$?

    if (( status > 1 )); then
        return 1
    fi

    if (( status == 1 )); then
        PLAN_ACTION[$module_id]=install
    elif (( force )); then
        PLAN_ACTION[$module_id]=reinstall
    else
        PLAN_ACTION[$module_id]=skip
    fi
}

##
# __plan_find_answers <id> <given_name> [--ask]
#
# Fills PLAN_ANSWERS and PLAN_MISSING for a module. When no answer is missing, it also checks that every required key of
# module.conf has a value left, which would otherwise fail only during the install.
#
# Returns:
#   1 when the module failed (logged), or the user cancelled a prompt.
#
# shellcheck disable=SC2034 # found_config is filled and read through namerefs
__plan_find_answers() {
    local module_id="$1"
    local _given_name="$2"
    shift 2

    local -A found_answers
    local -a found_missing
    local -A found_config
    local _name

    answers_resolve "$module_id" "$_given_name" found_answers found_missing "$@" || return 1

    if [[ -n "${QUESTION_NAMES[$module_id]:-}" ]] && (( ${#found_missing[@]} == 0 )); then
        module_load "$module_id" found_config || return 1
        answers_substitute "$module_id" found_config found_answers || return 1
    fi

    for _name in "${!found_answers[@]}"; do
        PLAN_ANSWERS["$module_id.$_name"]="${found_answers[$_name]}"
    done

    printf -v _name '%s\n' "${found_missing[@]}"
    PLAN_MISSING[$module_id]="${_name%$'\n'}"
}

# Runs installed.sh and returns 0, 1 or 2 as plan_detect does. It gets no answers, because reading them needs jq (D74),
# and its output goes to stderr, because stdout may be --porcelain.
__plan_run_installed() {
    local module_id="$1"

    # shellcheck disable=SC2034 # filled and read through namerefs
    local -A env
    local status=0

    hook_env "$module_id" detect env || return 2
    hook_run "$module_id" installed.sh env >&2 || status=$?

    if (( status > 1 )); then
        log_error "[$module_id] installed.sh failed with status $status"

        return 2
    fi

    return "$status"
}

# Warns when an answer was given for a module that is skipped (D73).
# shellcheck disable=SC2178 # given_ref is a nameref
__plan_warn_given() {
    local module_id="$1"
    local -n given_ref="$2"

    local _key

    for _key in "${!given_ref[@]}"; do
        if [[ "$_key" == "$module_id".* ]]; then
            log_warn "[$module_id] is already installed, so the answers given for it are not used;" \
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
# shellcheck disable=SC2034,SC2178 # records_ref fills the caller's array
__plan_records() {
    local module_id="$1"
    local -n records_ref="$2"

    local _name
    local _key

    records_ref=()

    while IFS= read -r _name; do
        _key="$module_id.$_name"

        if [[ -n "$_name" && $'\n'"${PLAN_MISSING[$module_id]}"$'\n' == *$'\n'"$_name"$'\n'* ]]; then
            records_ref+=("$_name" missing "")
        elif [[ -n "${PLAN_ANSWERS[$_key]+set}" && "${QUESTION_TYPE[$_key]}" == "secret" ]]; then
            records_ref+=("$_name" secret "***")
        elif [[ -n "${PLAN_ANSWERS[$_key]+set}" ]]; then
            records_ref+=("$_name" "${QUESTION_TYPE[$_key]}" "${PLAN_ANSWERS[$_key]}")
        fi
    done <<< "${QUESTION_NAMES[$module_id]}"
}

# Fills a variable with the table cell of a module's answers, or "-".
# shellcheck disable=SC2034 # cell_ref fills the caller's variable
__plan_answers_text() {
    local -n cell_ref="$2"

    local -a plan_records
    local _index
    local _text=""

    __plan_records "$1" plan_records

    for (( _index = 0; _index < ${#plan_records[@]}; _index += 3 )); do
        _text+="${_text:+, }${plan_records[_index]}="

        if [[ "${plan_records[_index + 1]}" == "missing" ]]; then
            _text+="?"
        else
            _text+="${plan_records[_index + 2]}"
        fi
    done

    # A tab would shift the columns.
    cell_ref="${_text//[[:cntrl:]]/ }"
    cell_ref="${cell_ref:--}"
}

# Fills a variable with the --porcelain cell of a module's answers, or "-". Returns 1 when jq is missing or fails
# (logged).
# shellcheck disable=SC2034 # cell_ref fills the caller's variable
__plan_answers_json() {
    local -n cell_ref="$2"

    local -a plan_records

    cell_ref="-"
    __plan_records "$1" plan_records
    (( ${#plan_records[@]} > 0 )) || return 0
    jq_require "the answers of --porcelain" --id "$1" || return $?

    if ! cell_ref="$(jq -L "$MP_LIB/jq" -nc --rawfile records <(printf '%s\0' "${plan_records[@]}") \
        -f "$MP_LIB/jq/plan-answers.jq")"; then
        log_error "[$1] cannot print the answers"

        return 1
    fi
}
