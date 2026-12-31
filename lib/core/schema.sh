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
    NAME DESCRIPTION CATEGORY TAG VENDOR HOMEPAGE ALIAS CLI SOURCE STRATEGY PURGE_PATH
)
declare -gra __SCHEMA_COMMON_REQUIRED=(NAME DESCRIPTION CATEGORY SOURCE STRATEGY)
declare -gra __SCHEMA_COMMON_REPEATABLE=(TAG ALIAS PURGE_PATH)

# Space-separated key lists per source.
declare -grA __SCHEMA_SOURCE_KEYS=(
    [native]="PACKAGE"
    [ppa]="PPA PACKAGE"
    [apt]="REPO_KEY_URL REPO_URL REPO_SUITE REPO_COMPONENT PACKAGE"
    [github]="REPOSITORY ASSET ASSET_ARM64 SHA256_ASSET SHA256_ASSET_ARM64 ASSET_EXTRA"
    [gitlab]="REPOSITORY ASSET ASSET_ARM64 SHA256_ASSET SHA256_ASSET_ARM64"
    [external]="RESOLVER PRODUCT"
    [pypi]=""
    [git]="REPOSITORY_URL BRANCH SHALLOW"
)
declare -grA __SCHEMA_SOURCE_REQUIRED=(
    [native]="PACKAGE"
    [ppa]="PPA PACKAGE"
    [apt]="REPO_KEY_URL REPO_URL REPO_SUITE PACKAGE"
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
    [archive]="ARCHIVE_ROOT BIN DESKTOP_EXEC DESKTOP_ARG DESKTOP_ICON DESKTOP_CATEGORIES DESKTOP_WM_CLASS KEEP_PATH UPGRADE_WHILE_RUNNING"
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
    [archive]="BIN DESKTOP_ARG KEEP_PATH"
    [binary]=""
    [pipx]="PIPX_INJECT"
    [git]=""
    [script]=""
)

# Keys of a source that a strategy cannot use. The only download of a binary is the program itself (D131).
declare -grA __SCHEMA_STRATEGY_REFUSED=(
    [binary]="ASSET_EXTRA"
)

# Valid RESOLVER values of SOURCE=external, in display order.
declare -gra __SCHEMA_RESOLVERS=(jetbrains hashicorp)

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
    local source="$1"

    [[ -n "$source" && -n "${__SCHEMA_SOURCE_KEYS[$source]+set}" ]]
}

##
# schema_has_strategy <strategy>
#
# Returns:
#   1 when the value is not a known STRATEGY.
#
schema_has_strategy() {
    local strategy="$1"

    [[ -n "$strategy" && -n "${__SCHEMA_STRATEGY_KEYS[$strategy]+set}" ]]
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
    local source="$1"
    local strategy="$2"
    local -a words
    local key

    SCHEMA_ALLOWED=()
    SCHEMA_REPEATABLE=()
    SCHEMA_REQUIRED=()

    if ! schema_has_source "$source" || ! schema_has_strategy "$strategy"; then
        return 1
    fi

    read -r -a words <<< "${__SCHEMA_STRATEGY_SOURCES[$strategy]}"

    if [[ "${words[0]}" != "*" ]] && ! __schema_contains "$source" "${words[@]}"; then
        return 1
    fi

    SCHEMA_ALLOWED=("${__SCHEMA_COMMON_KEYS[@]}")
    SCHEMA_REPEATABLE=("${__SCHEMA_COMMON_REPEATABLE[@]}")
    SCHEMA_REQUIRED=("${__SCHEMA_COMMON_REQUIRED[@]}")

    read -r -a words <<< "${__SCHEMA_SOURCE_KEYS[$source]} ${__SCHEMA_STRATEGY_KEYS[$strategy]}"
    SCHEMA_ALLOWED+=("${words[@]}")

    read -r -a words <<< \
        "${__SCHEMA_SOURCE_REPEATABLE[$source]} ${__SCHEMA_STRATEGY_REPEATABLE[$strategy]}"
    SCHEMA_REPEATABLE+=("${words[@]}")

    read -r -a words <<< \
        "${__SCHEMA_SOURCE_REQUIRED[$source]} ${__SCHEMA_STRATEGY_REQUIRED[$strategy]}"
    SCHEMA_REQUIRED+=("${words[@]}")

    read -r -a words <<< "${__SCHEMA_STRATEGY_REFUSED[$strategy]:-}"

    for key in "${words[@]}"; do
        __schema_drop SCHEMA_ALLOWED "$key"
        __schema_drop SCHEMA_REPEATABLE "$key"
    done
}

