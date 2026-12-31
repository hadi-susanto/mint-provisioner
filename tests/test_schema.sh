#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __COMMON="NAME DESCRIPTION CATEGORY TAG VENDOR HOMEPAGE ALIAS CLI SOURCE STRATEGY PURGE_PATH"
readonly __COMMON_REPEATABLE="TAG ALIAS PURGE_PATH"
readonly __COMMON_REQUIRED="NAME DESCRIPTION CATEGORY SOURCE STRATEGY"

# Checks the three schema arrays of one source and strategy pair; each expected list excludes the common keys.
__assert_schema() {
    local source="$1"
    local strategy="$2"
    local allowed="$3"
    local repeatable="$4"
    local required="$5"

    schema_keys "$source" "$strategy"

    assert_eq "$(__join "$__COMMON" "$allowed")" "${SCHEMA_ALLOWED[*]}" "$source/$strategy allowed"
    assert_eq "$(__join "$__COMMON_REPEATABLE" "$repeatable")" "${SCHEMA_REPEATABLE[*]}" "$source/$strategy repeatable"
    assert_eq "$(__join "$__COMMON_REQUIRED" "$required")" "${SCHEMA_REQUIRED[*]}" "$source/$strategy required"
}

__join() {
    if [[ -n "$2" ]]; then
        printf '%s %s' "$1" "$2"
    else
        printf '%s' "$1"
    fi
}

test_package_strategy_with_apt_sources() {
    use_lib core/schema.sh

    __assert_schema native package "PACKAGE" "PACKAGE" "PACKAGE"
    __assert_schema ppa package "PPA PACKAGE" "PACKAGE" "PPA PACKAGE"
    __assert_schema apt package "REPO_KEY_URL REPO_URL REPO_SUITE REPO_COMPONENT PACKAGE" "PACKAGE" \
        "REPO_KEY_URL REPO_URL REPO_SUITE PACKAGE"
}

test_download_strategies() {
    use_lib core/schema.sh

    __assert_schema github deb "REPOSITORY ASSET ASSET_ARM64 SHA256_ASSET SHA256_ASSET_ARM64 ASSET_EXTRA DEB_PACKAGE" "ASSET_EXTRA" \
        "REPOSITORY ASSET DEB_PACKAGE"
    __assert_schema gitlab binary "REPOSITORY ASSET ASSET_ARM64 SHA256_ASSET SHA256_ASSET_ARM64 BIN_NAME" "" \
        "REPOSITORY ASSET BIN_NAME"
    # Without ASSET_EXTRA, because the program is the only download (D131).
    __assert_schema github binary "REPOSITORY ASSET ASSET_ARM64 SHA256_ASSET SHA256_ASSET_ARM64 BIN_NAME" "" \
        "REPOSITORY ASSET BIN_NAME"
    __assert_schema external archive \
        "RESOLVER PRODUCT ARCHIVE_ROOT BIN DESKTOP_EXEC DESKTOP_ARG DESKTOP_ICON DESKTOP_CATEGORIES DESKTOP_WM_CLASS KEEP_PATH UPGRADE_WHILE_RUNNING" \
        "BIN DESKTOP_ARG KEEP_PATH" ""
}

test_pipx_requires_pipx_package_with_either_source() {
    use_lib core/schema.sh

    __assert_schema pypi pipx "PIPX_PACKAGE PIPX_INJECT PIPX_PYTHON" "PIPX_INJECT" "PIPX_PACKAGE"
    __assert_schema github pipx \
        "REPOSITORY ASSET ASSET_ARM64 SHA256_ASSET SHA256_ASSET_ARM64 ASSET_EXTRA PIPX_PACKAGE PIPX_INJECT PIPX_PYTHON" \
        "ASSET_EXTRA PIPX_INJECT" "REPOSITORY ASSET PIPX_PACKAGE"
}

test_git_and_script_strategies() {
    use_lib core/schema.sh

    __assert_schema git git "REPOSITORY_URL BRANCH SHALLOW" "" "REPOSITORY_URL"
    __assert_schema git script "REPOSITORY_URL BRANCH SHALLOW" "" "REPOSITORY_URL"
    __assert_schema pypi script "" "" ""
}

