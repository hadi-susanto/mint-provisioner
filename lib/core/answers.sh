#!/usr/bin/env bash
#
# Finds the answer to every question: --set and --set-file, the --answers file, a prompt when the command allows it, the
# registry, then the default. Answers are text: a multi is comma-joined and a confirm is 1 or 0.
#
# The library keeps the answers of every module (D109). Every module must be loaded with questions_load first; aliases
# come from the last module_load_all.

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
# shellcheck source=/dev/null
source "$MP_LIB/core/module.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/registry.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/questions.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/prompt.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/system.sh"

# Results of answers_resolve and answers_load_recorded; see answers_resolve.
declare -gA ANSWERS_VALUE=()
declare -gA ANSWERS_MISSING=()

# Answers collected by the answers_read_* functions, keyed by <id>.<NAME>. Never reset: a process runs one command.
declare -gA __ANSWERS_GIVEN=()

##
# answers_read_file <file> <targets_name>
#
# Adds the answers of an --answers file: one JSON object, { "<id>": { "<NAME>": <value> } } (D55). A value has the JSON
# type of its question, or is the text form that the registry stores. Modules that are not targets are skipped.
#
# Parameters:
#   file            Path of the file; it is read once, so /dev/fd/N works.
#   targets_name    Indexed array of the target module IDs.
#
# Returns:
#   1 when jq is missing or the choices of a question cannot be listed.
#   2 when the file or an answer in it is not valid. Every problem is logged.
#
answers_read_file() {
    local _file="$1"
    local _targets_name="$2"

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
            "${answers_records[_index + 2]}" "${answers_records[_index + 3]}" || _each_status=$?

        if (( _each_status > _status )); then
            _status="$_each_status"
        fi
    done

    return "$_status"
}

##
# answers_read_set <text> <targets_name>
#
# Adds one --set option. Call it after answers_read_file, because the last answer to a question wins.
#
# Parameters:
#   text            "<id>.<name>=<value>": an ID or alias of a target, and a question name in any case.
#   targets_name    Indexed array of the target module IDs.
#
# Returns:
#   1 when the choices of the question cannot be listed.
#   2 when the text, the module, the question or the answer is not valid, or the question is a secret (logged).
#
answers_read_set() {
    local _text="$1"
    local _targets_name="$2"

    local target_id
    local question_name

    __answers_split --set value "$_text" "$_targets_name" target_id question_name || return $?
    __answers_add --set "$target_id" "$question_name" string "${_text#*=}"
}

##
# answers_read_secret <text> <targets_name>
#
# Adds one --set-file option: the answer to a secret is the first line of the file.
#
# Parameters:
#   text            "<id>.<name>=<path>"; /dev/fd/N works.
#   targets_name    Indexed array of the target module IDs.
#
# Returns:
#   2 when the text, the module, the question, the file or the answer is not valid, or the question is not a secret
#   (logged, never with the answer).
#
answers_read_secret() {
    local _text="$1"
    local _targets_name="$2"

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
    __answers_add --set-file "$target_id" "$question_name" string "$_line"
}

