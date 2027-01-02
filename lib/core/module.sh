#!/usr/bin/env bash
#
# Modules: one folder per module in MP_MODULES, named after its ID, holding module.conf. Loads and validates module.conf
# against the schema of its SOURCE and STRATEGY.

if [[ -n "${__MP_CORE_MODULE_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_MODULE_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/id.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/conf.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/schema.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/category.sh"

# Result of the last module_load_all call, keyed by module ID, for valid modules only.
declare -gA MODULE_NAME=()
declare -gA MODULE_DESCRIPTION=()
declare -gA MODULE_CATEGORY=()
declare -gA MODULE_VENDOR=()
declare -gA MODULE_TAGS=()
declare -gA MODULE_ALIASES=()
declare -gA MODULE_SOURCE=()
declare -gA MODULE_STRATEGY=()

##
# module_ids <result_name>
#
# Lists the module IDs: folders in MP_MODULES whose name is a valid ID and that module_exists accepts, in byte order.
# Symlinks, folders without module.conf and other entries are ignored, whatever the caller's glob options.
#
# Parameters:
#   result_name    Indexed array to fill, reset first.
#
# Returns:
#   1 when MP_MODULES is not set or is not a folder (D52).
#
# shellcheck disable=SC2034,SC2178 # ids_ref fills the caller's array
module_ids() {
    local -n ids_ref="$1"

    local LC_ALL=C
    local _path
    local module_id

    ids_ref=()

    __module_dir_set || return $?

    for _path in "$MP_MODULES"/*; do
        module_id="${_path##*/}"

        if id_is_valid "$module_id" && module_exists "$module_id"; then
            ids_ref+=("$module_id")
        fi
    done
}

##
# module_exists <id>
#
# Checks whether the catalog has a module, which may still be invalid. A folder without module.conf is no module: Git
# leaves it behind when it deletes a module whose folder holds other files.
#
# Parameters:
#   id    Module ID.
#
# Returns:
#   1 when modules/<id>/module.conf is not a regular file, or the folder is a symlink.
#
module_exists() {
    local folder="${MP_MODULES:-}/$1"

    [[ -d "$folder" && ! -L "$folder" && -f "$folder/module.conf" && ! -L "$folder/module.conf" ]]
}

##
# module_load <id> <result_name>
#
# Reads modules/<id>/module.conf once, allowing every schema key, then checks it against the schema of its SOURCE and
# STRATEGY: the pair, keys valid elsewhere but not for this pair (reported without a line number, D50), required keys, value formats (D5) and the category. Every problem is logged; errors other than the parser's start
# with "[<id>]".
#
# Parameters:
#   id             Module ID.
#   result_name    Associative array to fill with the module's keys; repeatable values are newline-joined.
#
# Returns:
#   1 when MP_MODULES is not set or is not a folder, or the module is missing or invalid; the result must not be used then.
#
# shellcheck disable=SC2034 # the key arrays are read through conf_read's namerefs
module_load() {
    local module_id="$1"
    local -n config_ref="$2"

    local LC_ALL=C
    local -a module_all_keys
    local -a module_all_repeatable
    local _file
    local _source
    local _strategy
    local _failed=0

    __module_dir_set || return $?

    if ! id_is_valid "$module_id"; then
        log_error "invalid module ID: $module_id"

        return 1
    fi

    _file="$MP_MODULES/$module_id/module.conf"

    if ! module_exists "$module_id"; then
        log_error "[$module_id] module not found"

        return 1
    fi

    schema_all_keys module_all_keys module_all_repeatable
    conf_read "$_file" "$2" module_all_keys module_all_repeatable || return $?

    _source="${config_ref[SOURCE]:-}"
    _strategy="${config_ref[STRATEGY]:-}"

    __module_check_pair "$module_id" "$_source" "$_strategy" || return $?
    __module_check_keys "$module_id" "$2" module_all_keys "$_source" "$_strategy" || _failed=1
    __module_check_values "$module_id" "$2" || _failed=1

    if (( _failed )); then
        return 1
    fi
}

##
# module_load_all <ids_name> <errors_name>
#
# Loads every module, logging each invalid one, then checks aliases across the catalog: an alias equal to the ID of
# any module, valid or not, or shared by two or more modules, makes the modules with it invalid.
#
# Parameters:
#   ids_name       Indexed array to fill with the valid module IDs, in byte order.
#   errors_name    Indexed array to fill with the invalid module IDs, in byte order.
#
# Results (library-owned, keyed by module ID, valid modules only; callers must not modify them):
#   MODULE_NAME, MODULE_DESCRIPTION, MODULE_CATEGORY, MODULE_VENDOR, MODULE_SOURCE, MODULE_STRATEGY
#                     The module's value, or empty when the key is absent (VENDOR).
#   MODULE_TAGS, MODULE_ALIASES
#                     Newline-joined values, or empty.
#
# Returns:
#   1 when MP_MODULES is not set or is not a folder.
#
# shellcheck disable=SC2034 # valid_ref and invalid_ref fill the caller's arrays
module_load_all() {
    local -n valid_ref="$1"
    local -n invalid_ref="$2"

    local -a module_all_ids
    local -A module_config
    local -A module_bad=()
    local module_id

    valid_ref=()
    invalid_ref=()
    MODULE_NAME=()
    MODULE_DESCRIPTION=()
    MODULE_CATEGORY=()
    MODULE_VENDOR=()
    MODULE_TAGS=()
    MODULE_ALIASES=()
    MODULE_SOURCE=()
    MODULE_STRATEGY=()

    module_ids module_all_ids || return $?

    for module_id in "${module_all_ids[@]}"; do
        if ! module_load "$module_id" module_config; then
            module_bad["$module_id"]=1
            continue
        fi

        MODULE_NAME[$module_id]="${module_config[NAME]}"
        MODULE_DESCRIPTION[$module_id]="${module_config[DESCRIPTION]}"
        MODULE_CATEGORY[$module_id]="${module_config[CATEGORY]}"
        MODULE_VENDOR[$module_id]="${module_config[VENDOR]:-}"
        MODULE_TAGS[$module_id]="${module_config[TAG]:-}"
        MODULE_ALIASES[$module_id]="${module_config[ALIAS]:-}"
        MODULE_SOURCE[$module_id]="${module_config[SOURCE]}"
        MODULE_STRATEGY[$module_id]="${module_config[STRATEGY]}"
    done

    __module_check_aliases module_all_ids module_bad

    for module_id in "${module_all_ids[@]}"; do
        if [[ -z "${module_bad[$module_id]:-}" ]]; then
            valid_ref+=("$module_id")
            continue
        fi

        invalid_ref+=("$module_id")
        unset 'MODULE_NAME[$module_id]' 'MODULE_DESCRIPTION[$module_id]' 'MODULE_CATEGORY[$module_id]' \
            'MODULE_VENDOR[$module_id]' 'MODULE_TAGS[$module_id]' 'MODULE_ALIASES[$module_id]' \
            'MODULE_SOURCE[$module_id]' 'MODULE_STRATEGY[$module_id]'
    done
}

# Prints the arguments joined with ", ".
__module_join() {
    local text=""

    if (( $# > 0 )); then
        printf -v text '%s, ' "$@"
    fi

    printf '%s' "${text%, }"
}

__module_dir_set() {
    if [[ -z "${MP_MODULES:-}" ]]; then
        log_error "MP_MODULES is not set"

        return 1
    fi

    if [[ ! -d "$MP_MODULES" ]]; then
        log_error "MP_MODULES is not a folder: $MP_MODULES"

        return 1
    fi
}

##
# __module_check_pair <id> <source> <strategy>
#
# Returns:
#   1 when SOURCE or STRATEGY is missing or invalid, or the pair is invalid (logged). Fills the SCHEMA_* arrays
#   otherwise.
#
__module_check_pair() {
    local module_id="$1"
    local source="$2"
    local strategy="$3"
    local failed=0

    if [[ -z "$source" ]]; then
        log_error "[$module_id] module.conf: missing required key SOURCE"
        failed=1
    elif ! schema_has_source "$source"; then
        log_error "[$module_id] module.conf: unknown SOURCE $source" \
            "(valid: $(__module_join "${SCHEMA_SOURCES[@]}"))"
        failed=1
    fi

    if [[ -z "$strategy" ]]; then
        log_error "[$module_id] module.conf: missing required key STRATEGY"
        failed=1
    elif ! schema_has_strategy "$strategy"; then
        log_error "[$module_id] module.conf: unknown STRATEGY $strategy" \
            "(valid: $(__module_join "${SCHEMA_STRATEGIES[@]}"))"
        failed=1
    fi

    if (( failed )); then
        return 1
    fi

    if ! schema_keys "$source" "$strategy"; then
        log_error "[$module_id] module.conf: invalid SOURCE/STRATEGY pair: $source/$strategy"

        return 1
    fi
}

##
# __module_check_keys <id> <conf_name> <all_keys_name> <source> <strategy>
#
# Checks the keys of a parsed module against SCHEMA_* (filled by __module_check_pair): keys not valid for the pair, and
# missing required keys. Repeats need no check here: a key repeatable anywhere is repeatable wherever it is allowed
# (test_schema.sh checks this), and conf_read already rejects repeats of the others. Walks the keys in schema order, so the errors come in
# a stable order.
#
# Returns:
#   1 when any key is wrong (logged).
#
__module_check_keys() {
    local module_id="$1"
    local -n config_ref="$2"
    local -n all_keys_ref="$3"
    local _pair="SOURCE=$4 STRATEGY=$5"

    local -A _allowed=()
    local _key
    local _failed=0

    for _key in "${SCHEMA_ALLOWED[@]}"; do
        _allowed[$_key]=1
    done

    for _key in "${all_keys_ref[@]}"; do
        if [[ -z "${config_ref[$_key]+set}" ]]; then
            continue
        fi

        if [[ -z "${_allowed[$_key]:-}" ]]; then
            log_error "[$module_id] module.conf: key $_key is not valid with $_pair" \
                "(allowed: $(__module_join "${SCHEMA_ALLOWED[@]}"))"
            _failed=1
        fi
    done

    for _key in "${SCHEMA_REQUIRED[@]}"; do
        if [[ -z "${config_ref[$_key]+set}" ]]; then
            log_error "[$module_id] module.conf: missing required key $_key"
            _failed=1
        fi
    done

    if (( _failed )); then
        return 1
    fi
}

##
# __module_check_values <id> <conf_name>
#
# Checks value formats: ALIAS, TAG, VENDOR, CATEGORY and APT_SOURCE_NAME are IDs (D5), HOMEPAGE starts with https://, no
# value holds a tab, CATEGORY has a category file, REPOSITORY is a path on GitHub or GitLab, REPO_COMPONENT fits
# REPO_SUITE, RESOLVER is known and has a PRODUCT, the keys of SOURCE=git and each PIP_PACKAGE are valid, and the first
# BIN of STRATEGY=binary has a file name. A suite or a BIN with the answer to a question is checked by apt_repo_add or
# binary_check_install, once the answers are known. REPOSITORY, the keys of git and PIP_PACKAGE cannot have one: the
# latest version is looked up without the answers.
#
# Returns:
#   1 when any value is wrong (logged).
#
__module_check_values() {
    local module_id="$1"
    local -n config_ref="$2"

    local -a _lines
    local _key
    local _line
    local _problem
    local _program
    local _failed=0

    for _key in "${!config_ref[@]}"; do
        if [[ "${config_ref[$_key]}" == *$'\t'* ]]; then
            log_error "[$module_id] module.conf: $_key contains a tab"
            _failed=1
        fi
    done

    for _key in ALIAS TAG VENDOR CATEGORY APT_SOURCE_NAME; do
        if [[ -z "${config_ref[$_key]+set}" ]]; then
            continue
        fi

        mapfile -t _lines <<< "${config_ref[$_key]}"

        for _line in "${_lines[@]}"; do
            if ! id_is_valid "$_line"; then
                log_error "[$module_id] module.conf: $_key $_line is not a valid ID" \
                    "(lowercase letters, digits and -, starting with a letter or digit)"
                _failed=1
            fi
        done
    done

    if [[ -n "${config_ref[HOMEPAGE]+set}" && "${config_ref[HOMEPAGE]}" != https://* ]]; then
        log_error "[$module_id] module.conf: HOMEPAGE must start with https://"
        _failed=1
    fi

    if [[ -n "${config_ref[CATEGORY]+set}" ]] && id_is_valid "${config_ref[CATEGORY]}" \
        && ! category_exists "${config_ref[CATEGORY]}"; then
        log_error "[$module_id] unknown category: ${config_ref[CATEGORY]}"
        _failed=1
    fi

    if [[ -n "${config_ref[REPOSITORY]+set}" ]]; then
        _problem="$(__module_repository_problem "${config_ref[SOURCE]}" "${config_ref[REPOSITORY]}")"

        if [[ -n "$_problem" ]]; then
            log_error "[$module_id] module.conf: REPOSITORY $_problem"
            _failed=1
        fi
    fi

    # The Ubuntu release never has a "/", so it does not matter which one it is.
    _line="${config_ref[REPO_SUITE]:-}"
    _line="${_line//"{UBUNTU_CODENAME}"/x}"
    _line="${_line//"{UBUNTU_VERSION}"/x}"

    if [[ -n "$_line" && "$_line" != *"{"* ]]; then
        _problem="$(schema_component_problem "$_line" "${config_ref[REPO_COMPONENT]:-}")"

        if [[ -n "$_problem" ]]; then
            log_error "[$module_id] module.conf: $_problem"
            _failed=1
        fi
    fi

    if [[ "${config_ref[SOURCE]}" == "external" ]]; then
        _problem="$(schema_resolver_problem "${config_ref[RESOLVER]:-}" "${config_ref[PRODUCT]:-}")"

        if [[ -n "$_problem" ]]; then
            log_error "[$module_id] module.conf: $_problem"
            _failed=1
        fi
    fi

    if [[ "${config_ref[SOURCE]}" == "git" && -n "${config_ref[REPOSITORY_URL]+set}" ]]; then
        _problem="$(schema_git_problem "${config_ref[REPOSITORY_URL]}" "${config_ref[RELEASE_TAG]:-}" \
            "${config_ref[BRANCH]:-}")"

        if [[ -n "$_problem" ]]; then
            log_error "[$module_id] module.conf: $_problem"
            _failed=1
        fi
    fi

    if [[ -n "${config_ref[PIP_PACKAGE]+set}" ]]; then
        mapfile -t _lines <<< "${config_ref[PIP_PACKAGE]}"

        for _line in "${_lines[@]}"; do
            _problem="$(schema_pip_problem "$_line")"

            if [[ -n "$_problem" ]]; then
                log_error "[$module_id] module.conf: PIP_PACKAGE $_line $_problem"
                _failed=1
            fi
        done
    fi

    if [[ "${config_ref[STRATEGY]}" == "binary" && -n "${config_ref[BIN]+set}" ]]; then
        _program="$(schema_bin_program "${config_ref[BIN]}")"
        _problem="$(schema_bin_program_problem "$_program")"

        if [[ -n "$_problem" && "$_program" != *"{"* ]]; then
            log_error "[$module_id] module.conf: the program BIN=$_program $_problem"
            _failed=1
        fi
    fi

    if [[ "${config_ref[DESKTOP_TERMINAL]-1}" != "1" ]]; then
        log_error "[$module_id] module.conf: DESKTOP_TERMINAL must be 1; without it, the program gets no terminal"
        _failed=1
    fi

    if (( _failed )); then
        return 1
    fi
}

# Prints why a value of REPOSITORY is not valid with this source, or nothing.
__module_repository_problem() {
    local source="$1"
    local repository="$2"

    local pattern='^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$'
    local expected="<owner>/<name>"

    if [[ "$source" == "gitlab" ]]; then
        pattern='^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)+$'
        expected="<group>/<project>, with any subgroups in between"
    fi

    # A part of dots only would change the URL that it becomes a part of.
    if [[ ! "$repository" =~ $pattern || "/$repository/" == */@(.|..)/* ]]; then
        printf 'must be %s (letters, digits, ".", "_" and "-")' "$expected"
    fi
}

##
# __module_check_aliases <ids_name> <bad_name>
#
# Marks in bad every module whose alias equals any module ID, or is shared with another module, and logs why. Reads
# MODULE_ALIASES, so only modules that loaded take part.
#
# shellcheck disable=SC2034,SC2178 # bad_ref fills the caller's set
__module_check_aliases() {
    local -n ids_ref="$1"
    local -n bad_ref="$2"

    local -A _is_id=()
    local -A _owners=()
    local -a _alias_list
    local -a _owner_list
    local module_id
    local _alias
    local _owner
    local _others

    for module_id in "${ids_ref[@]}"; do
        _is_id[$module_id]=1
    done

    for module_id in "${ids_ref[@]}"; do
        if [[ -z "${MODULE_ALIASES[$module_id]:-}" ]]; then
            continue
        fi

        mapfile -t _alias_list <<< "${MODULE_ALIASES[$module_id]}"

        for _alias in "${_alias_list[@]}"; do
            if [[ -n "${_is_id[$_alias]:-}" ]]; then
                log_error "[$module_id] alias $_alias is also the ID of module $_alias"
                bad_ref["$module_id"]=1
            fi

            if [[ " ${_owners[$_alias]:-} " != *" $module_id "* ]]; then
                _owners[$_alias]+="${_owners[$_alias]:+ }$module_id"
            fi
        done
    done

    for _alias in "${!_owners[@]}"; do
        read -r -a _owner_list <<< "${_owners[$_alias]}"

        if (( ${#_owner_list[@]} < 2 )); then
            continue
        fi

        for _owner in "${_owner_list[@]}"; do
            _others=" ${_owners[$_alias]} "
            _others="${_others/ $_owner / }"
            _others="${_others# }"
            _others="${_others% }"
            log_error "[$_owner] alias $_alias is also used by module ${_others// /, }"
            bad_ref["$_owner"]=1
        done
    done
}
