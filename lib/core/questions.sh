#!/usr/bin/env bash
#
# The questions a module declares in modules/<id>/questions.json: loading and validating the file, the choices that come
# from choices.sh, and the rules an answer must meet. Nothing here asks: prompts belong to prompt.sh (D17).

if [[ -n "${__MP_CORE_QUESTIONS_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_QUESTIONS_LOADED=1

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/id.sh
source "$MP_LIB/core/id.sh"
# shellcheck source=lib/core/hooks.sh
source "$MP_LIB/core/hooks.sh"

# Seconds choices.sh may take.
readonly __QUESTIONS_CHOICES_TIMEOUT=10

# Common module.conf keys that commands show or use before any answer is known, so they hold no placeholder.
declare -gra __QUESTIONS_PLAIN_KEYS=(
    NAME DESCRIPTION CATEGORY TAG VENDOR HOMEPAGE ALIAS CLI SOURCE STRATEGY UPDATE
)

# Keys that may hold the reserved placeholder {VERSION}.
declare -gra __QUESTIONS_VERSION_KEYS=(ASSET SHA256_ASSET ASSET_EXTRA)

# Results of questions_load; see there. All but QUESTION_NAMES are keyed by <id>.<NAME>.
declare -gA QUESTION_NAMES=()
declare -gA QUESTION_TYPE=()
declare -gA QUESTION_PROMPT=()
declare -gA QUESTION_CHOICES=()
declare -gA QUESTION_DEFAULT=()
declare -gA QUESTION_WHEN=()
declare -gA QUESTION_LIMITS=()

# Set for each <id>.<NAME> whose QUESTION_CHOICES came from choices.sh.
declare -gA __QUESTIONS_FETCHED=()

##
# questions_load <id>
#
# Reads modules/<id>/questions.json with two jq calls (D16): questions-check.jq validates it, then questions-read.jq
# prints its values. A module without the file has no questions and needs no jq. Loading a module again replaces its
# results; those of other modules stay.
#
# Parameters:
#   id    Module ID.
#
# Results (library-owned; callers must not modify them):
#   QUESTION_NAMES      Keyed by ID: the question names in file order, newline-joined; empty without questions.
#   QUESTION_TYPE       choice, multi, text, number, confirm or secret.
#   QUESTION_PROMPT     Question text.
#   QUESTION_CHOICES    "value<TAB>label" lines. Absent when choices.sh provides them, until questions_choices ran.
#   QUESTION_DEFAULT    Default as text: multi comma-joined, confirm 1 or 0. Absent when there is none.
#   QUESTION_WHEN       "NAME<TAB>value" lines that must all match; absent when the question is always asked.
#   QUESTION_LIMITS     "min|max|pattern<TAB>value" lines; absent when there are none.
#
# Returns:
#   1 when jq is missing or the file is invalid. Every problem is logged, and the module has no results then.
#
questions_load() {
    local questions_id="$1"

    local questions_file="${MP_MODULES:-}/$questions_id/questions.json"
    local -a questions_records=()
    local questions_problems
    local questions_line

    if ! id_is_valid "$questions_id"; then
        log_error "invalid module ID: $questions_id"

        return 1
    fi

    __questions_forget "$questions_id"
    QUESTION_NAMES[$questions_id]=""

    if [[ ! -e "$questions_file" && ! -L "$questions_file" ]]; then
        return 0
    fi

    if [[ ! -f "$questions_file" || -L "$questions_file" || ! -r "$questions_file" ]]; then
        log_error "[$questions_id] questions.json: cannot read"
        __questions_forget "$questions_id"

        return 1
    fi

    if ! command -v jq >/dev/null 2>&1; then
        log_error "[$questions_id] jq is not installed; it is needed for questions.json"
        __questions_forget "$questions_id"

        return 1
    fi

    if ! questions_problems="$(jq -rs -f "$MP_LIB/core/questions-check.jq" "$questions_file")"; then
        log_error "[$questions_id] questions.json: not valid JSON"
        __questions_forget "$questions_id"

        return 1
    fi

    if [[ -n "$questions_problems" ]]; then
        while IFS= read -r questions_line; do
            log_error "[$questions_id] questions.json: $questions_line"
        done <<< "$questions_problems"

        __questions_forget "$questions_id"

        return 1
    fi

    # Tags and values alternate, NUL-separated.
    mapfile -d '' -t questions_records < <(jq -j -f "$MP_LIB/core/questions-read.jq" "$questions_file")

    if ! wait "$!"; then
        log_error "[$questions_id] questions.json: cannot read"
        __questions_forget "$questions_id"

        return 1
    fi

    __questions_store "$questions_id" "${questions_records[@]}"

    if ! __questions_check_rules "$questions_id"; then
        __questions_forget "$questions_id"

        return 1
    fi
}

##
# questions_choices <id> <NAME>
#
# Makes sure QUESTION_CHOICES holds the choices of a choice or multi question. Without choices in the file it runs
# `choices.sh <NAME>`, once per question, for at most 10 seconds; the hook may use the network. Call it in the shell
# whose EXIT trap runs hook_cleanup.
#
# Parameters:
#   id      Module ID, loaded with questions_load.
#   NAME    Question name.
#
# Returns:
#   1 when choices.sh is missing, fails, takes too long, or prints anything but unique "value<TAB>label" lines (logged).
#
questions_choices() {
    local questions_id="$1"
    local questions_name="$2"

    local questions_key="$questions_id.$questions_name"
    # shellcheck disable=SC2034 # filled and read through namerefs
    local -A questions_env
    local questions_output
    local questions_problem
    local questions_status=0

    if [[ -n "${QUESTION_CHOICES[$questions_key]+set}" ]]; then
        return 0
    fi

    if ! hook_exists "$questions_id" choices.sh; then
        log_error "[$questions_id] $questions_name has no choices and the module has no choices.sh"

        return 1
    fi

    hook_env "$questions_id" choices questions_env || return $?
    questions_output="$(hook_run "$questions_id" choices.sh questions_env \
        --timeout "$__QUESTIONS_CHOICES_TIMEOUT" "$questions_name")" || questions_status=$?

    if (( questions_status == 124 )); then
        log_error "[$questions_id] choices.sh $questions_name took longer than $__QUESTIONS_CHOICES_TIMEOUT seconds"

        return 1
    fi

    if (( questions_status != 0 )); then
        log_error "[$questions_id] choices.sh $questions_name failed with status $questions_status"

        return 1
    fi

    if ! __questions_check_choices "$questions_output" questions_problem; then
        log_error "[$questions_id] choices.sh $questions_name: $questions_problem"

        return 1
    fi

    QUESTION_CHOICES[$questions_key]="$questions_output"
    __QUESTIONS_FETCHED[$questions_key]=1
}

##
# questions_check_answer <id> <NAME> <value> <problem_name> [--recorded]
#
# Checks an answer, in its text form, against its question. Logs nothing. Choices that come from choices.sh are checked
# only when questions_choices ran before.
#
# Parameters:
#   id              Module ID, loaded with questions_load.
#   NAME            Question name.
#   value           Answer: multi comma-joined, confirm 1 or 0.
#   problem_name    Variable to fill with the reason; it never repeats the value, which may be a secret.
#   --recorded      Never check choices that come from choices.sh (D66), for a recorded answer or a default.
#
# Returns:
#   1 when the answer is not valid, 2 when an option is unknown.
#
# shellcheck disable=SC2034 # question_problem_ref fills the caller's variable
questions_check_answer() {
    local question_key="$1.$2"
    local question_value="$3"
    local -n question_problem_ref="$4"
    shift 4

    local question_choices="${QUESTION_CHOICES[$question_key]:-}"

    if (( $# > 0 )) && [[ "$1" != "--recorded" || $# -ne 1 ]]; then
        log_error "questions_check_answer: unknown option $*"

        return 2
    fi

    if (( $# > 0 )) && [[ -n "${__QUESTIONS_FETCHED[$question_key]:-}" ]]; then
        question_choices=""
    fi

    question_problem_ref="$(__questions_problem "${QUESTION_TYPE[$question_key]}" "$question_value" \
        "$question_choices" "${QUESTION_LIMITS[$question_key]:-}")"

    [[ -z "$question_problem_ref" ]]
}

##
# questions_check_placeholders <id> <config_name>
#
# Checks that every "{" in a module.conf value starts a placeholder: {NAME} of a question of the module that is neither
# a secret nor a multi, in a source or strategy key or PURGE_PATH, or {VERSION} in an asset key.
#
# Parameters:
#   id             Module ID, loaded with questions_load.
#   config_name    Associative array filled by module_load.
#
# Returns:
#   1 when a placeholder is not valid. Every problem is logged.
#
questions_check_placeholders() {
    local questions_id="$1"
    local -n questions_config_ref="$2"

    # In a variable, because a lone "{" inside ${...} breaks the highlighting of some editors.
    local questions_brace="{"
    local -a questions_keys=()
    local questions_key
    local questions_rest
    local questions_problem
    local questions_failed=0

    mapfile -t questions_keys < <(printf '%s\n' "${!questions_config_ref[@]}" | LC_ALL=C sort)

    for questions_key in "${questions_keys[@]}"; do
        questions_rest="${questions_config_ref[$questions_key]:-}"

        while [[ "$questions_rest" == *"$questions_brace"* ]]; do
            questions_rest="${questions_rest#*"$questions_brace"}"
            questions_problem="$(__questions_placeholder_problem "$questions_id" "$questions_key" "$questions_rest")"

            if [[ -n "$questions_problem" ]]; then
                log_error "[$questions_id] module.conf: $questions_key: $questions_problem"
                questions_failed=1
            fi
        done
    done

    return "$questions_failed"
}

# Prints why the text after a "{" in a value of this key is not a valid placeholder, or nothing.
__questions_placeholder_problem() {
    local questions_id="$1"
    local questions_key="$2"
    local questions_rest="$3"

    local LC_ALL=C
    local questions_name
    local questions_type

    if __questions_in "$questions_key" "${__QUESTIONS_PLAIN_KEYS[@]}"; then
        printf '"{" is not allowed, because this key is used before any answer is known'

        return 0
    fi

    if [[ ! "$questions_rest" =~ ^([A-Z][A-Z0-9_]*)\} ]]; then
        printf '"{" must start a placeholder such as {CHANNEL}'

        return 0
    fi

    questions_name="${BASH_REMATCH[1]}"

    if [[ "$questions_name" == "VERSION" ]]; then
        if ! __questions_in "$questions_key" "${__QUESTIONS_VERSION_KEYS[@]}"; then
            printf '{VERSION} is allowed only in %s' "${__QUESTIONS_VERSION_KEYS[*]}"
        fi

        return 0
    fi

    questions_type="${QUESTION_TYPE[$questions_id.$questions_name]:-}"

    case "$questions_type" in
        "") printf '{%s} is not a question of the module' "$questions_name" ;;
        secret | multi) printf '{%s} is a %s question, which cannot be a placeholder' \
            "$questions_name" "$questions_type" ;;
    esac
}

# Returns 0 when the first argument equals one of the others.
__questions_in() {
    local questions_needle="$1"
    shift

    local questions_item

    for questions_item in "$@"; do
        if [[ "$questions_item" == "$questions_needle" ]]; then
            return 0
        fi
    done

    return 1
}

##
# __questions_problem <type> <value> <choices> <limits>
#
# Prints why a value is not a valid answer, or nothing. With empty choices, a choice or multi value is not looked up.
#
__questions_problem() {
    local question_type="$1"
    local question_value="$2"
    local question_choices="$3"
    local question_limits="$4"

    if [[ "$question_value" == *[$'\n\r']* ]]; then
        printf 'must be a single line'

        return 0
    fi

    if [[ -z "$question_value" && "$question_type" != "multi" ]]; then
        printf 'must not be empty'

        return 0
    fi

    case "$question_type" in
        confirm)
            if [[ "$question_value" != [01] ]]; then
                printf 'must be yes or no'
            fi
            ;;
        choice)
            if ! __questions_has_choice "$question_value" "$question_choices"; then
                printf 'must be one of: %s' "$(__questions_choice_values "$question_choices")"
            fi
            ;;
        multi) __questions_multi_problem "$question_value" "$question_choices" "$question_limits" ;;
        number) __questions_number_problem "$question_value" "$question_limits" ;;
        text | secret) __questions_text_problem "$question_value" "$question_limits" ;;
    esac
}