##
# answers_resolve <id> [--ask | --strict]
#
# Finds the answer to each question of a module, in file order: the given one, else the recorded one, else the default.
# A question that `when` skips takes its default, or has no answer; a given answer that differs is a warning. Replaces
# the results of this module and keeps those of the others.
#
# Parameters:
#   id       Module ID.
#   --ask    Asks for every answer that is not given, starting from the recorded one or the default (D63).
#   --strict Fails when a recorded answer is not valid any more, instead of using the default with a warning. For
#            mp upgrade, which neither asks nor shows the answers (D121).
#
# Results (library-owned; callers must not modify them):
#   ANSWERS_VALUE      Keyed by <id>.<NAME>: the answers as text, secrets included. A question without an answer is
#                      absent.
#   ANSWERS_MISSING    Keyed by ID: the questions that need an answer and have none, newline-joined; empty without any.
#                      That is not an error here: the command decides (D61). Absent for a module that was not resolved,
#                      also after a failure; its answers must not be used then (D112).
#
# Example: FOLDER has the default /srv, and PASSWORD is a secret.
#
#   Situation                     With --ask                          Without --ask
#   --set <id>.folder=/a          /a, not asked                       /a
#   FOLDER=/b is recorded         asks, starting from /b              /b
#   nothing given or recorded     asks, starting from /srv            /srv
#   PASSWORD not given            asks, starting from nothing         in ANSWERS_MISSING
#   skipped by its `when`         not asked: the default or nothing   the default or nothing
#
# Returns:
#   1 when the recorded answers cannot be read or, with --strict, are not valid any more, choices cannot be listed
#     (logged), or the user cancels a prompt.
#   2 when an option is unknown, or both are given.
#
answers_resolve() {
    local module_id="$1"
    shift

    local -a names=()
    local -A recorded=()
    local name
    local key
    local value
    local found
    local problem
    local reply
    local asked
    local ask=0
    local strict=0
    local failed=0
    local missing=""

    __answers_forget "$module_id"

    if (( $# > 1 )); then
        log_error "answers_resolve: expected one option, got $*"

        return 2
    fi

    case "${1:-}" in
        "") ;;
        --ask) ask=1 ;;
        --strict) strict=1 ;;
        *)
            log_error "answers_resolve: unknown option $1"

            return 2
            ;;
    esac

    if [[ -z "${QUESTION_NAMES[$module_id]:-}" ]]; then
        ANSWERS_MISSING[$module_id]=""

        return 0
    fi

    registry_answers "$module_id" recorded || return $?
    mapfile -t names <<< "${QUESTION_NAMES[$module_id]}"

    for name in "${names[@]}"; do
        key="$module_id.$name"
        asked=0
        found=0
        value=""

        if __answers_is_asked "$module_id" "$name"; then
            asked=1
        fi

        if (( ! asked )); then
            if [[ -n "${__ANSWERS_GIVEN[$key]+set}" \
                && "${__ANSWERS_GIVEN[$key]}" != "${QUESTION_DEFAULT[$key]:-}" ]]; then
                log_warn "[$module_id] the answer given for $name is not used:" \
                    "the other answers skip this question"
            fi
        elif [[ -n "${__ANSWERS_GIVEN[$key]+set}" ]]; then
            ANSWERS_VALUE[$key]="${__ANSWERS_GIVEN[$key]}"
            continue
        elif [[ -n "${recorded[$name]+set}" && "${QUESTION_TYPE[$key]}" != "secret" ]]; then
            if questions_check_answer "$module_id" "$name" "${recorded[$name]}" problem --recorded; then
                value="${recorded[$name]}"
                found=1
            elif (( strict )); then
                log_error "[$module_id] the recorded answer for $name is not valid any more: it $problem;" \
                    "'mp install --force $module_id' asks again"
                failed=1
                continue
            else
                log_warn "[$module_id] the recorded answer for $name is not used: it $problem"
            fi
        fi

        if (( ! found )) && [[ -n "${QUESTION_DEFAULT[$key]+set}" ]]; then
            value="${QUESTION_DEFAULT[$key]}"
            found=1
        fi

        if (( asked && ask )); then
            __answers_ask "$module_id" "$name" "$value" reply || return $?
            ANSWERS_VALUE[$key]="$reply"
        elif (( found )); then
            ANSWERS_VALUE[$key]="$value"
        elif (( asked )); then
            missing+="${missing:+$'\n'}$name"
        fi
    done

    if (( failed )); then
        __answers_forget "$module_id"

        return 1
    fi

    ANSWERS_MISSING[$module_id]="$missing"
}

##
# answers_load_recorded <id>
#
# Takes the answers of a module from the registry alone, for mp remove: no given answer, no default and no check against
# the question (D111). Fills the same results as answers_resolve; no answer is missing.
#
# Parameters:
#   id    Module ID.
#
# Returns:
#   1 when the recorded answers cannot be read (logged).
#
answers_load_recorded() {
    local module_id="$1"

    local -A recorded=()
    local name

    __answers_forget "$module_id"
    registry_answers "$module_id" recorded || return $?

    for name in "${!recorded[@]}"; do
        ANSWERS_VALUE["$module_id.$name"]="${recorded[$name]}"
    done

    ANSWERS_MISSING[$module_id]=""
}

##
# answers_has_given <id>
#
# Parameters:
#   id    Module ID.
#
# Returns:
#   1 when no answers_read_* call added an answer for the module.
#
answers_has_given() {
    local module_id="$1"

    local key

    for key in "${!__ANSWERS_GIVEN[@]}"; do
        if [[ "$key" == "$module_id".* ]]; then
            return 0
        fi
    done

    return 1
}

##
# answers_drop_unlisted <id>
#
# Deletes each answer that choices.sh does not list any more, with a warning, so that no frontend preselects it (D69).
# Call questions_choices for every choice and multi question first.
#
# Parameters:
#   id    Module ID, after answers_resolve.
#
answers_drop_unlisted() {
    local module_id="$1"

    local name
    local key

    while IFS= read -r name; do
        key="$module_id.$name"

        if [[ -n "${ANSWERS_VALUE[$key]+set}" ]] \
            && ! __answers_is_listed "$module_id" "$name" "${ANSWERS_VALUE[$key]}"; then
            unset 'ANSWERS_VALUE[$key]'
        fi
    done <<< "${QUESTION_NAMES[$module_id]:-}"
}

