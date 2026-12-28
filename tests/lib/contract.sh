#!/usr/bin/env bash
#
# Contract checks over a catalog folder (modules/ and categories/ inside it), sourced by test files after the harness.
# test_contract.sh runs them on the real catalog and on sandbox catalogs. Each check logs one line per problem to
# stderr, starting with "contract:", and returns 1 when it found any.

if [[ -n "${__MP_TEST_CONTRACT_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_TEST_CONTRACT_LOADED=1

##
# contract_entries <catalog>
#
# Checks that every entry of modules/ other than README.md is a module folder with a valid ID and a module.conf, and
# every entry of categories/ other than README.md a valid <id>.conf file, so nothing is skipped silently.
#
# Returns:
#   1 when an entry is not.
#
contract_entries() {
    local catalog="$1"
    local entry
    local name
    local failed=0

    use_lib core/id.sh

    for entry in "$catalog"/modules/* "$catalog"/modules/.[!.]*; do
        name="${entry##*/}"

        if [[ ! -e "$entry" && ! -L "$entry" ]] || [[ "$name" == "README.md" ]]; then
            continue
        fi

        if [[ ! -d "$entry" || -L "$entry" ]] || ! id_is_valid "$name"; then
            printf 'contract: modules/%s is not a module folder with a valid ID\n' "$name" >&2
            failed=1
        elif [[ ! -f "$entry/module.conf" || -L "$entry/module.conf" ]]; then
            printf 'contract: modules/%s has no module.conf\n' "$name" >&2
            failed=1
        fi
    done

    for entry in "$catalog"/categories/* "$catalog"/categories/.[!.]*; do
        name="${entry##*/}"

        if [[ ! -e "$entry" && ! -L "$entry" ]] || [[ "$name" == "README.md" ]]; then
            continue
        fi

        if [[ ! -f "$entry" || -L "$entry" || "$name" != *.conf ]] || ! id_is_valid "${name%.conf}"; then
            printf 'contract: categories/%s is not a valid <id>.conf file\n' "$name" >&2
            failed=1
        fi
    done

    if (( failed )); then
        return 1
    fi
}

