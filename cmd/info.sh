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
# shellcheck source=lib/dispatch/plan.sh
source "$MP_LIB/dispatch/plan.sh"

# The common keys in display order, with their labels. The source and strategy keys follow, labelled with their own
# names. CATEGORY, which shows the category's name, is handled on its own.
readonly -a __INFO_KEYS=(NAME DESCRIPTION CATEGORY VENDOR HOMEPAGE ALIAS TAG CLI SOURCE STRATEGY UPDATE PURGE_PATH)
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
    [UPDATE]="Update"
    [PURGE_PATH]="Purge paths"
)

# The installed state in the order of its --porcelain rows.
readonly -a __INFO_STATE_KEYS=(INSTALLED INSTALLED_VERSION RECORDED_VERSION INSTALLED_AT)

##
# __parse_args <options_name> <args_name> [arg...]
#
# Stores the switches in options[HELP] and options[PORCELAIN] (1 or 0) and the targets in args.
#
# Returns:
#   2 on an unknown option.
#
# shellcheck disable=SC2034 # options_ref and args_ref fill the caller's arrays
__parse_args() {
    local -n options_ref="$1"
    local -n args_ref="$2"
    shift 2

    local arg

    options_ref=(
        [HELP]=0
        [PORCELAIN]=0
    )

    args_ref=()

    for arg in "$@"; do
        case "$arg" in
            -h | --help)
                options_ref[HELP]=1
                ;;
            --porcelain)
                options_ref[PORCELAIN]=1
                ;;
            -*)
                log_error "Unknown option: $arg. Run 'mp help info' for usage."

                return 2
                ;;
            *)
                args_ref+=("$arg")
                ;;
        esac
    done
}

