#!/usr/bin/env bash
#
# The questions a module declares in modules/<id>/questions.json: loading and validating the file, the choices that come
# from choices.sh, and the rules an answer must meet. Nothing here asks: prompts belong to prompt.sh (D17).

if [[ -n "${__MP_CORE_QUESTIONS_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_QUESTIONS_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/jq.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/id.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/hooks.sh"

# Seconds choices.sh may take.
readonly __QUESTIONS_CHOICES_TIMEOUT=10

# Keys of module.conf that commands show or use before any answer is known, so they hold no placeholder. PRODUCT is one:
# a version check runs without the answers.
declare -gra __QUESTIONS_PLAIN_KEYS=(
    NAME DESCRIPTION CATEGORY TAG VENDOR HOMEPAGE ALIAS CLI SOURCE STRATEGY PRODUCT
)

# Keys that may hold the reserved placeholder {VERSION}.
declare -gra __QUESTIONS_VERSION_KEYS=(
    ASSET ASSET_ARM64 SHA256_ASSET SHA256_ASSET_ARM64 ASSET_EXTRA RELEASE_TAG
)

# Keys that may hold the reserved placeholders {UBUNTU_CODENAME} and {UBUNTU_VERSION} (D169).
declare -gra __QUESTIONS_UBUNTU_KEYS=(
    REPO_URL REPO_KEY_URL REPO_SUITE ASSET ASSET_ARM64 SHA256_ASSET SHA256_ASSET_ARM64 ASSET_EXTRA
)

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
    local module_id="$1"

    local file="${MP_MODULES:-}/$module_id/questions.json"
    local -a records=()
    local problems
    local line

    if ! id_is_valid "$module_id"; then
        log_error "invalid module ID: $module_id"

        return 1
    fi

    __questions_forget "$module_id"
    QUESTION_NAMES[$module_id]=""

    if [[ ! -e "$file" && ! -L "$file" ]]; then
        return 0
    fi

    if [[ ! -f "$file" || -L "$file" || ! -r "$file" ]]; then
        log_error "[$module_id] questions.json: cannot read"
        __questions_forget "$module_id"

        return 1
    fi

    if ! jq_require questions.json --id "$module_id"; then
        __questions_forget "$module_id"

        return 1
    fi

    if ! problems="$(jq -rs -f "$MP_LIB/jq/questions-check.jq" "$file")"; then
        log_error "[$module_id] questions.json: not valid JSON"
        __questions_forget "$module_id"

        return 1
    fi

    if [[ -n "$problems" ]]; then
        while IFS= read -r line; do
            log_error "[$module_id] questions.json: $line"
        done <<< "$problems"

        __questions_forget "$module_id"

        return 1
    fi

    # Tags and values alternate.
    if ! jq_records records -f "$MP_LIB/jq/questions-read.jq" "$file"; then
        log_error "[$module_id] questions.json: cannot read"
        __questions_forget "$module_id"

        return 1
    fi

    __questions_store "$module_id" "${records[@]}"

    if ! __questions_check_rules "$module_id"; then
        __questions_forget "$module_id"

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
    local module_id="$1"
    local name="$2"

    local key="$module_id.$name"
    # shellcheck disable=SC2034 # filled and read through namerefs
    local -A env
    local output
    local problem
    local status=0

    if [[ -n "${QUESTION_CHOICES[$key]+set}" ]]; then
        return 0
    fi

    if ! hook_exists "$module_id" choices.sh; then
        log_error "[$module_id] $name has no choices and the module has no choices.sh"

        return 1
    fi

    hook_env "$module_id" choices env || return $?
    output="$(hook_run "$module_id" choices.sh env \
        --timeout "$__QUESTIONS_CHOICES_TIMEOUT" "$name")" || status=$?

    if (( status == 124 )); then
        log_error "[$module_id] choices.sh $name took longer than $__QUESTIONS_CHOICES_TIMEOUT seconds"

        return 1
    fi

    if (( status != 0 )); then
        log_error "[$module_id] choices.sh $name failed with status $status"

        return 1
    fi

    if ! __questions_check_choices "$output" problem; then
        log_error "[$module_id] choices.sh $name: $problem"

        return 1
    fi

    QUESTION_CHOICES[$key]="$output"
    __QUESTIONS_FETCHED[$key]=1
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
# shellcheck disable=SC2034 # problem_ref fills the caller's variable
questions_check_answer() {
    local _key="$1.$2"
    local _value="$3"
    local -n problem_ref="$4"
    shift 4

    local _choices="${QUESTION_CHOICES[$_key]:-}"

    if (( $# > 0 )) && [[ "$1" != "--recorded" || $# -ne 1 ]]; then
        log_error "questions_check_answer: unknown option $*"

        return 2
    fi

    if (( $# > 0 )) && [[ -n "${__QUESTIONS_FETCHED[$_key]:-}" ]]; then
        _choices=""
    fi

    problem_ref="$(__questions_problem "${QUESTION_TYPE[$_key]}" "$_value" \
        "$_choices" "${QUESTION_LIMITS[$_key]:-}")"

    [[ -z "$problem_ref" ]]
}

##
# questions_check_placeholders <id> <config_name>
#
# Checks that every "{" in a module.conf value starts a placeholder: {NAME} of a question of the module that is neither
# a secret nor a multi, in a source or strategy key or PURGE_PATH; {VERSION} in an asset key or RELEASE_TAG; or
# {UBUNTU_CODENAME} or {UBUNTU_VERSION} in an asset key or one for a repository of APT. PURGE_PATH takes only a choice:
# a typed answer such as "*" would delete too much (D92).
#
# Parameters:
#   id             Module ID, loaded with questions_load.
#   config_name    Associative array filled by module_load.
#
# Returns:
#   1 when a placeholder is not valid. Every problem is logged.
#
questions_check_placeholders() {
    local module_id="$1"
    local -n config_ref="$2"

    # In a variable, because a lone "{" inside ${...} breaks the highlighting of some editors.
    local _brace="{"
    local -a _keys=()
    local _key
    local _rest
    local _problem
    local _failed=0

    mapfile -t _keys < <(printf '%s\n' "${!config_ref[@]}" | LC_ALL=C sort)

    for _key in "${_keys[@]}"; do
        _rest="${config_ref[$_key]:-}"

        while [[ "$_rest" == *"$_brace"* ]]; do
            _rest="${_rest#*"$_brace"}"
            _problem="$(__questions_placeholder_problem "$module_id" "$_key" "$_rest")"

            if [[ -n "$_problem" ]]; then
                log_error "[$module_id] module.conf: $_key: $_problem"
                _failed=1
            fi
        done
    done

    return "$_failed"
}

# Prints why the text after a "{" in a value of this key is not a valid placeholder, or nothing.
__questions_placeholder_problem() {
    local module_id="$1"
    local key="$2"
    local rest="$3"

    local LC_ALL=C
    local name
    local type

    if __questions_in "$key" "${__QUESTIONS_PLAIN_KEYS[@]}"; then
        printf '"{" is not allowed, because this key is used before any answer is known'

        return 0
    fi

    if [[ ! "$rest" =~ ^([A-Z][A-Z0-9_]*)\} ]]; then
        printf '"{" must start a placeholder such as {CHANNEL}'

        return 0
    fi

    name="${BASH_REMATCH[1]}"

    if [[ "$name" == "VERSION" ]]; then
        if ! __questions_in "$key" "${__QUESTIONS_VERSION_KEYS[@]}"; then
            printf '{VERSION} is allowed only in %s' "${__QUESTIONS_VERSION_KEYS[*]}"
        fi

        return 0
    fi

    if [[ "$name" == @(UBUNTU_CODENAME|UBUNTU_VERSION) ]]; then
        if ! __questions_in "$key" "${__QUESTIONS_UBUNTU_KEYS[@]}"; then
            printf '{%s} is allowed only in %s' "$name" "${__QUESTIONS_UBUNTU_KEYS[*]}"
        fi

        return 0
    fi

    type="${QUESTION_TYPE[$module_id.$name]:-}"

    case "$type" in
        "") printf '{%s} is not a question of the module' "$name" ;;
        secret | multi) printf '{%s} is a %s question, which cannot be a placeholder' \
            "$name" "$type" ;;
        choice) ;;
        *)
            if [[ "$key" == "PURGE_PATH" ]]; then
                printf '{%s} is a %s question, but only a choice can be a placeholder here' "$name" "$type"
            fi
            ;;
    esac
}

# Returns 0 when the first argument equals one of the others.
__questions_in() {
    local needle="$1"
    shift

    local item

    for item in "$@"; do
        if [[ "$item" == "$needle" ]]; then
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
    local type="$1"
    local value="$2"
    local choices="$3"
    local limits="$4"

    if [[ "$value" == *[$'\n\r']* ]]; then
        printf 'must be a single line'

        return 0
    fi

    if [[ -z "$value" && "$type" != "multi" ]]; then
        printf 'must not be empty'

        return 0
    fi

    case "$type" in
        confirm)
            if [[ "$value" != [01] ]]; then
                printf 'must be yes or no'
            fi
            ;;
        choice)
            if ! __questions_has_choice "$value" "$choices"; then
                printf 'must be one of: %s' "$(__questions_choice_values "$choices")"
            fi
            ;;
        multi) __questions_multi_problem "$value" "$choices" "$limits" ;;
        number) __questions_number_problem "$value" "$limits" ;;
        text | secret) __questions_text_problem "$value" "$limits" ;;
    esac
}

