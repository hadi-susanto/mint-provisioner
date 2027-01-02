#!/usr/bin/env bash
#
# The registry: what mp installed, two files per module in the registry folder of the state directory. <id>.conf is
# KEY=value and its presence means that the module is recorded; <id>.answers.json holds the non-secret answers as one
# JSON object of NAME: "text" pairs, and exists only when there are any (D55).

if [[ -n "${__MP_CORE_REGISTRY_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_REGISTRY_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/jq.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/id.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/conf.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/paths.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/schema.sh"

# Every key of <id>.conf, in the order they are written. PACKAGE, APT_SOURCE and APT_KEY are what mp created (D15);
# PURGE_PATH is a copy from module.conf (D65). A module has one repository or PPA (D83) with one source file (D20) and
# one key, so APT_SOURCE and APT_KEY do not repeat. HOLD=1 keeps a module at its version; for packages APT knows it
# instead (D118). INSTALL_PATH is the folder of the module, LINK a link to a command in it and DESKTOP its menu entry,
# for every strategy. FILE is a file elsewhere that a hook created (files.sh).
declare -gra __REGISTRY_KEYS=(
    VERSION INSTALLED_AT SOURCE STRATEGY HOLD INSTALL_PATH LINK DESKTOP FILE PACKAGE APT_SOURCE APT_KEY PURGE_PATH
)
declare -gra __REGISTRY_REPEATABLE=(LINK FILE PACKAGE PURGE_PATH)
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
    local module_id="$1"

    local dir

    id_is_valid "$module_id" || return 1
    dir="$(__registry_dir)" || return 1

    __registry_is_file "$dir/$module_id.conf"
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
# shellcheck disable=SC2034 # ids_ref fills the caller's array
registry_ids() {
    local -n ids_ref="$1"

    local LC_ALL=C
    local _dir
    local _file
    local module_id

    ids_ref=()
    _dir="$(__registry_dir)" || return $?

    for _file in "$_dir"/*.conf; do
        module_id="${_file##*/}"
        module_id="${module_id%.conf}"

        if __registry_is_file "$_file" && id_is_valid "$module_id"; then
            ids_ref+=("$module_id")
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
# shellcheck disable=SC2034 # values_ref fills the caller's array
registry_load() {
    local module_id="$1"
    local -n values_ref="$2"

    local _dir
    local _key
    local _failed=0

    values_ref=()
    __registry_check_id "$module_id" || return $?
    _dir="$(__registry_dir)" || return $?

    if ! __registry_is_file "$_dir/$module_id.conf"; then
        log_error "[$module_id] not in the registry"

        return 1
    fi

    conf_read "$_dir/$module_id.conf" "$2" __REGISTRY_KEYS __REGISTRY_REPEATABLE || return $?

    for _key in "${__REGISTRY_REQUIRED[@]}"; do
        if [[ -z "${values_ref[$_key]:-}" ]]; then
            log_error "$_dir/$module_id.conf: $_key is missing"
            _failed=1
        fi
    done

    # Every function of dispatch/strategy.sh relies on this.
    if [[ -n "${values_ref[STRATEGY]:-}" ]] && ! schema_has_strategy "${values_ref[STRATEGY]}"; then
        log_error "$_dir/$module_id.conf: unknown STRATEGY ${values_ref[STRATEGY]}"
        _failed=1
    fi

    if [[ "${values_ref[HOLD]:-1}" != "1" ]]; then
        log_error "$_dir/$module_id.conf: HOLD must be 1"
        _failed=1
    fi

    if (( _failed )); then
        values_ref=()

        return 1
    fi
}

##
# registry_install_dir <id> <result_name>
#
# Finds the folder that holds the install folder of a module: that of the recorded INSTALL_PATH, so an installed module
# stays where it is (D130), else mp_install_dir.
#
# Parameters:
#   id             Module ID.
#   result_name    Variable to fill.
#
# Returns:
#   1 when the entry is broken, its INSTALL_PATH cannot be that of the module, or the folder is not known (logged).
#
# shellcheck disable=SC2034,SC2178 # result_ref fills the caller's variable
registry_install_dir() {
    local module_id="$1"
    local -n result_ref="$2"

    local -A registry_entry=()
    local _path

    if registry_exists "$module_id"; then
        registry_load "$module_id" registry_entry || return 1
    fi

    _path="${registry_entry[INSTALL_PATH]:-}"

    if [[ -z "$_path" ]]; then
        result_ref="$(mp_install_dir)" || return 1

        return 0
    fi

    registry_check_path "$module_id" "$_path" || return 1
    result_ref="${_path%/*}"
}

##
# registry_check_path <id> <path>
#
# Checks an INSTALL_PATH, so a damaged entry cannot name a folder that is not the module's.
#
# Parameters:
#   id      Module ID.
#   path    Value of INSTALL_PATH.
#
# Returns:
#   1 when it is not an absolute path that ends in /<id> (logged).
#
registry_check_path() {
    if [[ "$2" != /*/"$1" || "$2/" == */@(.|..)/* ]]; then
        log_error "[$1] the recorded INSTALL_PATH is not a folder of this module: $2"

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
# shellcheck disable=SC2034 # answers_ref fills the caller's array
registry_answers() {
    local module_id="$1"
    local -n answers_ref="$2"

    local _dir
    local _file
    local -a registry_records=()
    local _index

    answers_ref=()
    __registry_check_id "$module_id" || return $?
    _dir="$(__registry_dir)" || return $?
    _file="$_dir/$module_id.answers.json"

    if ! __registry_is_file "$_dir/$module_id.conf" || ! __registry_is_file "$_file"; then
        return 0
    fi

    jq_require "the recorded answers" --id "$module_id" || return $?

    # Names and values alternate.
    if ! jq_records registry_records -s -f "$MP_LIB/jq/registry-read.jq" "$_file" 2>/dev/null; then
        log_error "$_file: not a JSON object of NAME: \"text\" pairs"

        return 1
    fi

    for (( _index = 0; _index < ${#registry_records[@]}; _index += 2 )); do
        answers_ref["${registry_records[_index]}"]="${registry_records[_index + 1]}"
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
registry_write() {
    local module_id="$1"
    local _values_name="$2"
    local _answers_name="$3"

    local _dir
    local _conf_tmp=""
    local _answers_tmp=""

    __registry_check_id "$module_id" || return $?
    __registry_check_values "$module_id" "$_values_name" || return $?
    __registry_check_answers "$module_id" "$_answers_name" || return $?
    _dir="$(__registry_dir)" || return $?

    if mkdir -p -- "$_dir" \
        && _conf_tmp="$(mktemp -- "$_dir/.$module_id.conf.XXXXXX")" \
        && __registry_print_conf "$_values_name" > "$_conf_tmp" \
        && _answers_tmp="$(mktemp -- "$_dir/.$module_id.answers.XXXXXX")" \
        && __registry_print_answers "$_answers_name" > "$_answers_tmp" \
        && __registry_replace_answers "$_answers_tmp" "$_dir/$module_id.answers.json" \
        && mv -fT -- "$_conf_tmp" "$_dir/$module_id.conf"; then
        return 0
    fi

    log_error "[$module_id] cannot write the registry in $_dir"

    if [[ -n "$_conf_tmp" ]]; then
        rm -f -- "${_conf_tmp:?}"
    fi

    if [[ -n "$_answers_tmp" ]]; then
        rm -f -- "${_answers_tmp:?}"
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
    local module_id="$1"

    local dir

    __registry_check_id "$module_id" || return $?
    dir="$(__registry_dir)" || return $?

    if ! rm -f -- "${dir:?}/${module_id:?}.conf" \
        || ! rm -f -- "${dir:?}/${module_id:?}.answers.json"; then
        log_error "[$module_id] cannot delete the registry entry in $dir"

        return 1
    fi
}

# Prints the registry folder.
__registry_dir() {
    local state

    state="$(mp_state_dir)" || return $?

    printf '%s/registry\n' "$state"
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

##
# __registry_check_values <id> <values_name>
#
# Checks that conf_read can read the values back (D47, D48) and that no required key is missing. Logs every problem.
#
# Returns:
#   1 when a value or key cannot be recorded.
#
# shellcheck disable=SC2178 # values_ref is a nameref
__registry_check_values() {
    local module_id="$1"
    local -n values_ref="$2"

    local _key
    local _problem
    local _failed=0

    for _key in "${!values_ref[@]}"; do
        _problem="$(__registry_value_problem "$_key" \
            "${values_ref[$_key]}")"

        if [[ -n "$_problem" ]]; then
            log_error "[$module_id] cannot record $_key: $_problem"
            _failed=1
        fi
    done

    for _key in "${__REGISTRY_REQUIRED[@]}"; do
        if [[ -z "${values_ref[$_key]+set}" ]]; then
            log_error "[$module_id] cannot record the module without $_key"
            _failed=1
        fi
    done

    return "$_failed"
}

# Prints why conf_read could not read back a key with this value, or nothing.
__registry_value_problem() {
    local key="$1"
    local value="$2"

    local line

    if ! __registry_in "$key" "${__REGISTRY_KEYS[@]}"; then
        printf 'unknown key'

        return 0
    fi

    if [[ "$key" == "HOLD" && "$value" != "1" ]]; then
        printf 'the value must be 1'

        return 0
    fi

    if [[ "$value" == *$'\r'* ]]; then
        printf 'the value holds a carriage return'

        return 0
    fi

    if [[ "$value" == *$'\n'* ]] && ! __registry_in "$key" "${__REGISTRY_REPEATABLE[@]}"; then
        printf 'the value holds a newline'

        return 0
    fi

    while IFS= read -r line; do
        if [[ -z "$line" ]]; then
            printf 'empty value'

            return 0
        fi

        if [[ "$line" == *\"* && "$line" == *\'* ]]; then
            printf 'the value holds both quote characters'

            return 0
        fi
    done <<< "$value"
}

# Checks the answer names and, when there are answers, that jq is there to write them.
# shellcheck disable=SC2178 # answers_ref is a nameref
__registry_check_answers() {
    local module_id="$1"
    local -n answers_ref="$2"

    local LC_ALL=C
    local _name

    if (( ${#answers_ref[@]} == 0 )); then
        return 0
    fi

    for _name in "${!answers_ref[@]}"; do
        if [[ ! "$_name" =~ ^[A-Z][A-Z0-9_]*$ ]]; then
            log_error "[$module_id] cannot record an answer named $_name"

            return 1
        fi
    done

    jq_require "the recorded answers" --id "$module_id"
}

# Prints checked values in the .conf format, in the order of __REGISTRY_KEYS.
__registry_print_conf() {
    local -n values_ref="$1"

    local _key
    local _line
    local _quote

    for _key in "${__REGISTRY_KEYS[@]}"; do
        if [[ -z "${values_ref[$_key]+set}" ]]; then
            continue
        fi

        while IFS= read -r _line; do
            _quote='"'

            if [[ "$_line" == *\"* ]]; then
                _quote="'"
            fi

            printf '%s=%s%s%s\n' "$_key" "$_quote" "$_line" \
                "$_quote" || return 1
        done <<< "${values_ref[$_key]}"
    done
}

# Prints the answers as a JSON object sorted by name, or nothing when there are none. Each value is the argument of an
# --arg, so one that starts with "-" is not read as an option.
# shellcheck disable=SC2178 # answers_ref is a nameref
__registry_print_answers() {
    local -n answers_ref="$1"

    local -a _args=()
    local _name

    if (( ${#answers_ref[@]} == 0 )); then
        return 0
    fi

    for _name in "${!answers_ref[@]}"; do
        _args+=(--arg "$_name" "${answers_ref[$_name]}")
    done

    # shellcheck disable=SC2016 # a jq program, not a shell expansion
    jq -nS "${_args[@]}" '$ARGS.named'
}

# Moves the new answers into place, or deletes both files when the new one is empty.
__registry_replace_answers() {
    local new="$1"
    local old="$2"

    if [[ -s "$new" ]]; then
        mv -fT -- "$new" "$old"

        return $?
    fi

    rm -f -- "${new:?}" "${old:?}"
}

# Checks whether the first argument equals one of the others.
__registry_in() {
    local needle="$1"
    shift

    local each

    for each in "$@"; do
        if [[ "$each" == "$needle" ]]; then
            return 0
        fi
    done

    return 1
}