##
# answers_record <id> <recorded_name>
#
# Selects the answers to store in the registry: every answer except the secrets.
#
# Parameters:
#   id               Module ID, after answers_resolve.
#   recorded_name    Associative array to fill, reset first, for registry_write.
#
# Returns:
#   1 when the module was not resolved (logged).
#
# shellcheck disable=SC2034 # recorded_ref fills the caller's array
answers_record() {
    local module_id="$1"
    local -n recorded_ref="$2"

    local _name
    local _key

    recorded_ref=()
    __answers_check_resolved "$module_id" || return $?

    while IFS= read -r _name; do
        _key="$module_id.$_name"

        if [[ -n "${ANSWERS_VALUE[$_key]+set}" && "${QUESTION_TYPE[$_key]}" != "secret" ]]; then
            recorded_ref["$_name"]="${ANSWERS_VALUE[$_key]}"
        fi
    done <<< "${QUESTION_NAMES[$module_id]:-}"
}

##
# answers_substitute <id> <config_name> [--only <key>]
#
# Replaces every {NAME} in the values of a loaded module.conf with its answer, literally: braces in an answer are not
# replaced again. A line with a placeholder that has no answer is left out, so a PURGE_PATH never loses its last part
# and names the folder above. {VERSION} stays; it belongs to the asset keys. {UBUNTU_CODENAME} and {UBUNTU_VERSION} are
# those of the system (D169).
#
# Parameters:
#   id             Module ID, after answers_resolve or answers_load_recorded.
#   config_name    Associative array filled by module_load, changed in place. A key without a line left is removed.
#   --only         Changes this key alone and requires nothing. For mp remove: a question that the catalog added after
#                  the install has no answer, which must not matter for a key that a removal does not use.
#
# Returns:
#   1 when a required key has no line left, the Ubuntu release is needed but not known, or the module was not resolved
#     (logged).
#   2 when an option is unknown.
#
# shellcheck disable=SC2178 # config_ref changes the caller's array
answers_substitute() {
    local module_id="$1"
    local -n config_ref="$2"
    local _config_name="$2"
    shift 2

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

    __answers_check_resolved "$module_id" || return $?

    for _key in "${!config_ref[@]}"; do
        if [[ "${config_ref[$_key]}" != *"{"* || ( -n "$_only" && "$_key" != "$_only" ) ]]; then
            continue
        fi

        # Before the answers: what one of them contains is not replaced.
        __answers_fill_ubuntu "$module_id" "$_config_name" "$_key" || return 1
        _lines=""

        while IFS= read -r _line; do
            if __answers_replace "$module_id" "$_line" answers_text; then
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
# answers_env <id> <env_name>
#
# Adds ANSWER_<NAME> to a hook environment for every question of the module, empty when it has no answer.
#
# Parameters:
#   id          Module ID, after answers_resolve or answers_load_recorded.
#   env_name    Associative array filled by hook_env, added to.
#
# Returns:
#   1 when the module was not resolved (logged).
#
# shellcheck disable=SC2034,SC2178 # env_ref fills the caller's array
answers_env() {
    local module_id="$1"
    local -n env_ref="$2"

    local _name

    __answers_check_resolved "$module_id" || return $?

    while IFS= read -r _name; do
        if [[ -n "$_name" ]]; then
            env_ref["ANSWER_$_name"]="${ANSWERS_VALUE[$module_id.$_name]:-}"
        fi
    done <<< "${QUESTION_NAMES[$module_id]:-}"
}

# Deletes the results of one module. By its prefix, because the registry may hold a question that the catalog dropped.
# An ID has no dot, so the prefix matches no other module.
__answers_forget() {
    local module_id="$1"

    local key

    for key in "${!ANSWERS_VALUE[@]}"; do
        if [[ "$key" == "$module_id".* ]]; then
            unset 'ANSWERS_VALUE[$key]'
        fi
    done

    unset 'ANSWERS_MISSING[$module_id]'
}

# Returns 1 when the module has no results of answers_resolve or answers_load_recorded (logged). Without this check, a
# forgotten call would look like questions without answers (D112).
__answers_check_resolved() {
    local module_id="$1"

    if [[ -z "${ANSWERS_MISSING[$module_id]+set}" ]]; then
        log_error "[$module_id] the answers were not resolved"

        return 1
    fi
}

##
# __answers_is_listed <id> <NAME> <value>
#
# Checks a recorded answer or a default against the choices that choices.sh lists now (D69), so that nobody preselects
# one that is gone. Call questions_choices first.
#
# Returns:
#   1 when it is not among the choices any more (a warning is logged).
#
__answers_is_listed() {
    local module_id="$1"
    local name="$2"
    local value="$3"

    # shellcheck disable=SC2034 # filled through a nameref; its text could be a very long list
    local problem

    # Every other rule was checked when the answer was found, so only the choices can refuse it here.
    if ! questions_check_answer "$module_id" "$name" "$value" problem; then
        log_warn "[$module_id] $name has no default: $value is not among the choices any more"

        return 1
    fi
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

        if [[ -n "$_start" ]] && ! __answers_is_listed "$module_id" "$_name" "$_start"; then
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
# __answers_add <option> <id> <name> <json_type> <text>
#
# Checks one answer from the command line or file and adds it.
#
# Returns:
#   1 when the choices of the question cannot be listed.
#   2 when the question or the answer is not valid (logged; a secret's answer is never printed).
#
__answers_add() {
    local option="$1"
    local module_id="$2"
    local name="${3^^}"
    local json="$4"
    local value="$5"

    local key="$module_id.$name"
    local type="${QUESTION_TYPE[$key]:-}"
    local problem

    if [[ -z "$type" ]]; then
        log_error "$option: [$module_id] has no question $name"

        return 2
    fi

    if [[ "$type" == "secret" && "$option" != "--set-file" ]]; then
        log_error "$option: [$module_id] $name is a secret; use --set-file" \
            "$module_id.$name=<path>"

        return 2
    fi

    if [[ "$type" != "secret" && "$option" == "--set-file" ]]; then
        log_error "$option: [$module_id] $name is not a secret; use --set"

        return 2
    fi

    if [[ "$json" != "string" && "$type:$json" != @(confirm:boolean|number:number|multi:array) ]]; then
        log_error "$option: [$module_id] $name has the wrong JSON type for a $type question"

        return 2
    fi

    if [[ "$type" == "confirm" ]]; then
        case "${value,,}" in
            yes | true) value=1 ;;
            no | false) value=0 ;;
        esac
    fi

    if [[ "$type" == @(choice|multi) ]]; then
        questions_choices "$module_id" "$name" || return $?
    fi

    if ! questions_check_answer "$module_id" "$name" "$value" problem; then
        log_error "$option: [$module_id] $name $problem"

        return 2
    fi

    __ANSWERS_GIVEN[$key]="$value"
}

