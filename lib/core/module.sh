#!/usr/bin/env bash
#
# Modules: one folder per module in MP_MODULES, named after its ID, holding module.conf. Loads and validates module.conf
# against the schema of its SOURCE and STRATEGY.

if [[ -n "${__MP_CORE_MODULE_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_MODULE_LOADED=1

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"
# shellcheck source=lib/core/id.sh
source "$MP_LIB/core/id.sh"
# shellcheck source=lib/core/conf.sh
source "$MP_LIB/core/conf.sh"
# shellcheck source=lib/core/schema.sh
source "$MP_LIB/core/schema.sh"
# shellcheck source=lib/core/category.sh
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
# Lists the module IDs: folders in MP_MODULES whose name is a valid ID, in byte order. Symlinks and other entries are
# ignored, whatever the caller's glob options.
#
# Parameters:
#   result_name    Indexed array to fill, reset first.
#
# Returns:
#   1 when MP_MODULES is not set or is not a folder (D52).
#
# shellcheck disable=SC2034 # module_ids_ref fills the caller's array
module_ids() {
    local -n module_ids_ref="$1"

    local LC_ALL=C
    local module_path
    local module_id

    module_ids_ref=()

    __module_dir_set || return $?

    for module_path in "$MP_MODULES"/*; do
        module_id="${module_path##*/}"

        if [[ -d "$module_path" && ! -L "$module_path" ]] && id_is_valid "$module_id"; then
            module_ids_ref+=("$module_id")
        fi
    done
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
    local -n module_ref="$2"

    local LC_ALL=C
    local -a module_all_keys
    local -a module_all_repeatable
    local module_file
    local module_source
    local module_strategy
    local module_failed=0

    __module_dir_set || return $?

    if ! id_is_valid "$module_id"; then
        log_error "invalid module ID: $module_id"

        return 1
    fi

    module_file="$MP_MODULES/$module_id/module.conf"

    if [[ ! -d "$MP_MODULES/$module_id" || -L "$MP_MODULES/$module_id" ]] \
        || [[ ! -f "$module_file" || -L "$module_file" ]]; then
        log_error "[$module_id] module not found"

        return 1
    fi

    schema_all_keys module_all_keys module_all_repeatable
    conf_read "$module_file" module_ref module_all_keys module_all_repeatable || return $?

    module_source="${module_ref[SOURCE]:-}"
    module_strategy="${module_ref[STRATEGY]:-}"

    __module_check_pair "$module_id" "$module_source" "$module_strategy" || return $?
    __module_check_keys "$module_id" module_ref module_all_keys "$module_source" "$module_strategy" || module_failed=1
    __module_check_values "$module_id" module_ref || module_failed=1

    if (( module_failed )); then
        return 1
    fi
}

##
# module_load_all <ids_name> <errors_name>
#
# Loads every module, logging each invalid one, then checks aliases across the catalog: an alias equal to any module
# folder's ID, or shared by two or more modules, makes the modules with it invalid.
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
# shellcheck disable=SC2034 # module_valid_ref and module_invalid_ref fill the caller's arrays
module_load_all() {
    local -n module_valid_ref="$1"
    local -n module_invalid_ref="$2"

    local -a module_all_ids
    local -A module_conf
    local -A module_bad=()
    local module_each

    module_valid_ref=()
    module_invalid_ref=()
    MODULE_NAME=()
    MODULE_DESCRIPTION=()
    MODULE_CATEGORY=()
    MODULE_VENDOR=()
    MODULE_TAGS=()
    MODULE_ALIASES=()
    MODULE_SOURCE=()
    MODULE_STRATEGY=()

    module_ids module_all_ids || return $?

    for module_each in "${module_all_ids[@]}"; do
        if ! module_load "$module_each" module_conf; then
            module_bad["$module_each"]=1
            continue
        fi

        MODULE_NAME[$module_each]="${module_conf[NAME]}"
        MODULE_DESCRIPTION[$module_each]="${module_conf[DESCRIPTION]}"
        MODULE_CATEGORY[$module_each]="${module_conf[CATEGORY]}"
        MODULE_VENDOR[$module_each]="${module_conf[VENDOR]:-}"
        MODULE_TAGS[$module_each]="${module_conf[TAG]:-}"
        MODULE_ALIASES[$module_each]="${module_conf[ALIAS]:-}"
        MODULE_SOURCE[$module_each]="${module_conf[SOURCE]}"
        MODULE_STRATEGY[$module_each]="${module_conf[STRATEGY]}"
    done

    __module_check_aliases module_all_ids module_bad

    for module_each in "${module_all_ids[@]}"; do
        if [[ -z "${module_bad[$module_each]:-}" ]]; then
            module_valid_ref+=("$module_each")
            continue
        fi

        module_invalid_ref+=("$module_each")
        unset 'MODULE_NAME[$module_each]' 'MODULE_DESCRIPTION[$module_each]' 'MODULE_CATEGORY[$module_each]' \
            'MODULE_VENDOR[$module_each]' 'MODULE_TAGS[$module_each]' 'MODULE_ALIASES[$module_each]' \
            'MODULE_SOURCE[$module_each]' 'MODULE_STRATEGY[$module_each]'
    done
}

# Prints the arguments joined with ", ".
__module_join() {
    local module_text=""

    if (( $# > 0 )); then
        printf -v module_text '%s, ' "$@"
    fi

    printf '%s' "${module_text%, }"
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
    local module_source="$2"
    local module_strategy="$3"
    local module_failed=0

    if [[ -z "$module_source" ]]; then
        log_error "[$module_id] module.conf: missing required key SOURCE"
        module_failed=1
    elif ! schema_has_source "$module_source"; then
        log_error "[$module_id] module.conf: unknown SOURCE $module_source" \
            "(valid: $(__module_join "${SCHEMA_SOURCES[@]}"))"
        module_failed=1
    fi

    if [[ -z "$module_strategy" ]]; then
        log_error "[$module_id] module.conf: missing required key STRATEGY"
        module_failed=1
    elif ! schema_has_strategy "$module_strategy"; then
        log_error "[$module_id] module.conf: unknown STRATEGY $module_strategy" \
            "(valid: $(__module_join "${SCHEMA_STRATEGIES[@]}"))"
        module_failed=1
    fi

    if (( module_failed )); then
        return 1
    fi

    if ! schema_keys "$module_source" "$module_strategy"; then
        log_error "[$module_id] module.conf: invalid SOURCE/STRATEGY pair: $module_source/$module_strategy"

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
    local -n module_keys_conf_ref="$2"
    local -n module_keys_all_ref="$3"
    local module_pair="SOURCE=$4 STRATEGY=$5"

    local -A module_allowed=()
    local module_key
    local module_failed=0

    for module_key in "${SCHEMA_ALLOWED[@]}"; do
        module_allowed[$module_key]=1
    done

    for module_key in "${module_keys_all_ref[@]}"; do
        if [[ -z "${module_keys_conf_ref[$module_key]+set}" ]]; then
            continue
        fi

        if [[ -z "${module_allowed[$module_key]:-}" ]]; then
            log_error "[$module_id] module.conf: key $module_key is not valid with $module_pair" \
                "(allowed: $(__module_join "${SCHEMA_ALLOWED[@]}"))"
            module_failed=1
        fi
    done

    for module_key in "${SCHEMA_REQUIRED[@]}"; do
        if [[ -z "${module_keys_conf_ref[$module_key]+set}" ]]; then
            log_error "[$module_id] module.conf: missing required key $module_key"
            module_failed=1
        fi
    done

    if (( module_failed )); then
        return 1
    fi
}

##
# __module_check_values <id> <conf_name>
#
# Checks value formats: ALIAS, TAG, VENDOR and CATEGORY are IDs (D5), UPDATE is none, HOMEPAGE starts with https://,
# no value holds a tab, and CATEGORY has a category file.
#
# Returns:
#   1 when any value is wrong (logged).
#
__module_check_values() {
    local module_id="$1"
    local -n module_values_conf_ref="$2"

    local -a module_lines
    local module_key
    local module_line
    local module_failed=0

    for module_key in "${!module_values_conf_ref[@]}"; do
        if [[ "${module_values_conf_ref[$module_key]}" == *$'\t'* ]]; then
            log_error "[$module_id] module.conf: $module_key contains a tab"
            module_failed=1
        fi
    done

    for module_key in ALIAS TAG VENDOR CATEGORY; do
        if [[ -z "${module_values_conf_ref[$module_key]+set}" ]]; then
            continue
        fi

        mapfile -t module_lines <<< "${module_values_conf_ref[$module_key]}"

        for module_line in "${module_lines[@]}"; do
            if ! id_is_valid "$module_line"; then
                log_error "[$module_id] module.conf: $module_key $module_line is not a valid ID" \
                    "(lowercase letters, digits and -, starting with a letter or digit)"
                module_failed=1
            fi
        done
    done

    if [[ -n "${module_values_conf_ref[UPDATE]+set}" && "${module_values_conf_ref[UPDATE]}" != "none" ]]; then
        log_error "[$module_id] module.conf: UPDATE must be none, got ${module_values_conf_ref[UPDATE]}"
        module_failed=1
    fi

    if [[ -n "${module_values_conf_ref[HOMEPAGE]+set}" && "${module_values_conf_ref[HOMEPAGE]}" != https://* ]]; then
        log_error "[$module_id] module.conf: HOMEPAGE must start with https://"
        module_failed=1
    fi

    if [[ -n "${module_values_conf_ref[CATEGORY]+set}" ]] && id_is_valid "${module_values_conf_ref[CATEGORY]}" \
        && ! category_exists "${module_values_conf_ref[CATEGORY]}"; then
        log_error "[$module_id] unknown category: ${module_values_conf_ref[CATEGORY]}"
        module_failed=1
    fi

    if (( module_failed )); then
        return 1
    fi
}

##
# __module_check_aliases <ids_name> <bad_name>
#
# Marks in bad every module whose alias equals any module ID, or is shared with another module, and logs why. Reads
# MODULE_ALIASES, so only modules that loaded take part.
#
# shellcheck disable=SC2034 # module_alias_bad_ref fills the caller's set
__module_check_aliases() {
    local -n module_alias_ids_ref="$1"
    local -n module_alias_bad_ref="$2"

    local -A module_is_id=()
    local -A module_owners=()
    local -a module_alias_list
    local -a module_owner_list
    local module_each
    local module_alias
    local module_owner
    local module_others

    for module_each in "${module_alias_ids_ref[@]}"; do
        module_is_id[$module_each]=1
    done

    for module_each in "${module_alias_ids_ref[@]}"; do
        if [[ -z "${MODULE_ALIASES[$module_each]:-}" ]]; then
            continue
        fi

        mapfile -t module_alias_list <<< "${MODULE_ALIASES[$module_each]}"

        for module_alias in "${module_alias_list[@]}"; do
            if [[ -n "${module_is_id[$module_alias]:-}" ]]; then
                log_error "[$module_each] alias $module_alias is also the ID of module $module_alias"
                module_alias_bad_ref["$module_each"]=1
            fi

            if [[ " ${module_owners[$module_alias]:-} " != *" $module_each "* ]]; then
                module_owners[$module_alias]+="${module_owners[$module_alias]:+ }$module_each"
            fi
        done
    done

    for module_alias in "${!module_owners[@]}"; do
        read -r -a module_owner_list <<< "${module_owners[$module_alias]}"

        if (( ${#module_owner_list[@]} < 2 )); then
            continue
        fi

        for module_owner in "${module_owner_list[@]}"; do
            module_others=" ${module_owners[$module_alias]} "
            module_others="${module_others/ $module_owner / }"
            module_others="${module_others# }"
            module_others="${module_others% }"
            log_error "[$module_owner] alias $module_alias is also used by module ${module_others// /, }"
            module_alias_bad_ref["$module_owner"]=1
        done
    done
}
