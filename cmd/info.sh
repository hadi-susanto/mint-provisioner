#!/usr/bin/env bash
set -euo pipefail

# mp info: the module.conf, the questions and the installed state of each target, as labelled lines or as --porcelain
# rows.

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/category.sh
source "$MP_LIB/core/category.sh"
# shellcheck source=lib/core/module.sh
source "$MP_LIB/core/module.sh"
# shellcheck source=lib/core/notes.sh
source "$MP_LIB/core/notes.sh"
# shellcheck source=lib/core/schema.sh
source "$MP_LIB/core/schema.sh"
# shellcheck source=lib/core/resolver.sh
source "$MP_LIB/core/resolver.sh"
# shellcheck source=lib/core/questions.sh
source "$MP_LIB/core/questions.sh"
# shellcheck source=lib/core/registry.sh
source "$MP_LIB/core/registry.sh"
# shellcheck source=lib/core/hooks.sh
source "$MP_LIB/core/hooks.sh"
# shellcheck source=lib/dispatch/strategy.sh
source "$MP_LIB/dispatch/strategy.sh"
# shellcheck source=lib/dispatch/detect.sh
source "$MP_LIB/dispatch/detect.sh"
# shellcheck source=lib/dispatch/source.sh
source "$MP_LIB/dispatch/source.sh"

# The common keys in display order, with their labels. The source and strategy keys follow, labelled with their own
# names. CATEGORY, which shows the category's name, is handled on its own.
readonly -a __INFO_KEYS=(NAME DESCRIPTION CATEGORY VENDOR HOMEPAGE ALIAS TAG CLI SOURCE STRATEGY PURGE_PATH)
declare -rA __INFO_LABELS=(
    [NAME]="Name"
    [DESCRIPTION]="Description"
    [CATEGORY]="Category"
    [VENDOR]="Vendor"
    [HOMEPAGE]="Homepage"
    [ALIAS]="Aliases"
    [TAG]="Tags"
    [CLI]="CLI"
    [SOURCE]="Source"
    [STRATEGY]="Strategy"
    [PURGE_PATH]="Purge paths"
)

# The installed state in the order of its --porcelain rows.
readonly -a __INFO_STATE_KEYS=(INSTALLED INSTALLED_VERSION RECORDED_VERSION INSTALLED_AT LATEST_VERSION HELD)

##
# __parse_args <options_name> <args_name> [arg...]
#
# Stores the switches in options[HELP], options[LATEST] and options[PORCELAIN] (1 or 0) and the targets in args.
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
        [LATEST]=0
        [PORCELAIN]=0
    )

    args_ref=()

    for _arg in "$@"; do
        case "$_arg" in
            -h | --help)
                options_ref[HELP]=1
                ;;
            --latest)
                options_ref[LATEST]=1
                ;;
            --porcelain)
                options_ref[PORCELAIN]=1
                ;;
            -*)
                log_error "Unknown option: $_arg. Run 'mp help info' for usage."

                return 2
                ;;
            *)
                args_ref+=("$_arg")
                ;;
        esac
    done
}