test_every_listed_pair_is_valid_and_others_are_not() {
    use_lib core/schema.sh
    local source
    local strategy
    local -A valid=(
        [package]="native ppa apt"
        [deb]="github gitlab external"
        [archive]="github gitlab external"
        [binary]="github gitlab external"
        [pipx]="pypi github"
        [git]="git"
        [script]="native ppa apt github gitlab external pypi git"
    )

    for strategy in "${SCHEMA_STRATEGIES[@]}"; do
        for source in "${SCHEMA_SOURCES[@]}"; do
            if [[ " ${valid[$strategy]} " == *" $source "* ]]; then
                schema_keys "$source" "$strategy"
                continue
            fi

            run_cmd schema_keys "$source" "$strategy"
            assert_status 1
            assert_eq 0 "${#SCHEMA_ALLOWED[@]}" "$source/$strategy left keys"
        done
    done
}

# Prints the given words one per line, sorted.
__sorted() {
    printf '%s\n' "$@" | LC_ALL=C sort
}

# A value in only the list or only a table would be half supported: accepted but its keys unknown, or unbound.
test_component_must_fit_the_suite() {
    use_lib core/schema.sh

    assert_eq "" "$(schema_component_problem stable main)"
    assert_eq "" "$(schema_component_problem noble "non-free contrib")"
    assert_eq "" "$(schema_component_problem / "")"
    assert_eq "" "$(schema_component_problem sub/ "")"
    assert_contains "$(schema_component_problem / main)" "REPO_COMPONENT is not valid"
    assert_contains "$(schema_component_problem stable "")" "missing required key REPO_COMPONENT"
}

test_every_table_lists_exactly_the_sources_and_strategies() {
    use_lib core/schema.sh
    local table

    for table in __SCHEMA_SOURCE_KEYS __SCHEMA_SOURCE_REQUIRED __SCHEMA_SOURCE_REPEATABLE; do
        local -n table_ref="$table"

        assert_eq "$(__sorted "${SCHEMA_SOURCES[@]}")" "$(__sorted "${!table_ref[@]}")" "$table"
        unset -n table_ref
    done

    for table in __SCHEMA_STRATEGY_SOURCES __SCHEMA_STRATEGY_KEYS __SCHEMA_STRATEGY_REQUIRED \
        __SCHEMA_STRATEGY_REPEATABLE; do
        local -n table_ref="$table"

        assert_eq "$(__sorted "${SCHEMA_STRATEGIES[@]}")" "$(__sorted "${!table_ref[@]}")" "$table"
        unset -n table_ref
    done
}

test_all_keys_cache_is_not_changed_through_the_result() {
    use_lib core/schema.sh
    local -a keys
    local -a repeatable
    local first

    schema_all_keys keys repeatable
    first="${keys[*]}|${repeatable[*]}"
    keys+=(EXTRA)
    repeatable=()

    schema_all_keys keys repeatable

    assert_eq "$first" "${keys[*]}|${repeatable[*]}"
}

# module_load relies on this: a key that repeats anywhere repeats wherever it is allowed.
test_repeatable_keys_repeat_wherever_allowed() {
    use_lib core/schema.sh
    local -a keys
    local -a repeatable
    local -A repeats_somewhere=()
    local -A repeats_here
    local source
    local strategy
    local key

    schema_all_keys keys repeatable

    for key in "${repeatable[@]}"; do
        repeats_somewhere[$key]=1
    done

    for strategy in "${SCHEMA_STRATEGIES[@]}"; do
        for source in "${SCHEMA_SOURCES[@]}"; do
            schema_keys "$source" "$strategy" || continue
            repeats_here=()

            for key in "${SCHEMA_REPEATABLE[@]}"; do
                repeats_here[$key]=1
            done

            for key in "${SCHEMA_ALLOWED[@]}"; do
                if [[ -n "${repeats_somewhere[$key]:-}" ]]; then
                    assert_eq 1 "${repeats_here[$key]:-0}" "$key not repeatable with $source/$strategy"
                fi
            done
        done
    done
}

