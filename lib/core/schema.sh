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
declare -gra SCHEMA_STRATEGIES=(package deb archive binary venv git)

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
    [git]="REPOSITORY_URL RELEASE_TAG BRANCH"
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

# Keys of every strategy with an install folder: its commands and its menu entry (D149).
readonly __SCHEMA_ENTRY_KEYS="BIN DESKTOP_EXEC DESKTOP_ARG DESKTOP_ICON DESKTOP_CATEGORIES DESKTOP_WM_CLASS DESKTOP_TERMINAL"
readonly __SCHEMA_ENTRY_REPEATABLE="BIN DESKTOP_ARG"

# Space-separated lists per strategy: its valid sources, and its keys.
declare -grA __SCHEMA_STRATEGY_SOURCES=(
    [package]="native ppa apt"
    [deb]="github gitlab external"
    [archive]="github gitlab external"
    [binary]="github gitlab external"
    [venv]="pypi git"
    [git]="git"
)
declare -grA __SCHEMA_STRATEGY_KEYS=(
    [package]=""
    [deb]="DEB_PACKAGE"
    [archive]="ARCHIVE_ROOT $__SCHEMA_ENTRY_KEYS KEEP_PATH UPGRADE_WHILE_RUNNING"
    [binary]="$__SCHEMA_ENTRY_KEYS"
    [venv]="PIP_PACKAGE $__SCHEMA_ENTRY_KEYS REQUIRES_PACKAGE"
    [git]="SHALLOW $__SCHEMA_ENTRY_KEYS"
)
declare -grA __SCHEMA_STRATEGY_REQUIRED=(
    [package]=""
    [deb]="DEB_PACKAGE"
    [archive]=""
    [binary]="BIN"
    [venv]="PIP_PACKAGE BIN"
    [git]=""
)
declare -grA __SCHEMA_STRATEGY_REPEATABLE=(
    [package]=""
    [deb]=""
    [archive]="$__SCHEMA_ENTRY_REPEATABLE KEEP_PATH"
    [binary]="$__SCHEMA_ENTRY_REPEATABLE"
    [venv]="PIP_PACKAGE $__SCHEMA_ENTRY_REPEATABLE REQUIRES_PACKAGE"
    [git]="$__SCHEMA_ENTRY_REPEATABLE"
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

    SCHEMA_ALLOWED=()
    SCHEMA_REPEATABLE=()
    SCHEMA_REQUIRED=()

    if ! schema_has_source "$source" || ! schema_has_strategy "$strategy"; then
        return 1
    fi

    read -r -a words <<< "${__SCHEMA_STRATEGY_SOURCES[$strategy]}"

    if ! __schema_contains "$source" "${words[@]}"; then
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
}

##
# schema_bin_program <bin>
#
# Finds the program of STRATEGY=binary: the path in the first BIN names the downloaded file (D155).
#
# Parameters:
#   bin    BIN values, newline-joined.
#
# Output:
#   Prints the path, without the link name.
#
schema_bin_program() {
    local first="${1%%$'\n'*}"

    printf '%s\n' "${first%%:*}"
}

##
# schema_bin_program_problem <name>
#
# Checks the name of the program of STRATEGY=binary: a path would put the downloaded file somewhere else.
#
# Parameters:
#   name    What schema_bin_program found, with the placeholders replaced.
#
# Output:
#   Prints the problem, or nothing when the name is valid.
#
schema_bin_program_problem() {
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
# schema_git_problem <url> <release_tag> <branch>
#
# Checks the keys of SOURCE=git. None can have the answer to a question: the latest version is looked up without them.
#
# Parameters:
#   url            REPOSITORY_URL value.
#   release_tag    RELEASE_TAG value, or empty.
#   branch         BRANCH value, or empty.
#
# Output:
#   Prints the first problem, or nothing when the values are valid.
#
schema_git_problem() {
    local url="$1"
    local release_tag="$2"
    local branch="$3"

    local LC_ALL=C
    local url_pattern='^https://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~+%-]+)+/?$'
    local tag_pattern='^[A-Za-z0-9._+/-]*[{]VERSION[}][A-Za-z0-9._+/-]*$'
    local branch_pattern='^[A-Za-z0-9._+/-]+$'

    if [[ ! "$url" =~ $url_pattern ]]; then
        printf 'REPOSITORY_URL must be an address such as https://<host>/<path>'
    elif [[ -n "$release_tag" && -n "$branch" ]]; then
        printf 'RELEASE_TAG and BRANCH cannot be set together'
    elif [[ -n "$release_tag" ]] && [[ ! "$release_tag" =~ $tag_pattern || "$release_tag" == -* ]]; then
        printf 'RELEASE_TAG must have {VERSION} once, such as v{VERSION} (else letters, digits, ".", "_", "+", "/" and "-")'
    elif [[ -n "$branch" ]] && [[ ! "$branch" =~ $branch_pattern || "$branch" == -* ]]; then
        printf 'BRANCH must be the name of a branch (letters, digits, ".", "_", "+", "/" and "-")'
    fi
}

##
# schema_pip_problem <package>
#
# Checks one PIP_PACKAGE of STRATEGY=venv. A version, a URL or an option of pip is not a package name.
#
# Parameters:
#   package    PIP_PACKAGE value.
#
# Output:
#   Prints the problem, or nothing when the value is valid.
#
schema_pip_problem() {
    local LC_ALL=C
    local name='[A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?'

    if [[ ! "$1" =~ ^$name(\[$name(,$name)*\])?$ ]]; then
        printf 'must be a name, with extras in brackets when needed, such as black or black[jupyter]'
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
