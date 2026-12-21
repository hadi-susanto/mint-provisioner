#!/usr/bin/env bash
#
# The module.conf schema: which keys each SOURCE and STRATEGY allows, requires and lets repeat, and which pairs are
# valid. Every source and strategy of the design is listed, also those implemented in later phases, so the contract
# tests cover the whole catalog from the start.

if [[ -n "${__MP_CORE_SCHEMA_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_SCHEMA_LOADED=1

# Valid SOURCE and STRATEGY values, in display order.
declare -gra SCHEMA_SOURCES=(native ppa apt github gitlab external pypi git)
declare -gra SCHEMA_STRATEGIES=(package deb archive binary pipx git script)

declare -gra __SCHEMA_COMMON_KEYS=(
    NAME DESCRIPTION CATEGORY TAG VENDOR HOMEPAGE ALIAS CLI SOURCE STRATEGY UPDATE PURGE_PATH
)
declare -gra __SCHEMA_COMMON_REQUIRED=(NAME DESCRIPTION CATEGORY SOURCE STRATEGY)
declare -gra __SCHEMA_COMMON_REPEATABLE=(TAG ALIAS PURGE_PATH)

# Space-separated key lists per source.
declare -grA __SCHEMA_SOURCE_KEYS=(
    [native]="PACKAGE"
    [ppa]="PPA PACKAGE"
    [apt]="REPO_KEY_URL REPO_URL REPO_SUITE REPO_COMPONENT PACKAGE"
    [github]="REPOSITORY ASSET SHA256_ASSET ASSET_EXTRA"
    [gitlab]="REPOSITORY ASSET SHA256_ASSET"
    [external]="RESOLVER PRODUCT_CODE RELEASE_TYPE PRODUCT"
    [pypi]=""
    [git]="REPOSITORY_URL BRANCH SHALLOW"
)
declare -grA __SCHEMA_SOURCE_REQUIRED=(
    [native]="PACKAGE"
    [ppa]="PPA PACKAGE"
    [apt]="REPO_KEY_URL REPO_URL REPO_SUITE REPO_COMPONENT PACKAGE"
    [github]="REPOSITORY ASSET"
    [gitlab]="REPOSITORY ASSET"
    [external]=""
    [pypi]=""
    [git]="REPOSITORY_URL"
)
declare -grA __SCHEMA_SOURCE_REPEATABLE=(
    [native]="PACKAGE"
    [ppa]="PACKAGE"
    [apt]="PACKAGE"
    [github]="ASSET_EXTRA"
    [gitlab]=""
    [external]=""
    [pypi]=""
    [git]=""
)

# Space-separated key lists per strategy; "*" in the sources list means any source.
declare -grA __SCHEMA_STRATEGY_SOURCES=(
    [package]="native ppa apt"
    [deb]="github gitlab external"
    [archive]="github gitlab external"
    [binary]="github gitlab external"
    [pipx]="pypi github"
    [git]="git"
    [script]="*"
)
declare -grA __SCHEMA_STRATEGY_KEYS=(
    [package]=""
    [deb]="DEB_PACKAGE"
    [archive]="ARCHIVE_ROOT BIN DESKTOP_EXEC DESKTOP_ICON DESKTOP_CATEGORIES DESKTOP_WM_CLASS KEEP_PATH"
    [binary]="BIN_NAME"
    [pipx]="PIPX_PACKAGE PIPX_INJECT PIPX_PYTHON"
    [git]=""
    [script]=""
)
declare -grA __SCHEMA_STRATEGY_REQUIRED=(
    [package]=""
    [deb]="DEB_PACKAGE"
    [archive]=""
    [binary]="BIN_NAME"
    [pipx]="PIPX_PACKAGE"
    [git]=""
    [script]=""
)
declare -grA __SCHEMA_STRATEGY_REPEATABLE=(
    [package]=""
    [deb]=""
    [archive]="BIN KEEP_PATH"
    [binary]=""
    [pipx]="PIPX_INJECT"
    [git]=""
    [script]=""
)

# Result of the last schema_keys call: the keys one module may use, may repeat and must set, in display order
# (common keys, then source keys, then strategy keys).
declare -ga SCHEMA_ALLOWED=()
declare -ga SCHEMA_REPEATABLE=()
declare -ga SCHEMA_REQUIRED=()

# Cache of schema_all_keys, filled on its first call; the schema is constant.
declare -ga __SCHEMA_ALL_KEYS=()
declare -ga __SCHEMA_ALL_REPEATABLE=()

##
# schema_has_source <source>
#
# Returns:
#   1 when the value is not a known SOURCE.
#
schema_has_source() {
    local schema_source="$1"

    [[ -n "$schema_source" && -n "${__SCHEMA_SOURCE_KEYS[$schema_source]+set}" ]]
}

##
# schema_has_strategy <strategy>
#
# Returns:
#   1 when the value is not a known STRATEGY.
#
schema_has_strategy() {
    local schema_strategy="$1"

    [[ -n "$schema_strategy" && -n "${__SCHEMA_STRATEGY_KEYS[$schema_strategy]+set}" ]]
}

##
# schema_keys <source> <strategy>
#
# Fills the schema of one module. Nothing is logged; the caller reports the problem.
#
# Parameters:
#   source      SOURCE value.
#   strategy    STRATEGY value.
#
# Results (library-owned; callers read them and must not modify them):
#   SCHEMA_ALLOWED       Keys the module may use, in display order.
#   SCHEMA_REPEATABLE    Allowed keys that may repeat.
#   SCHEMA_REQUIRED      Keys the module must set.
#
# Returns:
#   1 when the source, the strategy or their pair is invalid; the arrays are then empty.
#
schema_keys() {
    local schema_source="$1"
    local schema_strategy="$2"
    local -a schema_words

    SCHEMA_ALLOWED=()
    SCHEMA_REPEATABLE=()
    SCHEMA_REQUIRED=()

    if ! schema_has_source "$schema_source" || ! schema_has_strategy "$schema_strategy"; then
        return 1
    fi

    read -r -a schema_words <<< "${__SCHEMA_STRATEGY_SOURCES[$schema_strategy]}"

    if [[ "${schema_words[0]}" != "*" ]] && ! __schema_contains "$schema_source" "${schema_words[@]}"; then
        return 1
    fi

    SCHEMA_ALLOWED=("${__SCHEMA_COMMON_KEYS[@]}")
    SCHEMA_REPEATABLE=("${__SCHEMA_COMMON_REPEATABLE[@]}")
    SCHEMA_REQUIRED=("${__SCHEMA_COMMON_REQUIRED[@]}")

    read -r -a schema_words <<< "${__SCHEMA_SOURCE_KEYS[$schema_source]} ${__SCHEMA_STRATEGY_KEYS[$schema_strategy]}"
    SCHEMA_ALLOWED+=("${schema_words[@]}")

    read -r -a schema_words <<< \
        "${__SCHEMA_SOURCE_REPEATABLE[$schema_source]} ${__SCHEMA_STRATEGY_REPEATABLE[$schema_strategy]}"
    SCHEMA_REPEATABLE+=("${schema_words[@]}")

    read -r -a schema_words <<< \
        "${__SCHEMA_SOURCE_REQUIRED[$schema_source]} ${__SCHEMA_STRATEGY_REQUIRED[$schema_strategy]}"
    SCHEMA_REQUIRED+=("${schema_words[@]}")
}

##
# schema_all_keys <keys_name> <repeatable_name>
#
# Lists every key the schema knows, and every key that repeats in some source or strategy, each once, in display
# order. Used for the first read of a module, before its SOURCE and STRATEGY are known. The lists are built once and
# cached, because every module asks for them; the caller gets copies.
#
# Parameters:
#   keys_name          Indexed array to fill with every key.
#   repeatable_name    Indexed array to fill with every repeatable key.
#
# shellcheck disable=SC2034 # schema_all_ref and schema_repeat_ref fill the caller's arrays
schema_all_keys() {
    local -n schema_all_ref="$1"
    local -n schema_repeat_ref="$2"

    if (( ${#__SCHEMA_ALL_KEYS[@]} == 0 )); then
        __schema_build_all_keys
    fi

    schema_all_ref=("${__SCHEMA_ALL_KEYS[@]}")
    schema_repeat_ref=("${__SCHEMA_ALL_REPEATABLE[@]}")
}

# Fills the schema_all_keys cache.
# shellcheck disable=SC2034 # schema_seen is used only through __schema_add_once's nameref
__schema_build_all_keys() {
    local -a schema_words
    local -A schema_seen=()
    local schema_name
    local schema_key

    for schema_key in "${__SCHEMA_COMMON_KEYS[@]}"; do
        __schema_add_once __SCHEMA_ALL_KEYS schema_seen "$schema_key"
    done

    for schema_name in "${SCHEMA_SOURCES[@]}"; do
        read -r -a schema_words <<< "${__SCHEMA_SOURCE_KEYS[$schema_name]}"

        for schema_key in "${schema_words[@]}"; do
            __schema_add_once __SCHEMA_ALL_KEYS schema_seen "$schema_key"
        done
    done

    for schema_name in "${SCHEMA_STRATEGIES[@]}"; do
        read -r -a schema_words <<< "${__SCHEMA_STRATEGY_KEYS[$schema_name]}"

        for schema_key in "${schema_words[@]}"; do
            __schema_add_once __SCHEMA_ALL_KEYS schema_seen "$schema_key"
        done
    done

    schema_seen=()

    read -r -a schema_words <<< \
        "${__SCHEMA_COMMON_REPEATABLE[*]} ${__SCHEMA_SOURCE_REPEATABLE[*]} ${__SCHEMA_STRATEGY_REPEATABLE[*]}"

    for schema_key in "${schema_words[@]}"; do
        __schema_add_once __SCHEMA_ALL_REPEATABLE schema_seen "$schema_key"
    done
}

# Returns 0 when the first argument equals one of the others.
__schema_contains() {
    local schema_needle="$1"
    shift

    local schema_item

    for schema_item in "$@"; do
        if [[ "$schema_item" == "$schema_needle" ]]; then
            return 0
        fi
    done

    return 1
}

# Appends a key to the array named by $1 unless the set named by $2 already holds it.
# shellcheck disable=SC2034 # the namerefs fill the caller's arrays
__schema_add_once() {
    local -n schema_list_ref="$1"
    local -n schema_set_ref="$2"
    local schema_new="$3"

    if [[ -z "${schema_set_ref[$schema_new]+set}" ]]; then
        schema_set_ref["$schema_new"]=1
        schema_list_ref+=("$schema_new")
    fi
}
