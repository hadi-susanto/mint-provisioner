#!/usr/bin/env bash
#
# The registry: what mp installed, two files per module in the registry folder of the state directory. <id>.conf is
# KEY=value and its presence means that the module is recorded; <id>.answers.json holds the non-secret answers as one
# JSON object of NAME: "text" pairs, and exists only when there are any (D55).

if [[ -n "${__MP_CORE_REGISTRY_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_REGISTRY_LOADED=1

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/id.sh
source "$MP_LIB/core/id.sh"
# shellcheck source=lib/core/conf.sh
source "$MP_LIB/core/conf.sh"
# shellcheck source=lib/core/paths.sh
source "$MP_LIB/core/paths.sh"

# Every key of <id>.conf, in the order they are written. PACKAGE, PPA, APT_SOURCE and APT_KEY are what mp created (D15);
# PURGE_PATH is a copy from module.conf (D65). A module has one repository, whose two files are named after its ID
# (D20), so APT_SOURCE and APT_KEY do not repeat.
declare -gra __REGISTRY_KEYS=(
    VERSION INSTALLED_AT SOURCE STRATEGY PACKAGE PPA APT_SOURCE APT_KEY PURGE_PATH
)
declare -gra __REGISTRY_REPEATABLE=(PACKAGE PPA PURGE_PATH)
declare -gra __REGISTRY_REQUIRED=(INSTALLED_AT SOURCE STRATEGY)

##
# registry_exists <id>
#
# Checks whether a module is recorded. The entry may still be broken; registry_load tells.
#
# Parameters:
#   id    Module ID, or any text a user typed.
#
# Returns:
#   1 when the module is not recorded, the text is not a valid ID, or there is no state directory (logged).
#
registry_exists() {
    local registry_id="$1"

    local registry_dir

    id_is_valid "$registry_id" || return 1
    registry_dir="$(__registry_dir)" || return 1

    __registry_is_file "$registry_dir/$registry_id.conf"
}

##
# registry_ids <result_name>
#
# Lists the recorded modules: <id>.conf files whose name is a valid ID, in byte order. Symlinks and other entries are
# ignored, whatever the caller's glob options.
#
# Parameters:
#   result_name    Indexed array to fill, reset first.
#
# Returns:
#   1 when there is no state directory.
#
# shellcheck disable=SC2034 # registry_ids_ref fills the caller's array
registry_ids() {
    local -n registry_ids_ref="$1"

    local LC_ALL=C
    local registry_dir
    local registry_file
    local registry_id

    registry_ids_ref=()
    registry_dir="$(__registry_dir)" || return $?

    for registry_file in "$registry_dir"/*.conf; do
        registry_id="${registry_file##*/}"
        registry_id="${registry_id%.conf}"

        if __registry_is_file "$registry_file" && id_is_valid "$registry_id"; then
            registry_ids_ref+=("$registry_id")
        fi
    done
}

##
# registry_load <id> <values_name>
#
# Reads what was recorded for a module.
#
# Parameters:
#   id             Module ID.
#   values_name    Associative array to fill, reset first. Values of a repeatable key are newline-joined.
#
# Returns:
#   1 when the ID is invalid, or the entry is missing or broken; the result must not be used then.
#
# shellcheck disable=SC2034 # registry_values_ref fills the caller's array
registry_load() {
    local registry_id="$1"
    local -n registry_values_ref="$2"

    local registry_dir
    local registry_key
    local registry_failed=0

    registry_values_ref=()
    __registry_check_id "$registry_id" || return $?
    registry_dir="$(__registry_dir)" || return $?

    if ! __registry_is_file "$registry_dir/$registry_id.conf"; then
        log_error "[$registry_id] not in the registry"

        return 1
    fi

    conf_read "$registry_dir/$registry_id.conf" registry_values_ref __REGISTRY_KEYS __REGISTRY_REPEATABLE || return $?

    for registry_key in "${__REGISTRY_REQUIRED[@]}"; do
        if [[ -z "${registry_values_ref[$registry_key]:-}" ]]; then
            log_error "$registry_dir/$registry_id.conf: $registry_key is missing"
            registry_failed=1
        fi
    done

    if (( registry_failed )); then
        registry_values_ref=()

        return 1
    fi
}

##
# registry_answers <id> <answers_name>
#
# Reads the recorded answers of a module. Without an answers file, or when the module itself is not recorded, there are
# no answers and jq is not called.
#
# Parameters:
#   id              Module ID.
#   answers_name    Associative array to fill, reset first, keyed by question name.
#
# Returns:
#   1 when the ID is invalid, jq is missing or the file is broken; the result must not be used then.
#
# shellcheck disable=SC2034 # registry_answers_ref fills the caller's array
registry_answers() {
    local registry_id="$1"
    local -n registry_answers_ref="$2"

    local registry_dir
    local registry_file
    local -a registry_records=()
    local registry_index

    registry_answers_ref=()
    __registry_check_id "$registry_id" || return $?
    registry_dir="$(__registry_dir)" || return $?
    registry_file="$registry_dir/$registry_id.answers.json"

    if ! __registry_is_file "$registry_dir/$registry_id.conf" || ! __registry_is_file "$registry_file"; then
        return 0
    fi

    __registry_need_jq "$registry_id" || return $?

    # Names and values alternate, NUL-separated; the last record is jq's exit status.
    mapfile -d '' -t registry_records < <(__registry_read_answers "$registry_file")

    if [[ "${registry_records[-1]:-1}" != "0" ]]; then
        log_error "$registry_file: not a JSON object of NAME: \"text\" pairs"

        return 1
    fi

    for (( registry_index = 0; registry_index + 1 < ${#registry_records[@]}; registry_index += 2 )); do
        registry_answers_ref["${registry_records[registry_index]}"]="${registry_records[registry_index + 1]}"
    done
}

##
# registry_write <id> <values_name> <answers_name>
#
# Records a module, replacing its earlier entry. Everything is checked and written to temporary files first, so a
# failure leaves the old files as they were. The answers are replaced before <id>.conf: an interrupted first write
# never looks like an installed module.
#
# Parameters:
#   id              Module ID.
#   values_name     Associative array of registry keys; values of a repeatable key are newline-joined.
#   answers_name    Associative array of answers keyed by question name, without secrets.
#
# Returns:
#   1 when the ID, a key or a value cannot be recorded, jq is needed but missing, or a file cannot be written.
#
# shellcheck disable=SC2034,SC2178 # the namerefs are only passed on, and also fill arrays in other functions
registry_write() {
    local registry_id="$1"
    local -n registry_values_ref="$2"
    local -n registry_answers_ref="$3"

    local registry_dir
    local registry_conf_tmp=""
    local registry_answers_tmp=""

    __registry_check_id "$registry_id" || return $?
    __registry_check_values "$registry_id" registry_values_ref || return $?
    __registry_check_answers "$registry_id" registry_answers_ref || return $?
    registry_dir="$(__registry_dir)" || return $?

    if mkdir -p -- "$registry_dir" \
        && registry_conf_tmp="$(mktemp -- "$registry_dir/.$registry_id.conf.XXXXXX")" \
        && __registry_print_conf registry_values_ref > "$registry_conf_tmp" \
        && registry_answers_tmp="$(mktemp -- "$registry_dir/.$registry_id.answers.XXXXXX")" \
        && __registry_print_answers registry_answers_ref > "$registry_answers_tmp" \
        && __registry_replace_answers "$registry_answers_tmp" "$registry_dir/$registry_id.answers.json" \
        && mv -fT -- "$registry_conf_tmp" "$registry_dir/$registry_id.conf"; then
        return 0
    fi

    log_error "[$registry_id] cannot write the registry in $registry_dir"

    if [[ -n "$registry_conf_tmp" ]]; then
        rm -f -- "${registry_conf_tmp:?}"
    fi

    if [[ -n "$registry_answers_tmp" ]]; then
        rm -f -- "${registry_answers_tmp:?}"
    fi

    return 1
}

##
# registry_delete <id>
#
# Forgets a module: deletes <id>.conf first, then its answers. A module that is not recorded is not an error.
#
# Parameters:
#   id    Module ID.
#
# Returns:
#   1 when the ID is invalid or a file cannot be deleted.
#
registry_delete() {
    local registry_id="$1"

    local registry_dir

    __registry_check_id "$registry_id" || return $?
    registry_dir="$(__registry_dir)" || return $?

    if ! rm -f -- "${registry_dir:?}/${registry_id:?}.conf" \
        || ! rm -f -- "${registry_dir:?}/${registry_id:?}.answers.json"; then
        log_error "[$registry_id] cannot delete the registry entry in $registry_dir"

        return 1
    fi
}

# Prints the registry folder.
__registry_dir() {
    local registry_state

    registry_state="$(mp_state_dir)" || return $?

    printf '%s/registry\n' "$registry_state"
}

__registry_is_file() {
    [[ -f "$1" && ! -L "$1" ]]
}

__registry_check_id() {
    if ! id_is_valid "$1"; then
        log_error "invalid module ID: $1"

        return 1
    fi
}

__registry_need_jq() {
    if ! command -v jq >/dev/null 2>&1; then
        log_error "[$1] jq is not installed; it is needed for the recorded answers"

        return 1
    fi
}

##
# __registry_check_values <id> <values_name>
#
# Checks that conf_read can read the values back (D47, D48) and that no required key is missing. Logs every problem.
#
# Returns:
#   1 when a value or key cannot be recorded.
#
__registry_check_values() {
    local registry_check_id="$1"
    local -n registry_check_ref="$2"

    local registry_check_key
    local registry_check_problem
    local registry_check_failed=0

    for registry_check_key in "${!registry_check_ref[@]}"; do
        registry_check_problem="$(__registry_value_problem "$registry_check_key" \
            "${registry_check_ref[$registry_check_key]}")"

        if [[ -n "$registry_check_problem" ]]; then
            log_error "[$registry_check_id] cannot record $registry_check_key: $registry_check_problem"
            registry_check_failed=1
        fi
    done

    for registry_check_key in "${__REGISTRY_REQUIRED[@]}"; do
        if [[ -z "${registry_check_ref[$registry_check_key]+set}" ]]; then
            log_error "[$registry_check_id] cannot record the module without $registry_check_key"
            registry_check_failed=1
        fi
    done

    return "$registry_check_failed"
}

# Prints why conf_read could not read back a key with this value, or nothing.
__registry_value_problem() {
    local registry_key="$1"
    local registry_value="$2"

    local registry_line

    if ! __registry_in "$registry_key" "${__REGISTRY_KEYS[@]}"; then
        printf 'unknown key'

        return 0
    fi

    if [[ "$registry_value" == *$'\r'* ]]; then
        printf 'the value holds a carriage return'

        return 0
    fi

    if [[ "$registry_value" == *$'\n'* ]] && ! __registry_in "$registry_key" "${__REGISTRY_REPEATABLE[@]}"; then
        printf 'the value holds a newline'

        return 0
    fi

    while IFS= read -r registry_line; do
        if [[ -z "$registry_line" ]]; then
            printf 'empty value'

            return 0
        fi

        if [[ "$registry_line" == *\"* && "$registry_line" == *\'* ]]; then
            printf 'the value holds both quote characters'

            return 0
        fi
    done <<< "$registry_value"
}

# Checks the answer names and, when there are answers, that jq is there to write them.
__registry_check_answers() {
    local registry_check_id="$1"
    local -n registry_check_ref="$2"

    local LC_ALL=C
    local registry_check_name

    if (( ${#registry_check_ref[@]} == 0 )); then
        return 0
    fi

    for registry_check_name in "${!registry_check_ref[@]}"; do
        if [[ ! "$registry_check_name" =~ ^[A-Z][A-Z0-9_]*$ ]]; then
            log_error "[$registry_check_id] cannot record an answer named $registry_check_name"

            return 1
        fi
    done

    __registry_need_jq "$registry_check_id"
}

# Prints checked values in the .conf format, in the order of __REGISTRY_KEYS.
__registry_print_conf() {
    local -n registry_print_ref="$1"

    local registry_print_key
    local registry_print_line
    local registry_print_quote

    for registry_print_key in "${__REGISTRY_KEYS[@]}"; do
        if [[ -z "${registry_print_ref[$registry_print_key]+set}" ]]; then
            continue
        fi

        while IFS= read -r registry_print_line; do
            registry_print_quote='"'

            if [[ "$registry_print_line" == *\"* ]]; then
                registry_print_quote="'"
            fi

            printf '%s=%s%s%s\n' "$registry_print_key" "$registry_print_quote" "$registry_print_line" \
                "$registry_print_quote" || return 1
        done <<< "${registry_print_ref[$registry_print_key]}"
    done
}

# Prints the answers as a JSON object sorted by name, or nothing when there are none. Each value is the argument of an
# --arg, so one that starts with "-" is not read as an option.
__registry_print_answers() {
    local -n registry_print_ref="$1"

    local -a registry_print_args=()
    local registry_print_name

    if (( ${#registry_print_ref[@]} == 0 )); then
        return 0
    fi

    for registry_print_name in "${!registry_print_ref[@]}"; do
        registry_print_args+=(--arg "$registry_print_name" "${registry_print_ref[$registry_print_name]}")
    done

    # shellcheck disable=SC2016 # a jq program, not a shell expansion
    jq -nS "${registry_print_args[@]}" '$ARGS.named'
}

# Prints the name and value of every answer in a file, then jq's exit status, each ending with NUL. The status is not 0
# when the file is anything but one object of NAME: "text" pairs.
__registry_read_answers() {
    local registry_read_file="$1"

    local registry_read_status=0

    jq -sj '
        if length == 1 and (.[0] | type == "object" and (to_entries | all(
            (.key | test("^[A-Z][A-Z0-9_]*$"))
            and (.value | type == "string" and (explode | all(. != 0)))
        )))
        then .[0] | to_entries[] | .key, "\u0000", .value, "\u0000"
        else error("not an object of answers")
        end
    ' "$registry_read_file" 2>/dev/null || registry_read_status=$?

    printf '%s\0' "$registry_read_status"
}

# Moves the new answers into place, or deletes both files when the new one is empty.
__registry_replace_answers() {
    local registry_new="$1"
    local registry_old="$2"

    if [[ -s "$registry_new" ]]; then
        mv -fT -- "$registry_new" "$registry_old"

        return $?
    fi

    rm -f -- "${registry_new:?}" "${registry_old:?}"
}

# Checks whether the first argument equals one of the others.
__registry_in() {
    local registry_needle="$1"
    shift

    local registry_each

    for registry_each in "$@"; do
        if [[ "$registry_each" == "$registry_needle" ]]; then
            return 0
        fi
    done

    return 1
}