# Returns 2 when there is no target.
# shellcheck disable=SC2178 # args_ref is a nameref
__validate_options() {
    local -n args_ref="$1"

    if (( ${#args_ref[@]} == 0 )); then
        log_error "No module given. Run 'mp help info' for usage."

        return 2
    fi
}

##
# __read_state <id> <state_name>
#
# Finds out whether a module is installed, and with which version. Warns when the installed version is not the recorded
# one (D75).
#
# Parameters:
#   id            Module ID.
#   state_name    Associative array to fill, reset first: INSTALLED (1 or 0), and for an installed module
#                 INSTALLED_VERSION, RECORDED_VERSION and INSTALLED_AT when they are known. HELD (1 or 0) only for a
#                 module that is recorded.
#
# Returns:
#   1 when the state cannot be found out (logged); the array is empty then.
#
# shellcheck disable=SC2034 # state_registry is filled and read through namerefs
__read_state() {
    local module_id="$1"
    local -n state_ref="$2"

    local -A state_registry
    local state_version=""
    local _detected=0

    state_ref=()
    detect_module "$module_id" || _detected=$?

    if (( _detected > 1 )); then
        return 1
    fi

    if (( _detected == 1 )); then
        state_ref[INSTALLED]=0

        return 0
    fi

    # Only installed.sh can find a module that is not recorded.
    if registry_exists "$module_id"; then
        registry_load "$module_id" state_registry || return 1
        strategy_version state_registry state_version || (( $? == 1 )) || return 1
        state_ref[INSTALLED_AT]="${state_registry[INSTALLED_AT]}"
        state_ref[HELD]=0

        if strategy_held state_registry; then
            state_ref[HELD]=1
        fi

        if [[ -n "${state_registry[VERSION]:-}" ]]; then
            state_ref[RECORDED_VERSION]="${state_registry[VERSION]}"
        fi

        if [[ -n "$state_version" ]]; then
            state_ref[INSTALLED_VERSION]="$state_version"
        fi

        if [[ -n "$state_version" && -n "${state_registry[VERSION]:-}" \
            && "$state_version" != "${state_registry[VERSION]}" ]]; then
            log_warn "[$module_id] the installed version $state_version differs from the recorded" \
                "${state_registry[VERSION]}"
        fi
    fi

    state_ref[INSTALLED]=1
}

# Adds LATEST_VERSION to the state of an installed module: __find_latest <id> <state_name>. Adds nothing for a module
# that only its installed.sh finds. Returns 1 when the version cannot be found (logged).
# shellcheck disable=SC2034,SC2178 # latest_ids is read, and state_ref filled, through a nameref
__find_latest() {
    local module_id="$1"
    local -n state_ref="$2"

    local -a latest_ids=("$module_id")

    source_find_states latest_ids || return 1

    if [[ -n "${SOURCE_LATEST[$module_id]}" ]]; then
        state_ref[LATEST_VERSION]="${SOURCE_LATEST[$module_id]}"
    fi
}

# Prints the state of an installed or not installed module as one text, such as "yes (1.2, recorded 1.1, latest
# 1.3, on hold, 2026-12-22)".
# shellcheck disable=SC2128,SC2178 # state_ref is a nameref
__state_text() {
    local -n state_ref="$1"

    local _version="${state_ref[INSTALLED_VERSION]:-}"
    local _recorded="${state_ref[RECORDED_VERSION]:-}"
    local _latest="${state_ref[LATEST_VERSION]:-}"
    local _day="${state_ref[INSTALLED_AT]:-}"
    local _text="$_version"

    if (( ! state_ref[INSTALLED] )); then
        printf 'no'

        return 0
    fi

    if [[ -n "$_recorded" && "$_recorded" != "$_version" ]]; then
        _text+="${_text:+, }recorded $_recorded"
    fi

    if [[ -n "$_latest" ]]; then
        _text+="${_text:+, }latest $_latest"
    fi

    if (( ${state_ref[HELD]:-0} )); then
        _text+="${_text:+, }on hold"
    fi

    if [[ -n "$_day" ]]; then
        _text+="${_text:+, }${_day%%T*}"
    fi

    printf 'yes%s' "${_text:+ ($_text)}"
}

# Prints the --porcelain rows of one module: id, key and value, keys in schema order, one row per value; then one
# QUESTION row per question and the known keys of its state.
# shellcheck disable=SC2178 # conf_ref and state_ref are namerefs
__print_porcelain() {
    local module_id="$1"
    local -n conf_ref="$2"
    local -n state_ref="$3"

    local -a _values
    local _key
    local _value

    schema_keys "${conf_ref[SOURCE]}" "${conf_ref[STRATEGY]}" || return $?

    for _key in "${SCHEMA_ALLOWED[@]}"; do
        if [[ -z "${conf_ref[$_key]+set}" ]]; then
            continue
        fi

        mapfile -t _values <<< "${conf_ref[$_key]}"

        for _value in "${_values[@]}"; do
            printf '%s\t%s\t%s\n' "$module_id" "$_key" "$_value"
        done
    done

    if [[ -n "${QUESTION_NAMES[$module_id]}" ]]; then
        while IFS= read -r _value; do
            printf '%s\tQUESTION\t%s\n' "$module_id" "$_value"
        done <<< "${QUESTION_NAMES[$module_id]}"
    fi

    for _key in "${__INFO_STATE_KEYS[@]}"; do
        if [[ -n "${state_ref[$_key]+set}" ]]; then
            printf '%s\t%s\t%s\n' "$module_id" "$_key" "${state_ref[$_key]}"
        fi
    done
}

##
# __print_block <id> <conf_name> <state_name>
#
# Prints one module as "Label: value" lines with aligned labels. Repeatable values are joined with ", " and absent keys
# are left out. The names and types of the questions follow, then the installed state when it is known.
#
# Returns:
#   1 when the category file does not load (logged); the category is then shown by its ID alone.
#
__print_block() {
    local module_id="$1"
    local -n conf_ref="$2"
    local -n state_ref="$3"

    local -A block_category
    local -A _shown=()
    local -a _labels=("ID")
    local -a _values=("$module_id")
    local -a _ordered
    local _key
    local _label
    local _value
    local _index
    local _width=0
    local _status=0

    schema_keys "${conf_ref[SOURCE]}" "${conf_ref[STRATEGY]}" || return $?

    _ordered=("${__INFO_KEYS[@]}")

    for _key in "${__INFO_KEYS[@]}"; do
        _shown[$_key]=1
    done

    for _key in "${SCHEMA_ALLOWED[@]}"; do
        if [[ -z "${_shown[$_key]:-}" ]]; then
            _ordered+=("$_key")
        fi
    done

    for _key in "${_ordered[@]}"; do
        if [[ -z "${conf_ref[$_key]+set}" ]]; then
            continue
        fi

        _value="${conf_ref[$_key]//$'\n'/, }"

        if [[ "$_key" == "CATEGORY" ]]; then
            if category_load "$_value" block_category; then
                _value="${block_category[NAME]} ($_value)"
            else
                _status=1
            fi
        fi

        _labels+=("${__INFO_LABELS[$_key]:-$_key}")
        _values+=("$_value")
    done

    if [[ -n "${QUESTION_NAMES[$module_id]}" ]]; then
        _value=""

        while IFS= read -r _key; do
            _value+="${_value:+, }$_key (${QUESTION_TYPE[$module_id.$_key]})"
        done <<< "${QUESTION_NAMES[$module_id]}"

        _labels+=("Questions")
        _values+=("$_value")
    fi

    if [[ -n "${state_ref[INSTALLED]:-}" ]]; then
        _labels+=("Installed")
        _values+=("$(__state_text "$3")")
    fi

    for _label in "${_labels[@]}"; do
        if (( ${#_label} > _width )); then
            _width=${#_label}
        fi
    done

    for _index in "${!_labels[@]}"; do
        printf '%-*s %s\n' $(( _width + 1 )) "${_labels[_index]}:" "${_values[_index]}"
    done

    return "$_status"
}

# shellcheck disable=SC2034 # the arrays are filled and read through namerefs
main() {
    local -A options
    local -a args
    local -a categories
    local -a ids
    local -a invalid
    local -A is_invalid=()
    local -A conf
    local -A state
    local module_id
    local printed=0
    local status=0

    __parse_args options args "$@" || return $?

    if (( options[HELP] )); then
        exec bash "$MP_CMD/help.sh" info
    fi

    __validate_options args || return $?

    # Listing the categories first makes a bad MP_CATEGORIES one error, not one per module.
    category_ids categories || return $?
    resolve_targets ids invalid "${args[@]}" || return $?
    trap 'source_cleanup; hook_cleanup' EXIT

    # Without this trap, Bash goes on with the next module when a program turns Ctrl-C into a normal exit status. It
    # ignores further signals first: one that arrives before the EXIT trap starts would end mp without a cleanup.
    trap 'trap "" INT; exit 130' INT

    for module_id in "${invalid[@]}"; do
        is_invalid[$module_id]=1
    done

    for module_id in "${ids[@]}"; do
        if [[ -n "${is_invalid[$module_id]:-}" ]] \
            || ! module_load "$module_id" conf \
            || ! questions_load "$module_id"; then
            status=1
            continue
        fi

        # Without its state, a module is still worth showing.
        __read_state "$module_id" state || status=1

        if (( options[LATEST] && ${state[INSTALLED]:-0} )); then
            __find_latest "$module_id" state || status=1
        fi

        if (( options[PORCELAIN] )); then
            __print_porcelain "$module_id" conf state || status=1
            continue
        fi

        if (( printed )); then
            printf '\n'
        fi

        __print_block "$module_id" conf state || status=1
        notes_print "$module_id"
        printed=1
    done

    return "$status"
}

main "$@"