# Returns 2 when there is no target.
__validate_options() {
    local -n valid_args_ref="$1"

    if (( ${#valid_args_ref[@]} == 0 )); then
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
#                 INSTALLED_VERSION, RECORDED_VERSION and INSTALLED_AT when they are known.
#
# Returns:
#   1 when the state cannot be found out (logged); the array is empty then.
#
# shellcheck disable=SC2034 # recorded is filled and read through namerefs
__read_state() {
    local id="$1"
    local -n state_ref="$2"

    local -A recorded
    local version=""
    local detected=0

    state_ref=()
    plan_detect "$id" || detected=$?

    if (( detected > 1 )); then
        return 1
    fi

    if (( detected == 1 )); then
        state_ref[INSTALLED]=0

        return 0
    fi

    # Only installed.sh can find a module that is not recorded.
    if registry_exists "$id"; then
        registry_load "$id" recorded || return 1
        plan_version recorded version || (( $? == 1 )) || return 1
        state_ref[INSTALLED_AT]="${recorded[INSTALLED_AT]}"

        if [[ -n "${recorded[VERSION]:-}" ]]; then
            state_ref[RECORDED_VERSION]="${recorded[VERSION]}"
        fi

        if [[ -n "$version" ]]; then
            state_ref[INSTALLED_VERSION]="$version"
        fi

        if [[ -n "$version" && -n "${recorded[VERSION]:-}" && "$version" != "${recorded[VERSION]}" ]]; then
            log_warn "[$id] the installed version $version differs from the recorded ${recorded[VERSION]}"
        fi
    fi

    state_ref[INSTALLED]=1
}

# Prints the state of an installed or not installed module as one text, such as "yes (1.2, recorded 1.1, 2026-12-22)".
__state_text() {
    local -n text_state_ref="$1"

    local version="${text_state_ref[INSTALLED_VERSION]:-}"
    local recorded="${text_state_ref[RECORDED_VERSION]:-}"
    local day="${text_state_ref[INSTALLED_AT]:-}"
    local text="$version"

    if (( ! text_state_ref[INSTALLED] )); then
        printf 'no'

        return 0
    fi

    if [[ -n "$recorded" && "$recorded" != "$version" ]]; then
        text+="${text:+, }recorded $recorded"
    fi

    if [[ -n "$day" ]]; then
        text+="${text:+, }${day%%T*}"
    fi

    printf 'yes%s' "${text:+ ($text)}"
}

# Prints the --porcelain rows of one module: id, key and value, keys in schema order, one row per value; then one
# QUESTION row per question and the known keys of its state.
__print_porcelain() {
    local id="$1"
    local -n porcelain_conf_ref="$2"
    local -n porcelain_state_ref="$3"

    local -a values
    local key
    local value

    schema_keys "${porcelain_conf_ref[SOURCE]}" "${porcelain_conf_ref[STRATEGY]}" || return $?

    for key in "${SCHEMA_ALLOWED[@]}"; do
        if [[ -z "${porcelain_conf_ref[$key]+set}" ]]; then
            continue
        fi

        mapfile -t values <<< "${porcelain_conf_ref[$key]}"

        for value in "${values[@]}"; do
            printf '%s\t%s\t%s\n' "$id" "$key" "$value"
        done
    done

    if [[ -n "${QUESTION_NAMES[$id]}" ]]; then
        while IFS= read -r value; do
            printf '%s\tQUESTION\t%s\n' "$id" "$value"
        done <<< "${QUESTION_NAMES[$id]}"
    fi

    for key in "${__INFO_STATE_KEYS[@]}"; do
        if [[ -n "${porcelain_state_ref[$key]+set}" ]]; then
            printf '%s\t%s\t%s\n' "$id" "$key" "${porcelain_state_ref[$key]}"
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
    local id="$1"
    local -n block_conf_ref="$2"
    local -n block_state_ref="$3"

    local -A category
    local -A shown=()
    local -a labels=("ID")
    local -a values=("$id")
    local -a ordered
    local key
    local label
    local value
    local index
    local width=0
    local status=0

    schema_keys "${block_conf_ref[SOURCE]}" "${block_conf_ref[STRATEGY]}" || return $?

    ordered=("${__INFO_KEYS[@]}")

    for key in "${__INFO_KEYS[@]}"; do
        shown[$key]=1
    done

    for key in "${SCHEMA_ALLOWED[@]}"; do
        if [[ -z "${shown[$key]:-}" ]]; then
            ordered+=("$key")
        fi
    done

    for key in "${ordered[@]}"; do
        if [[ -z "${block_conf_ref[$key]+set}" ]]; then
            continue
        fi

        value="${block_conf_ref[$key]//$'\n'/, }"

        if [[ "$key" == "CATEGORY" ]]; then
            if category_load "$value" category; then
                value="${category[NAME]} ($value)"
            else
                status=1
            fi
        fi

        labels+=("${__INFO_LABELS[$key]:-$key}")
        values+=("$value")
    done

    if [[ -n "${QUESTION_NAMES[$id]}" ]]; then
        value=""

        while IFS= read -r key; do
            value+="${value:+, }$key (${QUESTION_TYPE[$id.$key]})"
        done <<< "${QUESTION_NAMES[$id]}"

        labels+=("Questions")
        values+=("$value")
    fi

    if [[ -n "${block_state_ref[INSTALLED]:-}" ]]; then
        labels+=("Installed")
        values+=("$(__state_text block_state_ref)")
    fi

    for label in "${labels[@]}"; do
        if (( ${#label} > width )); then
            width=${#label}
        fi
    done

    for index in "${!labels[@]}"; do
        printf '%-*s %s\n' $(( width + 1 )) "${labels[index]}:" "${values[index]}"
    done

    return "$status"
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
    local id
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
    trap hook_cleanup EXIT

    for id in "${invalid[@]}"; do
        is_invalid[$id]=1
    done

    for id in "${ids[@]}"; do
        if [[ -n "${is_invalid[$id]:-}" ]] || ! module_load "$id" conf || ! questions_load "$id"; then
            status=1
            continue
        fi

        # Without its state, a module is still worth showing.
        __read_state "$id" state || status=1

        if (( options[PORCELAIN] )); then
            __print_porcelain "$id" conf state || status=1
            continue
        fi

        if (( printed )); then
            printf '\n'
        fi

        __print_block "$id" conf state || status=1
        printed=1
    done

    return "$status"
}

main "$@"