__questions_multi_problem() {
    local value="$1"
    local choices="$2"
    local limits="$3"

    local -a items=()
    local -A seen=()
    local item
    local limit

    if [[ -n "$value" ]]; then
        # The extra comma keeps a trailing empty item, which read would drop.
        IFS=, read -r -a items <<< "$value,"
    fi

    for item in "${items[@]}"; do
        if [[ -z "$item" ]]; then
            printf 'must not hold an empty item'

            return 0
        fi

        if [[ -n "${seen[$item]:-}" ]]; then
            printf 'must not name a choice twice'

            return 0
        fi

        seen["$item"]=1

        if ! __questions_has_choice "$item" "$choices"; then
            printf 'must be a comma-separated list of: %s' "$(__questions_choice_values "$choices")"

            return 0
        fi
    done

    if __questions_limit "$limits" min limit && (( ${#items[@]} < limit )); then
        printf 'needs at least %s choices' "$limit"
    elif __questions_limit "$limits" max limit && (( ${#items[@]} > limit )); then
        printf 'allows at most %s choices' "$limit"
    fi
}

__questions_number_problem() {
    local value="$1"
    local limits="$2"

    local limit

    # A leading zero would be octal below, and 19 digits may overflow.
    if [[ ! "$value" =~ ^(0|-?[1-9][0-9]{0,17})$ ]]; then
        printf 'must be a whole number'
    elif __questions_limit "$limits" min limit && (( value < limit )); then
        printf 'must be at least %s' "$limit"
    elif __questions_limit "$limits" max limit && (( value > limit )); then
        printf 'must be at most %s' "$limit"
    fi
}

__questions_text_problem() {
    local value="$1"
    local limits="$2"

    local limit

    if __questions_limit "$limits" min limit && (( ${#value} < limit )); then
        printf 'must have at least %s characters' "$limit"
    elif __questions_limit "$limits" max limit && (( ${#value} > limit )); then
        printf 'must have at most %s characters' "$limit"
    elif __questions_limit "$limits" pattern limit \
        && [[ ! "$value" =~ $limit ]]; then
        printf 'must match %s' "$limit"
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
# shellcheck disable=SC2034,SC2178 # result_ref fills the caller's variable
__questions_limit() {
    local _limits="$1"
    local _limit_name="$2"
    local -n result_ref="$3"

    local _line

    while IFS= read -r _line; do
        if [[ "$_line" == "$_limit_name"$'\t'* ]]; then
            result_ref="${_line#*$'\t'}"

            return 0
        fi
    done <<< "$_limits"

    return 1
}

# Returns 0 when the value is in the "value<TAB>label" lines, or there are none: unknown choices accept every value.
__questions_has_choice() {
    local value="$1"
    local choices="$2"

    [[ -z "$choices" || $'\n'"$choices" == *$'\n'"$value"$'\t'* ]]
}

# Prints the values of "value<TAB>label" lines, joined with ", ".
__questions_choice_values() {
    local line
    local text=""

    while IFS= read -r line; do
        text+="${line%%$'\t'*}, "
    done <<< "$1"

    printf '%s' "${text%, }"
}

##
# __questions_check_choices <output> <problem_name>
#
# Checks the output of choices.sh: at least one line, each "value<TAB>label" with a unique value without a comma.
#
# Returns:
#   1 when it is not valid; problem_name then holds the reason.
#
# shellcheck disable=SC2034 # problem_ref fills the caller's variable
__questions_check_choices() {
    local _text="$1"
    local -n problem_ref="$2"

    local LC_ALL=C
    local -A _seen=()
    local _line
    local _value

    if [[ -z "$_text" ]]; then
        problem_ref="printed no choices"

        return 1
    fi

    while IFS= read -r _line; do
        _value="${_line%%$'\t'*}"

        if [[ ! "$_line" =~ ^[^,[:cntrl:]]+$'\t'[^[:cntrl:]]+$ ]]; then
            problem_ref="not a value<TAB>label line: $_line"

            return 1
        fi

        if [[ -n "${_seen[$_value]:-}" ]]; then
            problem_ref="printed the value $_value twice"

            return 1
        fi

        _seen["$_value"]=1
    done <<< "$_text"
}

# Deletes the results of one module.
__questions_forget() {
    local module_id="$1"

    local name
    local key

    while IFS= read -r name; do
        key="$module_id.$name"
        unset 'QUESTION_TYPE[$key]' 'QUESTION_PROMPT[$key]' 'QUESTION_CHOICES[$key]' \
            'QUESTION_DEFAULT[$key]' 'QUESTION_WHEN[$key]' 'QUESTION_LIMITS[$key]' \
            '__QUESTIONS_FETCHED[$key]'
    done <<< "${QUESTION_NAMES[$module_id]:-}"

    unset 'QUESTION_NAMES[$module_id]'
}

# Fills the QUESTION_* arrays from the records of a valid file: __questions_store <id> (<tag> <value>)...
# shellcheck disable=SC2034 # callers read the QUESTION_* arrays
__questions_store() {
    local module_id="$1"
    shift

    local key=""

    while (( $# > 0 )); do
        case "$1" in
            name)
                key="$module_id.$2"
                QUESTION_NAMES[$module_id]+="${QUESTION_NAMES[$module_id]:+$'\n'}$2"
                ;;
            type) QUESTION_TYPE[$key]="$2" ;;
            prompt) QUESTION_PROMPT[$key]="$2" ;;
            choices) QUESTION_CHOICES[$key]="$2" ;;
            default) QUESTION_DEFAULT[$key]="$2" ;;
            when) QUESTION_WHEN[$key]="$2" ;;
            limits) QUESTION_LIMITS[$key]="$2" ;;
        esac

        shift 2
    done
}

# Checks what jq cannot: each pattern is a regular expression for Bash, and each default is a valid answer.
__questions_check_rules() {
    local module_id="$1"

    local -a names
    local name
    local key
    local pattern
    local problem
    local status
    local failed=0

    mapfile -t names <<< "${QUESTION_NAMES[$module_id]}"

    for name in "${names[@]}"; do
        key="$module_id.$name"

        if __questions_limit "${QUESTION_LIMITS[$key]:-}" pattern pattern; then
            status=0
            __questions_try_pattern "$pattern" 2>/dev/null || status=$?

            if (( status == 2 )); then
                log_error "[$module_id] questions.json: $name: pattern is not a valid regular expression"
                failed=1
                continue
            fi
        fi

        if [[ -n "${QUESTION_DEFAULT[$key]+set}" ]] && ! questions_check_answer "$module_id" \
            "$name" "${QUESTION_DEFAULT[$key]}" problem --recorded; then
            log_error "[$module_id] questions.json: $name: default $problem"
            failed=1
        fi
    done

    return "$failed"
}

# Returns 2 when the pattern is not a valid regular expression, else 0 or 1.
__questions_try_pattern() {
    [[ "" =~ $1 ]]
}