# Returns 0 when every condition of the question's `when` matches the answers found so far. A question without an answer
# never matches.
__answers_is_asked() {
    local module_id="$1"
    local name="$2"

    local line
    local other
    local wanted

    if [[ -z "${QUESTION_WHEN[$module_id.$name]:-}" ]]; then
        return 0
    fi

    while IFS= read -r line; do
        other="$module_id.${line%%$'\t'*}"
        wanted="${line#*$'\t'}"

        if [[ -z "${ANSWERS_VALUE[$other]+set}" ]]; then
            return 1
        fi

        if [[ "${QUESTION_TYPE[$other]}" == "multi" ]]; then
            [[ ",${ANSWERS_VALUE[$other]}," == *",$wanted,"* ]] || return 1
        else
            [[ "${ANSWERS_VALUE[$other]}" == "$wanted" ]] || return 1
        fi
    done <<< "${QUESTION_WHEN[$module_id.$name]}"
}

##
# __answers_fill_ubuntu <id> <config_name> <key>
#
# Replaces {UBUNTU_CODENAME} and {UBUNTU_VERSION} in one value of a loaded module.conf. Looks up only what it has.
#
# Returns:
#   1 when the Ubuntu release is not known (logged).
#
# shellcheck disable=SC2178 # config_ref changes the caller's array
__answers_fill_ubuntu() {
    local module_id="$1"
    local -n config_ref="$2"
    local _key="$3"

    local ubuntu_release
    local _name

    for _name in UBUNTU_CODENAME UBUNTU_VERSION; do
        if [[ "${config_ref[$_key]}" != *"{$_name}"* ]]; then
            continue
        fi

        # Such as ubuntu_codename.
        if ! "${_name,,}" ubuntu_release; then
            log_error "[$module_id] module.conf: $_key needs the Ubuntu release"

            return 1
        fi

        config_ref["$_key"]="${config_ref[$_key]//"{$_name}"/"$ubuntu_release"}"
    done
}

##
# __answers_replace <id> <line> <result_name>
#
# Replaces the placeholders of one line with the answers of the module, from left to right.
#
# Returns:
#   1 when a placeholder has no answer.
#
# shellcheck disable=SC2034,SC2178 # result_ref fills the caller's variable
__answers_replace() {
    local module_id="$1"
    local _rest="$2"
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
        elif [[ -n "${ANSWERS_VALUE[$module_id.$_placeholder]:-}" ]]; then
            _done+="${ANSWERS_VALUE[$module_id.$_placeholder]}"
        else
            return 1
        fi
    done

    result_ref="$_done$_rest"
}