test_unknown_values_are_rejected() {
    use_lib core/schema.sh
    local value

    for value in "" deb NATIVE "native " "*"; do
        run_cmd schema_has_source "$value"
        assert_status 1
    done

    for value in "" native PACKAGE "*"; do
        run_cmd schema_has_strategy "$value"
        assert_status 1
    done

    run_cmd schema_keys native nope
    assert_status 1
}

test_schema_keys_resets_between_calls() {
    use_lib core/schema.sh

    schema_keys github archive
    run_cmd schema_keys native deb

    assert_status 1
    assert_eq 0 "$(( ${#SCHEMA_ALLOWED[@]} + ${#SCHEMA_REPEATABLE[@]} + ${#SCHEMA_REQUIRED[@]} ))"
}

test_all_keys_lists_each_key_once_in_order() {
    use_lib core/schema.sh
    local -a keys
    local -a repeatable

    schema_all_keys keys repeatable

    assert_eq "$__COMMON PACKAGE PPA REPO_KEY_URL REPO_URL REPO_SUITE REPO_COMPONENT REPOSITORY ASSET ASSET_ARM64 SHA256_ASSET SHA256_ASSET_ARM64 ASSET_EXTRA RESOLVER PRODUCT REPOSITORY_URL BRANCH SHALLOW DEB_PACKAGE ARCHIVE_ROOT BIN DESKTOP_EXEC DESKTOP_ARG DESKTOP_ICON DESKTOP_CATEGORIES DESKTOP_WM_CLASS KEEP_PATH UPGRADE_WHILE_RUNNING BIN_NAME PIPX_PACKAGE PIPX_INJECT PIPX_PYTHON" "${keys[*]}"
    assert_eq "TAG ALIAS PURGE_PATH ASSET_EXTRA PACKAGE PIPX_INJECT BIN DESKTOP_ARG KEEP_PATH" "${repeatable[*]}"
}

