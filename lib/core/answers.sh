#!/usr/bin/env bash
#
# Finds the answer to every question without asking: --set and --set-file, the --answers file, the registry, then the
# default. Answers are text: a multi is comma-joined and a confirm is 1 or 0.
#
# The answers given on the command line or in the file are kept in one associative array of the caller, keyed by
# <id>.<NAME>. Every module must be loaded with questions_load first; aliases come from the last module_load_all.

if [[ -n "${__MP_CORE_ANSWERS_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_ANSWERS_LOADED=1

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/schema.sh
source "$MP_LIB/core/schema.sh"
# shellcheck source=lib/core/module.sh
source "$MP_LIB/core/module.sh"
# shellcheck source=lib/core/registry.sh
source "$MP_LIB/core/registry.sh"
# shellcheck source=lib/core/questions.sh
source "$MP_LIB/core/questions.sh"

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
    local answers_file="$1"
    local answers_targets_name="$2"
    local answers_given_name="$3"

    local -a answers_records=()
    local answers_id
    local answers_index
    local answers_each_status
    local answers_status=0

    if [[ ! -r "$answers_file" || -d "$answers_file" ]]; then
        log_error "--answers $answers_file: cannot read"

        return 2
    fi

    if ! command -v jq >/dev/null 2>&1; then
        log_error "jq is not installed; it is needed for --answers"

        return 1
    fi

    # Records of ID, name, JSON type and text, NUL-separated; the last record is jq's exit status.
    mapfile -d '' -t answers_records < <(__answers_read_json "$answers_file")

    if [[ "${answers_records[-1]:-1}" != "0" ]]; then
        log_error "--answers $answers_file: must be one JSON object of module IDs"

        return 2
    fi

    for (( answers_index = 0; answers_index + 3 < ${#answers_records[@]}; answers_index += 4 )); do
        __answers_find_target "${answers_records[answers_index]}" "$answers_targets_name" answers_id || continue

        if [[ "${answers_records[answers_index + 2]}" == "not-an-object" ]]; then
            log_error "--answers $answers_file: ${answers_records[answers_index]} must be an object of NAME: value pairs"
            answers_status=2
            continue
        fi

        answers_each_status=0
        __answers_add "--answers" "$answers_id" "${answers_records[answers_index + 1]}" \
            "${answers_records[answers_index + 2]}" "${answers_records[answers_index + 3]}" "$answers_given_name" \
            || answers_each_status=$?

        if (( answers_each_status > answers_status )); then
            answers_status="$answers_each_status"
        fi
    done

    return "$answers_status"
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
    local answers_text="$1"
    local answers_targets_name="$2"
    local answers_given_name="$3"

    local answers_id
    local answers_name

    __answers_split --set value "$answers_text" "$answers_targets_name" answers_id answers_name || return $?
    __answers_add --set "$answers_id" "$answers_name" string "${answers_text#*=}" "$answers_given_name"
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
    local answers_text="$1"
    local answers_targets_name="$2"
    local answers_given_name="$3"

    local answers_path="${answers_text#*=}"
    local answers_id
    local answers_name
    local answers_line=""

    __answers_split --set-file path "$answers_text" "$answers_targets_name" answers_id answers_name || return $?

    if [[ ! -r "$answers_path" || -d "$answers_path" ]]; then
        log_error "--set-file $answers_id.$answers_name: cannot read $answers_path"

        return 2
    fi

    # read fails on a last line without a newline, which is still an answer.
    IFS= read -r answers_line < "$answers_path" || true
    __answers_add --set-file "$answers_id" "$answers_name" string "$answers_line" "$answers_given_name"
}

##
# answers_resolve <id> <given_name> <answers_name> <missing_name>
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
#
# Returns:
#   1 when the recorded answers cannot be read.
#
# shellcheck disable=SC2034,SC2178 # the namerefs fill the caller's arrays
answers_resolve() {
    local answers_id="$1"
    local -n answers_given_ref="$2"
    local -n answers_result_ref="$3"
    local -n answers_missing_ref="$4"
    local answers_result_name="$3"

    local -a answers_names=()
    local -A answers_recorded=()
    local answers_name
    local answers_key
    local answers_problem
    local answers_asked

    answers_result_ref=()
    answers_missing_ref=()

    if [[ -z "${QUESTION_NAMES[$answers_id]:-}" ]]; then
        return 0
    fi

    registry_answers "$answers_id" answers_recorded || return $?
    mapfile -t answers_names <<< "${QUESTION_NAMES[$answers_id]}"

    for answers_name in "${answers_names[@]}"; do
        answers_key="$answers_id.$answers_name"
        answers_asked=0

        if __answers_is_asked "$answers_id" "$answers_name" "$answers_result_name"; then
            answers_asked=1
        fi

        if (( ! answers_asked )); then
            if [[ -n "${answers_given_ref[$answers_key]+set}" \
                && "${answers_given_ref[$answers_key]}" != "${QUESTION_DEFAULT[$answers_key]:-}" ]]; then
                log_warn "[$answers_id] the answer given for $answers_name is not used:" \
                    "the other answers skip this question"
            fi
        elif [[ -n "${answers_given_ref[$answers_key]+set}" ]]; then
            answers_result_ref["$answers_name"]="${answers_given_ref[$answers_key]}"
            continue
        elif [[ -n "${answers_recorded[$answers_name]+set}" && "${QUESTION_TYPE[$answers_key]}" != "secret" ]]; then
            if questions_check_answer "$answers_id" "$answers_name" "${answers_recorded[$answers_name]}" \
                answers_problem --recorded; then
                answers_result_ref["$answers_name"]="${answers_recorded[$answers_name]}"
                continue
            fi

            log_warn "[$answers_id] the recorded answer for $answers_name is not used: it $answers_problem"
        fi

        if [[ -n "${QUESTION_DEFAULT[$answers_key]+set}" ]]; then
            answers_result_ref["$answers_name"]="${QUESTION_DEFAULT[$answers_key]}"
        elif (( answers_asked )); then
            answers_missing_ref+=("$answers_name")
        fi
    done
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
# shellcheck disable=SC2034,SC2178 # answers_recorded_ref fills the caller's array
answers_record() {
    local answers_id="$1"
    local -n answers_result_ref="$2"
    local -n answers_recorded_ref="$3"

    local answers_name

    answers_recorded_ref=()

    for answers_name in "${!answers_result_ref[@]}"; do
        if [[ "${QUESTION_TYPE[$answers_id.$answers_name]:-}" != "secret" ]]; then
            answers_recorded_ref["$answers_name"]="${answers_result_ref[$answers_name]}"
        fi
    done
}

##
# answers_substitute <id> <config_name> <answers_name>
#
# Replaces every {NAME} in the values of a loaded module.conf with its answer, literally: braces in an answer are not
# replaced again. A line with a placeholder that has no answer is left out, so a PURGE_PATH never loses its last part
# and names the folder above. {VERSION} stays; it belongs to the asset keys.
#
# Parameters:
#   id              Module ID, for errors.
#   config_name     Associative array filled by module_load, changed in place. A key without a line left is removed.
#   answers_name    Associative array filled by answers_resolve or registry_answers.
#
# Returns:
#   1 when a required key has no line left (logged).
#
# shellcheck disable=SC2178 # answers_config_ref changes the caller's array
answers_substitute() {
    local answers_id="$1"
    local -n answers_config_ref="$2"
    local answers_result_name="$3"

    local answers_key
    local answers_line
    local answers_text
    local answers_lines
    local answers_failed=0

    for answers_key in "${!answers_config_ref[@]}"; do
        if [[ "${answers_config_ref[$answers_key]}" != *"{"* ]]; then
            continue
        fi

        answers_lines=""

        while IFS= read -r answers_line; do
            if __answers_replace "$answers_line" "$answers_result_name" answers_text; then
                answers_lines+="${answers_lines:+$'\n'}$answers_text"
            fi
        done <<< "${answers_config_ref[$answers_key]}"

        if [[ -n "$answers_lines" ]]; then
            answers_config_ref["$answers_key"]="$answers_lines"
        else
            unset 'answers_config_ref[$answers_key]'
        fi
    done

    schema_keys "${answers_config_ref[SOURCE]:-}" "${answers_config_ref[STRATEGY]:-}" || return $?

    for answers_key in "${SCHEMA_REQUIRED[@]}"; do
        if [[ -z "${answers_config_ref[$answers_key]+set}" ]]; then
            log_error "[$answers_id] module.conf: no $answers_key is left, because its placeholders have no answer"
            answers_failed=1
        fi
    done

    return "$answers_failed"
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
# shellcheck disable=SC2034,SC2178 # answers_env_ref fills the caller's array
answers_env() {
    local answers_id="$1"
    local -n answers_result_ref="$2"
    local -n answers_env_ref="$3"

    local -a answers_names=()
    local answers_name

    if [[ -z "${QUESTION_NAMES[$answers_id]:-}" ]]; then
        return 0
    fi

    mapfile -t answers_names <<< "${QUESTION_NAMES[$answers_id]}"

    for answers_name in "${answers_names[@]}"; do
        answers_env_ref["ANSWER_$answers_name"]="${answers_result_ref[$answers_name]:-}"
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
# shellcheck disable=SC2034 # answers_id_ref fills the caller's variable
__answers_find_target() {
    local answers_text="$1"
    local -n answers_targets_ref="$2"
    local -n answers_id_ref="$3"

    local answers_target

    for answers_target in "${answers_targets_ref[@]}"; do
        if [[ "$answers_text" == "$answers_target" ]]; then
            answers_id_ref="$answers_target"

            return 0
        fi
    done

    if ! id_is_valid "$answers_text"; then
        return 1
    fi

    for answers_target in "${answers_targets_ref[@]}"; do
        if [[ $'\n'"${MODULE_ALIASES[$answers_target]:-}"$'\n' == *$'\n'"$answers_text"$'\n'* ]]; then
            answers_id_ref="$answers_target"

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
# shellcheck disable=SC2034 # answers_name_ref fills the caller's variable
__answers_split() {
    local answers_option="$1"
    local answers_what="$2"
    local answers_text="$3"
    local answers_targets_name="$4"
    local answers_id_name="$5"
    local -n answers_name_ref="$6"

    local answers_left="${answers_text%%=*}"

    if [[ "$answers_text" != *=* || ! "$answers_left" =~ ^[^.]+\.[^.]+$ ]]; then
        log_error "$answers_option needs <id>.<name>=<$answers_what>"

        return 2
    fi

    if ! __answers_find_target "${answers_left%%.*}" "$answers_targets_name" "$answers_id_name"; then
        log_error "$answers_option $answers_left: ${answers_left%%.*} is not one of the modules of this command"

        return 2
    fi

    answers_name_ref="${answers_left#*.}"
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
# shellcheck disable=SC2034,SC2178 # answers_given_ref fills the caller's array
__answers_add() {
    local answers_option="$1"
    local answers_id="$2"
    local answers_name="${3^^}"
    local answers_json="$4"
    local answers_value="$5"
    local -n answers_given_ref="$6"

    local answers_key="$answers_id.$answers_name"
    local answers_type="${QUESTION_TYPE[$answers_key]:-}"
    local answers_problem

    if [[ -z "$answers_type" ]]; then
        log_error "$answers_option: [$answers_id] has no question $answers_name"

        return 2
    fi

    if [[ "$answers_type" == "secret" && "$answers_option" != "--set-file" ]]; then
        log_error "$answers_option: [$answers_id] $answers_name is a secret; use --set-file" \
            "$answers_id.$answers_name=<path>"

        return 2
    fi

    if [[ "$answers_type" != "secret" && "$answers_option" == "--set-file" ]]; then
        log_error "$answers_option: [$answers_id] $answers_name is not a secret; use --set"

        return 2
    fi

    if [[ "$answers_json" != "string" && "$answers_type:$answers_json" != @(confirm:boolean|number:number|multi:array) ]]; then
        log_error "$answers_option: [$answers_id] $answers_name has the wrong JSON type for a $answers_type question"

        return 2
    fi

    if [[ "$answers_type" == "confirm" ]]; then
        case "${answers_value,,}" in
            yes | true) answers_value=1 ;;
            no | false) answers_value=0 ;;
        esac
    fi

    if [[ "$answers_type" == @(choice|multi) ]]; then
        questions_choices "$answers_id" "$answers_name" || return $?
    fi

    if ! questions_check_answer "$answers_id" "$answers_name" "$answers_value" answers_problem; then
        log_error "$answers_option: [$answers_id] $answers_name $answers_problem"

        return 2
    fi

    answers_given_ref["$answers_key"]="$answers_value"
}

# Returns 0 when every condition of the question's `when` matches the answers found so far. A question without an answer
# never matches.
__answers_is_asked() {
    local answers_key="$1.$2"
    local -n answers_so_far_ref="$3"

    local answers_id="$1"
    local answers_line
    local answers_other
    local answers_wanted

    if [[ -z "${QUESTION_WHEN[$answers_key]:-}" ]]; then
        return 0
    fi

    while IFS= read -r answers_line; do
        answers_other="${answers_line%%$'\t'*}"
        answers_wanted="${answers_line#*$'\t'}"

        if [[ -z "${answers_so_far_ref[$answers_other]+set}" ]]; then
            return 1
        fi

        if [[ "${QUESTION_TYPE[$answers_id.$answers_other]}" == "multi" ]]; then
            [[ ",${answers_so_far_ref[$answers_other]}," == *",$answers_wanted,"* ]] || return 1
        else
            [[ "${answers_so_far_ref[$answers_other]}" == "$answers_wanted" ]] || return 1
        fi
    done <<< "${QUESTION_WHEN[$answers_key]}"
}

##
# __answers_replace <line> <answers_name> <result_name>
#
# Replaces the placeholders of one line, from left to right.
#
# Returns:
#   1 when a placeholder has no answer.
#
# shellcheck disable=SC2034 # answers_replaced_ref fills the caller's variable
__answers_replace() {
    local answers_rest="$1"
    local -n answers_values_ref="$2"
    local -n answers_replaced_ref="$3"

    local LC_ALL=C
    local answers_done=""
    local answers_placeholder

    while [[ "$answers_rest" =~ \{([A-Z][A-Z0-9_]*)\} ]]; do
        answers_placeholder="${BASH_REMATCH[1]}"
        answers_done+="${answers_rest%%"{$answers_placeholder}"*}"
        answers_rest="${answers_rest#*"{$answers_placeholder}"}"

        if [[ "$answers_placeholder" == "VERSION" ]]; then
            answers_done+="{VERSION}"
        elif [[ -n "${answers_values_ref[$answers_placeholder]:-}" ]]; then
            answers_done+="${answers_values_ref[$answers_placeholder]}"
        else
            return 1
        fi
    done

    answers_replaced_ref="$answers_done$answers_rest"
}

##
# __answers_read_json <file>
#
# Prints four NUL-terminated records per answer: module, name, JSON type and text; a list is comma-joined. A module that
# is not an object has the type "not-an-object", and a value that no question accepts keeps its type or is "invalid".
# The last record is jq's exit status, which is not 0 when the file is not one JSON object.
#
__answers_read_json() {
    local answers_file="$1"

    local answers_status=0

    # shellcheck disable=SC2016 # a jq program, not a shell expansion
    jq -sj '
        def item: type == "string" and (contains(",") or contains("\u0000") | not);
        def record($module; $name; $type; $text):
            ($module, $name, $type, $text) | gsub("\u0000"; "?"), "\u0000";

        if length != 1 or (.[0] | type) != "object" then "" | halt_error(5) else .[0] end
        | to_entries[] | .key as $module
        | if .value | type != "object" then record($module; ""; "not-an-object"; "")
        else .value | to_entries[] | .key as $name | .value
            | if type == "string" and (contains("\u0000") | not) then record($module; $name; "string"; .)
            elif type == "array" and all(.[]; item) and (length == 0 or . != [""]) then
                record($module; $name; "array"; join(","))
            elif type == "number" or type == "boolean" then record($module; $name; type; tostring)
            else record($module; $name; "invalid"; "") end
        end
    ' "$answers_file" || answers_status=$?

    printf '%s\0' "$answers_status"
}