__questions_multi_problem() {
    local question_value="$1"
    local question_choices="$2"
    local question_limits="$3"

    local -a question_items=()
    local -A question_seen=()
    local question_item
    local question_limit

    if [[ -n "$question_value" ]]; then
        # The extra comma keeps a trailing empty item, which read would drop.
        IFS=, read -r -a question_items <<< "$question_value,"
    fi

    for question_item in "${question_items[@]}"; do
        if [[ -z "$question_item" ]]; then
            printf 'must not hold an empty item'

            return 0
        fi

        if [[ -n "${question_seen[$question_item]:-}" ]]; then
            printf 'must not name a choice twice'

            return 0
        fi

        question_seen["$question_item"]=1

        if ! __questions_has_choice "$question_item" "$question_choices"; then
            printf 'must be a comma-separated list of: %s' "$(__questions_choice_values "$question_choices")"

            return 0
        fi
    done

    if __questions_limit "$question_limits" min question_limit && (( ${#question_items[@]} < question_limit )); then
        printf 'needs at least %s choices' "$question_limit"
    elif __questions_limit "$question_limits" max question_limit && (( ${#question_items[@]} > question_limit )); then
        printf 'allows at most %s choices' "$question_limit"
    fi
}

__questions_number_problem() {
    local question_value="$1"
    local question_limits="$2"

    local question_limit

    # A leading zero would be octal below, and 19 digits may overflow.
    if [[ ! "$question_value" =~ ^(0|-?[1-9][0-9]{0,17})$ ]]; then
        printf 'must be a whole number'
    elif __questions_limit "$question_limits" min question_limit && (( question_value < question_limit )); then
        printf 'must be at least %s' "$question_limit"
    elif __questions_limit "$question_limits" max question_limit && (( question_value > question_limit )); then
        printf 'must be at most %s' "$question_limit"
    fi
}

__questions_text_problem() {
    local question_value="$1"
    local question_limits="$2"

    local question_limit

    if __questions_limit "$question_limits" min question_limit && (( ${#question_value} < question_limit )); then
        printf 'must have at least %s characters' "$question_limit"
    elif __questions_limit "$question_limits" max question_limit && (( ${#question_value} > question_limit )); then
        printf 'must have at most %s characters' "$question_limit"
    elif __questions_limit "$question_limits" pattern question_limit \
        && [[ ! "$question_value" =~ $question_limit ]]; then
        printf 'must match %s' "$question_limit"
    fi
}

##
# __questions_limit <limits> <name> <result_name>
#
# Looks up one line of QUESTION_LIMITS.
#
# Returns:
#   1 when the question does not have this limit.
#
# shellcheck disable=SC2034 # questions_limit_ref fills the caller's variable
__questions_limit() {
    local questions_limits="$1"
    local questions_limit_name="$2"
    local -n questions_limit_ref="$3"

    local questions_line

    while IFS= read -r questions_line; do
        if [[ "$questions_line" == "$questions_limit_name"$'\t'* ]]; then
            questions_limit_ref="${questions_line#*$'\t'}"

            return 0
        fi
    done <<< "$questions_limits"

    return 1
}

# Returns 0 when the value is in the "value<TAB>label" lines, or there are none: unknown choices accept every value.
__questions_has_choice() {
    local question_value="$1"
    local question_choices="$2"

    [[ -z "$question_choices" || $'\n'"$question_choices" == *$'\n'"$question_value"$'\t'* ]]
}

# Prints the values of "value<TAB>label" lines, joined with ", ".
__questions_choice_values() {
    local questions_line
    local questions_text=""

    while IFS= read -r questions_line; do
        questions_text+="${questions_line%%$'\t'*}, "
    done <<< "$1"

    printf '%s' "${questions_text%, }"
}

##
# __questions_check_choices <output> <problem_name>
#
# Checks the output of choices.sh: at least one line, each "value<TAB>label" with a unique value without a comma.
#
# Returns:
#   1 when it is not valid; problem_name then holds the reason.
#
# shellcheck disable=SC2034 # questions_problem_ref fills the caller's variable
__questions_check_choices() {
    local questions_text="$1"
    local -n questions_problem_ref="$2"

    local LC_ALL=C
    local -A questions_seen=()
    local questions_line
    local questions_value

    if [[ -z "$questions_text" ]]; then
        questions_problem_ref="printed no choices"

        return 1
    fi

    while IFS= read -r questions_line; do
        questions_value="${questions_line%%$'\t'*}"

        if [[ ! "$questions_line" =~ ^[^,[:cntrl:]]+$'\t'[^[:cntrl:]]+$ ]]; then
            questions_problem_ref="not a value<TAB>label line: $questions_line"

            return 1
        fi

        if [[ -n "${questions_seen[$questions_value]:-}" ]]; then
            questions_problem_ref="printed the value $questions_value twice"

            return 1
        fi

        questions_seen["$questions_value"]=1
    done <<< "$questions_text"
}

# Deletes the results of one module.
__questions_forget() {
    local questions_id="$1"

    local questions_name
    local questions_key

    while IFS= read -r questions_name; do
        questions_key="$questions_id.$questions_name"
        unset 'QUESTION_TYPE[$questions_key]' 'QUESTION_PROMPT[$questions_key]' 'QUESTION_CHOICES[$questions_key]' \
            'QUESTION_DEFAULT[$questions_key]' 'QUESTION_WHEN[$questions_key]' 'QUESTION_LIMITS[$questions_key]' \
            '__QUESTIONS_FETCHED[$questions_key]'
    done <<< "${QUESTION_NAMES[$questions_id]:-}"

    unset 'QUESTION_NAMES[$questions_id]'
}

# Fills the QUESTION_* arrays from the records of a valid file: __questions_store <id> (<tag> <value>)...
# shellcheck disable=SC2034 # callers read the QUESTION_* arrays
__questions_store() {
    local questions_id="$1"
    shift

    local questions_key=""

    while (( $# > 0 )); do
        case "$1" in
            name)
                questions_key="$questions_id.$2"
                QUESTION_NAMES[$questions_id]+="${QUESTION_NAMES[$questions_id]:+$'\n'}$2"
                ;;
            type) QUESTION_TYPE[$questions_key]="$2" ;;
            prompt) QUESTION_PROMPT[$questions_key]="$2" ;;
            choices) QUESTION_CHOICES[$questions_key]="$2" ;;
            default) QUESTION_DEFAULT[$questions_key]="$2" ;;
            when) QUESTION_WHEN[$questions_key]="$2" ;;
            limits) QUESTION_LIMITS[$questions_key]="$2" ;;
        esac

        shift 2
    done
}

# Checks what jq cannot: each pattern is a regular expression for Bash, and each default is a valid answer.
__questions_check_rules() {
    local questions_id="$1"

    local -a questions_names
    local questions_name
    local questions_key
    local questions_pattern
    local questions_problem
    local questions_status
    local questions_failed=0

    mapfile -t questions_names <<< "${QUESTION_NAMES[$questions_id]}"

    for questions_name in "${questions_names[@]}"; do
        questions_key="$questions_id.$questions_name"

        if __questions_limit "${QUESTION_LIMITS[$questions_key]:-}" pattern questions_pattern; then
            questions_status=0
            __questions_try_pattern "$questions_pattern" 2>/dev/null || questions_status=$?

            if (( questions_status == 2 )); then
                log_error "[$questions_id] questions.json: $questions_name: pattern is not a valid regular expression"
                questions_failed=1
                continue
            fi
        fi

        if [[ -n "${QUESTION_DEFAULT[$questions_key]+set}" ]] && ! questions_check_answer "$questions_id" \
            "$questions_name" "${QUESTION_DEFAULT[$questions_key]}" questions_problem --recorded; then
            log_error "[$questions_id] questions.json: $questions_name: default $questions_problem"
            questions_failed=1
        fi
    done

    return "$questions_failed"
}

# Returns 2 when the pattern is not a valid regular expression, else 0 or 1.
__questions_try_pattern() {
    [[ "" =~ $1 ]]
}