##
# contract_modules <catalog>
#
# Checks that every module loads: parsing, keys, values, categories and aliases.
#
# Returns:
#   1 when a module is invalid.
#
# shellcheck disable=SC2034 # valid is filled through module_load_all's nameref
contract_modules() {
    local catalog="$1"
    local -x MP_MODULES="$catalog/modules"
    local -x MP_CATEGORIES="$catalog/categories"
    local -a valid
    local -a invalid

    use_lib core/module.sh
    module_load_all valid invalid || return $?

    if (( ${#invalid[@]} > 0 )); then
        printf 'contract: invalid modules: %s\n' "${invalid[*]}" >&2

        return 1
    fi
}

##
# contract_categories <catalog>
#
# Checks that every category file loads and is used by at least one valid module.
#
# Returns:
#   1 when a category is invalid or unused.
#
# shellcheck disable=SC2034 # the arrays are filled through namerefs
contract_categories() {
    local catalog="$1"
    local -x MP_MODULES="$catalog/modules"
    local -x MP_CATEGORIES="$catalog/categories"
    local -a categories
    local -a valid
    local -a invalid
    local -A used=()
    local -A category
    local module_id
    local category_id
    local failed=0

    use_lib core/module.sh
    category_ids categories || return $?
    module_load_all valid invalid 2>/dev/null || return $?

    for module_id in "${valid[@]}"; do
        used[${MODULE_CATEGORY[$module_id]}]=1
    done

    for category_id in "${categories[@]}"; do
        if ! category_load "$category_id" category; then
            failed=1
        elif [[ -z "${used[$category_id]:-}" ]]; then
            printf 'contract: category %s is not used by any module\n' "$category_id" >&2
            failed=1
        fi
    done

    if (( failed )); then
        return 1
    fi
}

##
# contract_hooks <catalog>
#
# Checks that every *.sh file under modules/, except modules/<id>/lib.sh (sourced, so it may not set shell options),
# has "#!/usr/bin/env bash" on line 1 and exactly "set -euo pipefail" on line 2.
#
# Returns:
#   1 when a script does not.
#
contract_hooks() {
    local catalog="$1"
    local file
    local relative
    local line1
    local line2
    local failed=0

    while IFS= read -r -d '' file; do
        relative="${file#"$catalog"/}"

        if [[ "$relative" =~ ^modules/[^/]+/lib\.sh$ ]]; then
            continue
        fi

        line1=""
        line2=""
        { IFS= read -r line1 || true; IFS= read -r line2 || true; } < "$file"

        if [[ "$line1" != "#!/usr/bin/env bash" || "$line2" != "set -euo pipefail" ]]; then
            printf 'contract: %s must start with "#!/usr/bin/env bash" and "set -euo pipefail"\n' "$relative" >&2
            failed=1
        fi
    done < <(find "$catalog/modules" -type f -name '*.sh' -print0 2>/dev/null | LC_ALL=C sort -z)

    if (( failed )); then
        return 1
    fi
}

# Folders that hold the files of many programs, as a pattern for the start of a PURGE_PATH value.
readonly __CONTRACT_SHARED='^(\.config|\.cache|\.local(/(bin|share|state))?)(/|$)'

##
# contract_purge_paths <catalog>
#
# Checks that no PURGE_PATH of a valid module leaves the home folder or would delete the files of other programs: a
# shared folder such as .config itself, or a first component in one that has no letter or digit, such as .config/*.
#
# Returns:
#   1 when a value does.
#
contract_purge_paths() {
    local catalog="$1"
    local -x MP_MODULES="$catalog/modules"
    local -x MP_CATEGORIES="$catalog/categories"
    local -a valid
    # shellcheck disable=SC2034 # filled through a nameref
    local -a invalid
    local -A config
    local -a values
    local module_id
    local value
    local rest
    local failed=0

    use_lib core/module.sh
    module_load_all valid invalid 2>/dev/null || return $?

    for module_id in "${valid[@]}"; do
        module_load "$module_id" config || return $?

        if [[ -z "${config[PURGE_PATH]:-}" ]]; then
            continue
        fi

        mapfile -t values <<< "${config[PURGE_PATH]}"

        for value in "${values[@]}"; do
            rest="$value"

            while [[ "$rest" =~ $__CONTRACT_SHARED ]]; do
                rest="${rest#"${BASH_REMATCH[0]}"}"
            done

            if [[ "$value" == /* || "/$value/" == */../* || "/$value/" == */./* \
                || ! "${rest%%/*}" =~ [A-Za-z0-9] ]]; then
                printf 'contract: modules/%s: PURGE_PATH %s is not a path of this program in the home folder\n' \
                    "$module_id" "$value" >&2
                failed=1
            fi
        done
    done

    if (( failed )); then
        return 1
    fi
}

##
# contract_questions <catalog>
#
# Checks, for every valid module, that questions.json loads, every placeholder in module.conf is valid, and choices.sh
# exists exactly when a choice or multi question has no choices of its own. No hook runs.
#
# Returns:
#   1 when a module breaks a rule.
#
contract_questions() {
    local catalog="$1"
    local -x MP_MODULES="$catalog/modules"
    local -x MP_CATEGORIES="$catalog/categories"
    local -a valid
    # shellcheck disable=SC2034 # filled through a nameref
    local -a invalid
    # shellcheck disable=SC2034 # filled and read through namerefs
    local -A config
    local -a names
    local module_id
    local name
    local needs_hook
    local failed=0

    use_lib core/module.sh core/questions.sh
    module_load_all valid invalid 2>/dev/null || return $?

    for module_id in "${valid[@]}"; do
        if ! questions_load "$module_id"; then
            failed=1
            continue
        fi

        module_load "$module_id" config || return $?
        questions_check_placeholders "$module_id" config || failed=1
        needs_hook=0
        mapfile -t names <<< "${QUESTION_NAMES[$module_id]}"

        for name in "${names[@]}"; do
            if [[ "${QUESTION_TYPE[$module_id.$name]:-}" != @(choice|multi) \
                || -n "${QUESTION_CHOICES[$module_id.$name]+set}" ]]; then
                continue
            fi

            needs_hook=1

            if ! hook_exists "$module_id" choices.sh; then
                printf 'contract: modules/%s: question %s has no choices and there is no choices.sh\n' \
                    "$module_id" "$name" >&2
                failed=1
            fi
        done

        if (( ! needs_hook )) && hook_exists "$module_id" choices.sh; then
            printf 'contract: modules/%s/choices.sh is not used by any question\n' "$module_id" >&2
            failed=1
        fi
    done

    if (( failed )); then
        return 1
    fi
}