# Prints the key rows of one table in docs/schema.md as "KEY|required|repeatable" lines, sorted. The table is the one
# under "## <section>" (common keys) or under "### `<name>`" inside it (a source or strategy).
__doc_keys() {
    local section="$1"
    local name="${2:-}"
    local line
    local h2=""
    local h3=""
    local -a rows=()

    while IFS= read -r line; do
        if [[ "$line" == "## "* ]]; then
            h2="${line#\#\# }"
            h3=""
            continue
        fi

        if [[ "$line" == "### "* ]]; then
            h3="${line#\#\#\# }"
            continue
        fi

        if [[ "$h2" != "$section" || "$h3" != "${name:+\`$name\`}" ]]; then
            continue
        fi

        if [[ "$line" =~ ^\|\ \`([A-Z0-9_]+)\`\ \|\ *(yes)?\ *\|\ *(yes)?\ *\| ]]; then
            rows+=("${BASH_REMATCH[1]}|${BASH_REMATCH[2]}|${BASH_REMATCH[3]}")
        fi
    done < "$HARNESS_REPO_DIR/docs/schema.md"

    if (( ${#rows[@]} > 0 )); then
        printf '%s\n' "${rows[@]}" | LC_ALL=C sort
    fi
}

# Prints the schema's keys as "KEY|required|repeatable" lines, sorted, for the current SCHEMA_* arrays minus the keys
# of a baseline: the keys a source or strategy adds.
__schema_rows() {
    local -n base_allowed_ref="$1"
    local -A base=()
    local -A required=()
    local -A repeatable=()
    local -a rows=()
    local key

    for key in "${base_allowed_ref[@]}"; do
        base[$key]=1
    done

    for key in "${SCHEMA_REQUIRED[@]}"; do
        required[$key]=yes
    done

    for key in "${SCHEMA_REPEATABLE[@]}"; do
        repeatable[$key]=yes
    done

    for key in "${SCHEMA_ALLOWED[@]}"; do
        if [[ -z "${base[$key]:-}" ]]; then
            rows+=("$key|${required[$key]:-}|${repeatable[$key]:-}")
        fi
    done

    if (( ${#rows[@]} > 0 )); then
        printf '%s\n' "${rows[@]}" | LC_ALL=C sort
    fi
}

# Prints the "### `name`" headings under one "## <section>" of docs/schema.md, in order.
__doc_names() {
    local section="$1"
    local line
    local h2=""

    while IFS= read -r line; do
        if [[ "$line" == "## "* ]]; then
            h2="${line#\#\# }"
        elif [[ "$h2" == "$section" && "$line" =~ ^\#\#\#\ \`([a-z0-9-]+)\`$ ]]; then
            printf '%s\n' "${BASH_REMATCH[1]}"
        fi
    done < "$HARNESS_REPO_DIR/docs/schema.md"
}

# Prints the "Valid sources:" line of one strategy section of docs/schema.md.
__doc_valid_sources() {
    local strategy="$1"
    local line
    local h3=""

    while IFS= read -r line; do
        if [[ "$line" == "### "* ]]; then
            h3="${line#\#\#\# }"
        elif [[ "$h3" == "\`$strategy\`" && "$line" =~ Valid\ sources:\ ([^.]+)\. ]]; then
            printf '%s' "${BASH_REMATCH[1]//\`/}"

            return 0
        fi
    done < "$HARNESS_REPO_DIR/docs/schema.md"
}

test_docs_list_every_source_and_strategy_in_order() {
    use_lib core/schema.sh

    assert_eq "${SCHEMA_SOURCES[*]}" "$(__doc_names Sources | tr '\n' ' ' | sed 's/ $//')"
    assert_eq "${SCHEMA_STRATEGIES[*]}" "$(__doc_names Strategies | tr '\n' ' ' | sed 's/ $//')"
}

# shellcheck disable=SC2034 # the baselines are read through __schema_rows' nameref
test_docs_match_the_schema_keys() {
    use_lib core/schema.sh
    local -a none=()
    local -a common
    local -a source_base
    local -a pair_sources
    local source
    local strategy
    local base_source

    # pypi has no keys and script none, so pypi/script holds exactly the common keys.
    schema_keys pypi script
    common=("${SCHEMA_ALLOWED[@]}")
    assert_eq "$(__schema_rows none)" "$(__doc_keys "Common keys")" "common keys differ from docs/schema.md"

    for source in "${SCHEMA_SOURCES[@]}"; do
        schema_keys "$source" script
        assert_eq "$(__schema_rows common)" "$(__doc_keys Sources "$source")" "source $source differs from docs/schema.md"
    done

    for strategy in "${SCHEMA_STRATEGIES[@]}"; do
        pair_sources=()

        for source in "${SCHEMA_SOURCES[@]}"; do
            if schema_keys "$source" "$strategy"; then
                pair_sources+=("$source")
            fi
        done

        if [[ "$strategy" == "script" ]]; then
            assert_eq "any" "$(__doc_valid_sources script)" "valid sources of script"
        else
            # Compared as sets: the doc may name the main source first.
            assert_eq "$(printf '%s\n' "${pair_sources[@]}" | LC_ALL=C sort)" \
                "$(__doc_valid_sources "$strategy" | sed 's/, /\n/g' | LC_ALL=C sort)" \
                "valid sources of $strategy differ from docs/schema.md"
        fi

        base_source="${pair_sources[0]}"
        schema_keys "$base_source" script
        source_base=("${SCHEMA_ALLOWED[@]}")
        schema_keys "$base_source" "$strategy"
        assert_eq "$(__schema_rows source_base)" "$(__doc_keys Strategies "$strategy")" \
            "strategy $strategy differs from docs/schema.md"
    done
}

test_a_resolver_must_have_a_product() {
    use_lib core/schema.sh

    assert_eq "" "$(schema_resolver_problem "" "")"
    assert_eq "" "$(schema_resolver_problem jetbrains IIU)"
    assert_eq "" "$(schema_resolver_problem hashicorp vault)"
    assert_eq "unknown RESOLVER snap (valid: jetbrains, hashicorp)" "$(schema_resolver_problem snap vault)"
    assert_eq "missing required key PRODUCT (every RESOLVER needs it)" "$(schema_resolver_problem jetbrains "")"
    assert_eq "key PRODUCT is only valid with a RESOLVER" "$(schema_resolver_problem "" vault)"
}

run_tests
