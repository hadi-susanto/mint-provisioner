#!/usr/bin/env bash
#
# Finds the answer to every question: --set and --set-file, the --answers file, a prompt when the command allows it, the
# registry, then the default. Answers are text: a multi is comma-joined and a confirm is 1 or 0.
#
# The answers given on the command line or in the file are kept in one associative array of the caller, keyed by
# <id>.<NAME>. Every module must be loaded with questions_load first; aliases come from the last module_load_all.

if [[ -n "${__MP_CORE_ANSWERS_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_ANSWERS_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/jq.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/schema.sh"
# shellcheck source=lib/core/module.sh
source "$MP_LIB/core/module.sh"
# shellcheck source=lib/core/registry.sh
source "$MP_LIB/core/registry.sh"
# shellcheck source=lib/core/questions.sh
source "$MP_LIB/core/questions.sh"
# shellcheck source=lib/core/prompt.sh
source "$MP_LIB/core/prompt.sh"

##
# answers_read_file <file> <targets_name> <given_name>
#
# Adds the answers of an --answers file: one JSON object, { "<id>": { "<NAME>": <value> } } (D55). A value has the JSON
# type of its question, or is the text form that the registry stores. Modules that are not targets are skipped.
#
# Parameters:
#   file            Path of the file; it is read once, so /dev/fd/N works.
#   targets_name    Indexed array of the target module IDs.
#   given_name      Associative array to add the answers to, keyed by <id>.<NAME>.
#
# Returns:
#   1 when jq is missing or the choices of a question cannot be listed.
#   2 when the file or an answer in it is not valid. Every problem is logged.
#
answers_read_file() {
    local _file="$1"
    local _targets_name="$2"
    local _given_name="$3"

    local -a answers_records=()
    local target_id
    local _index
    local _each_status
    local _status=0

    if [[ ! -r "$_file" || -d "$_file" ]]; then
        log_error "--answers $_file: cannot read"

        return 2
    fi

    jq_require --answers || return $?

    # Records of ID, name, JSON type and text.
    if ! jq_records answers_records -s -f "$MP_LIB/jq/answers-read.jq" "$_file"; then
        log_error "--answers $_file: must be one JSON object of module IDs"

        return 2
    fi

    for (( _index = 0; _index < ${#answers_records[@]}; _index += 4 )); do
        __answers_find_target "${answers_records[_index]}" "$_targets_name" target_id || continue

        if [[ "${answers_records[_index + 2]}" == "not-an-object" ]]; then
            log_error "--answers $_file: ${answers_records[_index]} must be an object of NAME: value pairs"
            _status=2
            continue
        fi

        _each_status=0
        __answers_add "--answers" "$target_id" "${answers_records[_index + 1]}" \
            "${answers_records[_index + 2]}" "${answers_records[_index + 3]}" "$_given_name" \
            || _each_status=$?

        if (( _each_status > _status )); then
            _status="$_each_status"
        fi
    done

    return "$_status"
}

##
# answers_read_set <text> <targets_name> <given_name>
#
# Adds one --set option. Call it after answers_read_file, because the last answer to a question wins.
#
# Parameters:
#   text            "<id>.<name>=<value>": an ID or alias of a target, and a question name in any case.
#   targets_name    Indexed array of the target module IDs.
#   given_name      Associative array to add the answer to, keyed by <id>.<NAME>.
#
# Returns:
#   1 when the choices of the question cannot be listed.
#   2 when the text, the module, the question or the answer is not valid, or the question is a secret (logged).
#
answers_read_set() {
    local _text="$1"
    local _targets_name="$2"
    local _given_name="$3"

    local target_id
    local question_name

    __answers_split --set value "$_text" "$_targets_name" target_id question_name || return $?
    __answers_add --set "$target_id" "$question_name" string "${_text#*=}" "$_given_name"
}

##
# answers_read_secret <text> <targets_name> <given_name>
#
# Adds one --set-file option: the answer to a secret is the first line of the file.
#
# Parameters:
#   text            "<id>.<name>=<path>"; /dev/fd/N works.
#   targets_name    Indexed array of the target module IDs.
#   given_name      Associative array to add the answer to, keyed by <id>.<NAME>.
#
# Returns:
#   2 when the text, the module, the question, the file or the answer is not valid, or the question is not a secret
#   (logged, never with the answer).
#
answers_read_secret() {
    local _text="$1"
    local _targets_name="$2"
    local _given_name="$3"

    local _path="${_text#*=}"
    local target_id
    local question_name
    local _line=""

    __answers_split --set-file path "$_text" "$_targets_name" target_id question_name || return $?

    if [[ ! -r "$_path" || -d "$_path" ]]; then
        log_error "--set-file $target_id.$question_name: cannot read $_path"

        return 2
    fi

    # read fails on a last line without a newline, which is still an answer.
    IFS= read -r _line < "$_path" || true
    __answers_add --set-file "$target_id" "$question_name" string "$_line" "$_given_name"
}

##
# answers_resolve <id> <given_name> <answers_name> <missing_name> [--ask]
#
# Finds the answer to each question of a module, in file order: the given one, else the recorded one, else the default.
# A question that `when` skips takes its default, or has no answer; a given answer that differs is a warning.
#
# Parameters:
#   id              Module ID.
#   given_name      Associative array filled by the answers_read_* functions.
#   answers_name    Associative array to fill, reset first, keyed by question name. A question without an answer is
#                   absent.
#   missing_name    Indexed array to fill, reset first, with the names of the questions that need an answer and have
#                   none. That is not an error here: the command decides (D61).
#   --ask           Asks for every answer that is not given, starting from the recorded one or the default (D63).
#
# Example: FOLDER has the default /srv, and PASSWORD is a secret.
#
#   Situation                     With --ask                          Without --ask
#   --set <id>.folder=/a          /a, not asked                       /a
#   FOLDER=/b is recorded         asks, starting from /b              /b
#   nothing given or recorded     asks, starting from /srv            /srv
#   PASSWORD not given            asks, starting from nothing         in missing_name
#   skipped by its `when`         not asked: the default or nothing   the default or nothing
#
# Returns:
#   1 when the recorded answers cannot be read, choices cannot be listed (logged), or the user cancels a prompt.
#   2 when an option is unknown.
#
# shellcheck disable=SC2034,SC2178 # the namerefs fill the caller's arrays
answers_resolve() {
    local module_id="$1"
    local -n given_ref="$2"
    local -n answers_ref="$3"
    local -n missing_ref="$4"
    local _answers_name="$3"
    shift 4

    local -a _names=()
    local -A answers_recorded=()
    local _name
    local _key
    local _value
    local _found
    local answers_problem
    local answers_reply
    local _asked
    local _ask=0

    answers_ref=()
    missing_ref=()

    if (( $# > 0 )); then
        if [[ "$1" != "--ask" || $# -ne 1 ]]; then
            log_error "answers_resolve: unknown option $*"

            return 2
        fi

        _ask=1
    fi

    if [[ -z "${QUESTION_NAMES[$module_id]:-}" ]]; then
        return 0
    fi

    registry_answers "$module_id" answers_recorded || return $?
    mapfile -t _names <<< "${QUESTION_NAMES[$module_id]}"

    for _name in "${_names[@]}"; do
        _key="$module_id.$_name"
        _asked=0
        _found=0
        _value=""

        if __answers_is_asked "$module_id" "$_name" "$_answers_name"; then
            _asked=1
        fi

        if (( ! _asked )); then
            if [[ -n "${given_ref[$_key]+set}" \
                && "${given_ref[$_key]}" != "${QUESTION_DEFAULT[$_key]:-}" ]]; then
                log_warn "[$module_id] the answer given for $_name is not used:" \
                    "the other answers skip this question"
            fi
        elif [[ -n "${given_ref[$_key]+set}" ]]; then
            answers_ref["$_name"]="${given_ref[$_key]}"
            continue
        elif [[ -n "${answers_recorded[$_name]+set}" && "${QUESTION_TYPE[$_key]}" != "secret" ]]; then
            if questions_check_answer "$module_id" "$_name" "${answers_recorded[$_name]}" \
                answers_problem --recorded; then
                _value="${answers_recorded[$_name]}"
                _found=1
            else
                log_warn "[$module_id] the recorded answer for $_name is not used: it $answers_problem"
            fi
        fi

        if (( ! _found )) && [[ -n "${QUESTION_DEFAULT[$_key]+set}" ]]; then
            _value="${QUESTION_DEFAULT[$_key]}"
            _found=1
        fi

        if (( _asked && _ask )); then
            __answers_ask "$module_id" "$_name" "$_value" answers_reply || return $?
            answers_ref["$_name"]="$answers_reply"
        elif (( _found )); then
            answers_ref["$_name"]="$_value"
        elif (( _asked )); then
            missing_ref+=("$_name")
        fi
    done
}

##
# answers_is_listed <id> <NAME> <value>
#
# Checks a recorded answer or a default against the choices that choices.sh lists now (D69), so that nobody preselects
# one that is gone. Call questions_choices first.
#
# Parameters:
#   id       Module ID.
#   NAME     Question name.
#   value    Answer from answers_resolve.
#
# Returns:
#   1 when it is not among the choices any more (a warning is logged).
#
answers_is_listed() {
    local module_id="$1"
    local name="$2"
    local value="$3"

    # shellcheck disable=SC2034 # filled through a nameref; its text could be a very long list
    local check_problem

    # Every other rule was checked when the answer was found, so only the choices can refuse it here.
    if ! questions_check_answer "$module_id" "$name" "$value" check_problem; then
        log_warn "[$module_id] $name has no default: $value is not among the choices any more"

        return 1
    fi
}

##
# answers_record <id> <answers_name> <recorded_name>
#
# Selects the answers to store in the registry: every answer except the secrets.
#
# Parameters:
#   id               Module ID.
#   answers_name     Associative array filled by answers_resolve.
#   recorded_name    Associative array to fill, reset first, for registry_write.
#
# shellcheck disable=SC2034,SC2178 # recorded_ref fills the caller's array
answers_record() {
    local module_id="$1"
    local -n answers_ref="$2"
    local -n recorded_ref="$3"

    local _name

    recorded_ref=()

    for _name in "${!answers_ref[@]}"; do
        if [[ "${QUESTION_TYPE[$module_id.$_name]:-}" != "secret" ]]; then
            recorded_ref["$_name"]="${answers_ref[$_name]}"
        fi
    done
}

##
# answers_substitute <id> <config_name> <answers_name> [--only <key>]
#
# Replaces every {NAME} in the values of a loaded module.conf with its answer, literally: braces in an answer are not
# replaced again. A line with a placeholder that has no answer is left out, so a PURGE_PATH never loses its last part
# and names the folder above. {VERSION} stays; it belongs to the asset keys.
#
# Parameters:
#   id              Module ID, for errors.
#   config_name     Associative array filled by module_load, changed in place. A key without a line left is removed.
#   answers_name    Associative array filled by answers_resolve or registry_answers.
#   --only          Changes this key alone and requires nothing. For mp remove: a question that the catalog added after
#                   the install has no answer, which must not matter for a key that a removal does not use.
#
# Returns:
#   1 when a required key has no line left (logged).
#   2 when an option is unknown.
#
# shellcheck disable=SC2178 # config_ref changes the caller's array
answers_substitute() {
    local module_id="$1"
    local -n config_ref="$2"
    local _answers_name="$3"
    shift 3

    local _only=""
    local _key
    local _line
    local answers_text
    local _lines
    local _failed=0

    if (( $# > 0 )); then
        if [[ "$1" != "--only" || $# -ne 2 ]]; then
            log_error "answers_substitute: expected --only <key>"

            return 2
        fi

        _only="$2"
    fi

    for _key in "${!config_ref[@]}"; do
        if [[ "${config_ref[$_key]}" != *"{"* || ( -n "$_only" && "$_key" != "$_only" ) ]]; then
            continue
        fi

        _lines=""

        while IFS= read -r _line; do
            if __answers_replace "$_line" "$_answers_name" answers_text; then
                _lines+="${_lines:+$'\n'}$answers_text"
            fi
        done <<< "${config_ref[$_key]}"

        if [[ -n "$_lines" ]]; then
            config_ref["$_key"]="$_lines"
        else
            unset 'config_ref[$_key]'
        fi
    done

    if [[ -n "$_only" ]]; then
        return 0
    fi

    schema_keys "${config_ref[SOURCE]:-}" "${config_ref[STRATEGY]:-}" || return $?

    for _key in "${SCHEMA_REQUIRED[@]}"; do
        if [[ -z "${config_ref[$_key]+set}" ]]; then
            log_error "[$module_id] module.conf: no $_key is left, because its placeholders have no answer"
            _failed=1
        fi
    done

    return "$_failed"
}

##
# answers_env <id> <answers_name> <env_name>
#
# Adds ANSWER_<NAME> to a hook environment for every question of the module, empty when it has no answer.
#
# Parameters:
#   id              Module ID.
#   answers_name    Associative array filled by answers_resolve.
#   env_name        Associative array filled by hook_env, added to.
#
# shellcheck disable=SC2034,SC2178 # env_ref fills the caller's array
answers_env() {
    local module_id="$1"
    local -n answers_ref="$2"
    local -n env_ref="$3"

    local -a _names=()
    local _name

    if [[ -z "${QUESTION_NAMES[$module_id]:-}" ]]; then
        return 0
    fi

    mapfile -t _names <<< "${QUESTION_NAMES[$module_id]}"

    for _name in "${_names[@]}"; do
        env_ref["ANSWER_$_name"]="${answers_ref[$_name]:-}"
    done
}

##
# __answers_ask <id> <NAME> <start> <result_name>
#
# Asks one question until the answer is valid.
#
# Parameters:
#   id             Module ID.
#   NAME           Question name.
#   start          Answer the prompt starts from, or empty.
#   result_name    Variable to fill.
#
# Returns:
#   1 when the choices cannot be listed, the user cancels, or there is no terminal (logged).
#
# shellcheck disable=SC2034,SC2178 # result_ref fills the caller's variable
__answers_ask() {
    local module_id="$1"
    local _name="$2"
    local _start="$3"
    local -n result_ref="$4"

    local _type="${QUESTION_TYPE[$module_id.$_name]}"
    # Several modules may be asked for in one run, and a prompt such as "Port" does not tell which.
    local _prompt="[$module_id] ${QUESTION_PROMPT[$module_id.$_name]}"
    local -a _choices=()
    local _line
    local _status
    local ask_answer
    local ask_problem

    if [[ "$_type" == @(choice|multi) ]]; then
        questions_choices "$module_id" "$_name" || return $?

        while IFS= read -r _line; do
            _choices+=(--choice "${_line%%$'\t'*}" "${_line#*$'\t'}")
        done <<< "${QUESTION_CHOICES[$module_id.$_name]}"

        if [[ -n "$_start" ]] && ! answers_is_listed "$module_id" "$_name" "$_start"; then
            _start=""
        fi
    fi

    while true; do
        _status=0

        case "$_type" in
            choice) ask_choice "$_prompt" ask_answer "${_choices[@]}" --default "$_start" || _status=$? ;;
            multi) ask_multi "$_prompt" ask_answer "${_choices[@]}" --default "$_start" || _status=$? ;;
            confirm) ask_confirm "$_prompt" ask_answer --default "$_start" || _status=$? ;;
            secret) ask_secret "$_prompt" ask_answer || _status=$? ;;
            *) ask_text "$_prompt" ask_answer --default "$_start" || _status=$? ;;
        esac

        if (( _status == 1 )); then
            log_info "cancelled"

            return 1
        fi

        if (( _status != 0 )); then
            log_error "[$module_id] cannot ask for $_name without a terminal"

            return 1
        fi

        if questions_check_answer "$module_id" "$_name" "$ask_answer" ask_problem; then
            result_ref="$ask_answer"

            return 0
        fi

        prompt_print "$_name $ask_problem."

        if [[ "$_type" != "secret" ]]; then
            _start="$ask_answer"
        fi
    done
}

##
# __answers_find_target <text> <targets_name> <id_name>
#
# Finds the target that an ID or alias names.
#
# Returns:
#   1 when no target has this ID or alias.
#
# shellcheck disable=SC2034 # id_ref fills the caller's variable
__answers_find_target() {
    local _text="$1"
    local -n targets_ref="$2"
    local -n id_ref="$3"

    local _target

    for _target in "${targets_ref[@]}"; do
        if [[ "$_text" == "$_target" ]]; then
            id_ref="$_target"

            return 0
        fi
    done

    if ! id_is_valid "$_text"; then
        return 1
    fi

    for _target in "${targets_ref[@]}"; do
        if [[ $'\n'"${MODULE_ALIASES[$_target]:-}"$'\n' == *$'\n'"$_text"$'\n'* ]]; then
            id_ref="$_target"

            return 0
        fi
    done

    return 1
}

##
# __answers_split <option> <what> <text> <targets_name> <id_name> <name_name>
#
# Splits "<id>.<name>=<...>" and finds the target. Never prints the part after "=".
#
# Returns:
#   2 when the text has another form or names no target (logged).
#
# shellcheck disable=SC2034 # name_ref fills the caller's variable
__answers_split() {
    local _option="$1"
    local _what="$2"
    local _text="$3"
    local _targets_name="$4"
    local _id_name="$5"
    local -n name_ref="$6"

    local _left="${_text%%=*}"

    if [[ "$_text" != *=* || ! "$_left" =~ ^[^.]+\.[^.]+$ ]]; then
        log_error "$_option needs <id>.<name>=<$_what>"

        return 2
    fi

    if ! __answers_find_target "${_left%%.*}" "$_targets_name" "$_id_name"; then
        log_error "$_option $_left: ${_left%%.*} is not one of the modules of this command"

        return 2
    fi

    name_ref="${_left#*.}"
}

##
# __answers_add <option> <id> <name> <json_type> <text> <given_name>
#
# Checks one answer from the command line or file and adds it.
#
# Returns:
#   1 when the choices of the question cannot be listed.
#   2 when the question or the answer is not valid (logged; a secret's answer is never printed).
#
# shellcheck disable=SC2034,SC2178 # given_ref fills the caller's array
__answers_add() {
    local _option="$1"
    local module_id="$2"
    local _name="${3^^}"
    local _json="$4"
    local _value="$5"
    local -n given_ref="$6"

    local _key="$module_id.$_name"
    local _type="${QUESTION_TYPE[$_key]:-}"
    local answers_problem

    if [[ -z "$_type" ]]; then
        log_error "$_option: [$module_id] has no question $_name"

        return 2
    fi

    if [[ "$_type" == "secret" && "$_option" != "--set-file" ]]; then
        log_error "$_option: [$module_id] $_name is a secret; use --set-file" \
            "$module_id.$_name=<path>"

        return 2
    fi

    if [[ "$_type" != "secret" && "$_option" == "--set-file" ]]; then
        log_error "$_option: [$module_id] $_name is not a secret; use --set"

        return 2
    fi

    if [[ "$_json" != "string" && "$_type:$_json" != @(confirm:boolean|number:number|multi:array) ]]; then
        log_error "$_option: [$module_id] $_name has the wrong JSON type for a $_type question"

        return 2
    fi

    if [[ "$_type" == "confirm" ]]; then
        case "${_value,,}" in
            yes | true) _value=1 ;;
            no | false) _value=0 ;;
        esac
    fi

    if [[ "$_type" == @(choice|multi) ]]; then
        questions_choices "$module_id" "$_name" || return $?
    fi

    if ! questions_check_answer "$module_id" "$_name" "$_value" answers_problem; then
        log_error "$_option: [$module_id] $_name $answers_problem"

        return 2
    fi

    given_ref["$_key"]="$_value"
}

# Returns 0 when every condition of the question's `when` matches the answers found so far. A question without an answer
# never matches.
__answers_is_asked() {
    local _key="$1.$2"
    local -n so_far_ref="$3"

    local module_id="$1"
    local _line
    local _other
    local _wanted

    if [[ -z "${QUESTION_WHEN[$_key]:-}" ]]; then
        return 0
    fi

    while IFS= read -r _line; do
        _other="${_line%%$'\t'*}"
        _wanted="${_line#*$'\t'}"

        if [[ -z "${so_far_ref[$_other]+set}" ]]; then
            return 1
        fi

        if [[ "${QUESTION_TYPE[$module_id.$_other]}" == "multi" ]]; then
            [[ ",${so_far_ref[$_other]}," == *",$_wanted,"* ]] || return 1
        else
            [[ "${so_far_ref[$_other]}" == "$_wanted" ]] || return 1
        fi
    done <<< "${QUESTION_WHEN[$_key]}"
}

##
# __answers_replace <line> <answers_name> <result_name>
#
# Replaces the placeholders of one line, from left to right.
#
# Returns:
#   1 when a placeholder has no answer.
#
# shellcheck disable=SC2034,SC2178 # result_ref fills the caller's variable
__answers_replace() {
    local _rest="$1"
    local -n answers_ref="$2"
    local -n result_ref="$3"

    local LC_ALL=C
    local _done=""
    local _placeholder

    while [[ "$_rest" =~ \{([A-Z][A-Z0-9_]*)\} ]]; do
        _placeholder="${BASH_REMATCH[1]}"
        _done+="${_rest%%"{$_placeholder}"*}"
        _rest="${_rest#*"{$_placeholder}"}"

        if [[ "$_placeholder" == "VERSION" ]]; then
            _done+="{VERSION}"
        elif [[ -n "${answers_ref[$_placeholder]:-}" ]]; then
            _done+="${answers_ref[$_placeholder]}"
        else
            return 1
        fi
    done

    result_ref="$_done$_rest"
}