##
# schema_bin_name_problem <name>
#
# Checks BIN_NAME, which becomes a file in the install folder and a link in the bin folder: a path would put them
# somewhere else.
#
# Parameters:
#   name    BIN_NAME value, with the placeholders replaced.
#
# Output:
#   Prints the problem, or nothing when the name is valid.
#
schema_bin_name_problem() {
    local LC_ALL=C

    if [[ ! "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]]; then
        printf 'must be a file name (letters, digits, ".", "_", "+" and "-", starting with a letter or digit)'
    fi
}

##
# schema_component_problem <suite> <component>
#
# Checks REPO_COMPONENT against REPO_SUITE. APT refuses a flat repository, whose suite ends in "/", with a component,
# and any other suite without one; either makes it refuse every other source too.
#
# Parameters:
#   suite        REPO_SUITE value.
#   component    REPO_COMPONENT value, or empty.
#
# Output:
#   Prints the problem, or nothing when the two fit.
#
schema_component_problem() {
    local suite="$1"
    local component="$2"

    if [[ "$suite" == */ && -n "$component" ]]; then
        printf 'REPO_COMPONENT is not valid with a REPO_SUITE that ends in /'
    elif [[ "$suite" != */ && -z "$component" ]]; then
        printf 'missing required key REPO_COMPONENT (only a REPO_SUITE that ends in / has none)'
    fi
}

##
# schema_resolver_problem <resolver> <product>
#
# Checks that RESOLVER is known, and that it and PRODUCT are set together.
#
# Parameters:
#   resolver    RESOLVER value, or empty.
#   product     PRODUCT value, or empty.
#
# Output:
#   Prints the problem, or nothing when the two fit.
#
schema_resolver_problem() {
    local resolver="$1"
    local product="$2"

    if [[ -z "$resolver" ]]; then
        if [[ -n "$product" ]]; then
            printf 'key PRODUCT is only valid with a RESOLVER'
        fi
    elif ! __schema_contains "$resolver" "${__SCHEMA_RESOLVERS[@]}"; then
        printf 'unknown RESOLVER %s (valid: %s, %s)' "$resolver" "${__SCHEMA_RESOLVERS[@]}"
    elif [[ -z "$product" ]]; then
        printf 'missing required key PRODUCT (every RESOLVER needs it)'
    fi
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
# shellcheck disable=SC2034 # all_ref and repeat_ref fill the caller's arrays
schema_all_keys() {
    local -n all_ref="$1"
    local -n repeat_ref="$2"

    if (( ${#__SCHEMA_ALL_KEYS[@]} == 0 )); then
        __schema_build_all_keys
    fi

    all_ref=("${__SCHEMA_ALL_KEYS[@]}")
    repeat_ref=("${__SCHEMA_ALL_REPEATABLE[@]}")
}

# Fills the schema_all_keys cache.
# shellcheck disable=SC2034 # seen is used only through __schema_add_once's nameref
__schema_build_all_keys() {
    local -a words
    local -A seen=()
    local name
    local key

    for key in "${__SCHEMA_COMMON_KEYS[@]}"; do
        __schema_add_once __SCHEMA_ALL_KEYS seen "$key"
    done

    for name in "${SCHEMA_SOURCES[@]}"; do
        read -r -a words <<< "${__SCHEMA_SOURCE_KEYS[$name]}"

        for key in "${words[@]}"; do
            __schema_add_once __SCHEMA_ALL_KEYS seen "$key"
        done
    done

    for name in "${SCHEMA_STRATEGIES[@]}"; do
        read -r -a words <<< "${__SCHEMA_STRATEGY_KEYS[$name]}"

        for key in "${words[@]}"; do
            __schema_add_once __SCHEMA_ALL_KEYS seen "$key"
        done
    done

    seen=()

    read -r -a words <<< \
        "${__SCHEMA_COMMON_REPEATABLE[*]} ${__SCHEMA_SOURCE_REPEATABLE[*]} ${__SCHEMA_STRATEGY_REPEATABLE[*]}"

    for key in "${words[@]}"; do
        __schema_add_once __SCHEMA_ALL_REPEATABLE seen "$key"
    done
}

# Returns 0 when the first argument equals one of the others.
__schema_contains() {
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

# Removes a key from the array named by $1.
# shellcheck disable=SC2178 # list_ref is a nameref
__schema_drop() {
    local -n list_ref="$1"

    local _index

    for _index in "${!list_ref[@]}"; do
        if [[ "${list_ref[_index]}" == "$2" ]]; then
            unset 'list_ref[_index]'
        fi
    done

    list_ref=("${list_ref[@]}")
}

# Appends a key to the array named by $1 unless the set named by $2 already holds it.
# shellcheck disable=SC2034,SC2178 # the namerefs fill the caller's arrays
__schema_add_once() {
    local -n list_ref="$1"
    local -n set_ref="$2"
    local _new="$3"

    if [[ -z "${set_ref[$_new]+set}" ]]; then
        set_ref["$_new"]=1
        list_ref+=("$_new")
    fi
}
