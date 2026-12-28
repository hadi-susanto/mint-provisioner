#!/usr/bin/env bash
set -euo pipefail

# Contract tests: every rule on the real catalog, and on sandbox catalogs that are empty, valid and broken.

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"
# shellcheck source=tests/lib/contract.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/contract.sh"

# contract_hooks is last, because a test reads all of its output after __assert_only_fails.
readonly __CHECKS=(contract_entries contract_modules contract_categories contract_questions contract_purge_paths
    contract_hooks)

# Builds a valid sandbox catalog in $SANDBOX/catalog: two categories, two modules (one with hooks and a lib.sh without
# strict mode), and README.md files.
__make_catalog() {
    local catalog="$SANDBOX/catalog"

    mkdir -p -- "$catalog/modules/htop" "$catalog/modules/bat" "$catalog/categories"
    printf 'docs\n' > "$catalog/modules/README.md"
    printf 'docs\n' > "$catalog/categories/README.md"
    printf 'NAME=CLI\nDESCRIPTION=x\n' > "$catalog/categories/cli.conf"
    printf 'NAME=TUI\nDESCRIPTION=x\n' > "$catalog/categories/tui.conf"
    printf 'NAME=htop\nDESCRIPTION=x\nCATEGORY=tui\nSOURCE=native\nSTRATEGY=package\nPACKAGE=htop\n' \
        > "$catalog/modules/htop/module.conf"
    printf 'NAME=bat\nDESCRIPTION=x\nCATEGORY=cli\nSOURCE=native\nSTRATEGY=package\nPACKAGE=bat\n' \
        > "$catalog/modules/bat/module.conf"
    printf '#!/usr/bin/env bash\nset -euo pipefail\n\ntrue\n' > "$catalog/modules/htop/post-install.sh"
    printf '#!/usr/bin/env bash\n\nhtop_helper() {\n    true\n}\n' > "$catalog/modules/htop/lib.sh"
}

# Runs every contract check on a catalog and expects the given status from the given check, 0 from the others.
__assert_only_fails() {
    local failing="$1"
    local message="$2"
    local check

    for check in "${__CHECKS[@]}"; do
        run_cmd "$check" "$SANDBOX/catalog"

        if [[ "$check" == "$failing" ]]; then
            assert_status 1
            assert_contains "$RUN_STDERR" "$message"
        else
            assert_status 0
        fi
    done
}

test_real_catalog_meets_the_contract() {
    local check

    for check in "${__CHECKS[@]}"; do
        run_cmd "$check" "$HARNESS_REPO_DIR"

        assert_status 0
        assert_eq "" "$RUN_STDERR" "$check"
    done
}

test_empty_catalog_passes() {
    local check

    mkdir -p -- "$SANDBOX/catalog/modules" "$SANDBOX/catalog/categories"

    for check in "${__CHECKS[@]}"; do
        run_cmd "$check" "$SANDBOX/catalog"

        assert_status 0
    done
}

test_valid_catalog_passes() {
    local check

    __make_catalog

    for check in "${__CHECKS[@]}"; do
        run_cmd "$check" "$SANDBOX/catalog"

        assert_status 0
        assert_eq "" "$RUN_STDERR" "$check"
    done
}

test_stray_module_entries_fail() {
    __make_catalog
    mkdir -- "$SANDBOX/catalog/modules/VSCode"
    printf 'x\n' > "$SANDBOX/catalog/modules/notes.txt"
    ln -s -- "$SANDBOX/catalog/modules/htop" "$SANDBOX/catalog/modules/link"

    run_cmd contract_entries "$SANDBOX/catalog"

    assert_status 1
    assert_contains "$RUN_STDERR" "contract: modules/VSCode is not a module folder with a valid ID"
    assert_contains "$RUN_STDERR" "contract: modules/notes.txt is not"
    assert_contains "$RUN_STDERR" "contract: modules/link is not"
}

test_module_folder_without_module_conf_fails() {
    __make_catalog
    mkdir -- "$SANDBOX/catalog/modules/empty"
    __assert_only_fails contract_entries "contract: modules/empty has no module.conf"

    # A symlink is refused as module.conf, so mp would skip the module.
    ln -s -- ../bat/module.conf "$SANDBOX/catalog/modules/empty/module.conf"
    __assert_only_fails contract_entries "contract: modules/empty has no module.conf"
}

test_stray_category_entries_fail() {
    __make_catalog
    printf 'x\n' > "$SANDBOX/catalog/categories/Web.conf"
    printf 'x\n' > "$SANDBOX/catalog/categories/.hidden.conf"
    printf 'x\n' > "$SANDBOX/catalog/categories/cli.txt"

    run_cmd contract_entries "$SANDBOX/catalog"

    assert_status 1
    assert_contains "$RUN_STDERR" "contract: categories/Web.conf is not a valid <id>.conf file"
    assert_contains "$RUN_STDERR" "contract: categories/.hidden.conf is not"
    assert_contains "$RUN_STDERR" "contract: categories/cli.txt is not"
}

test_invalid_module_fails() {
    __make_catalog
    printf 'NAME=bat\n' > "$SANDBOX/catalog/modules/bat/module.conf"

    run_cmd contract_modules "$SANDBOX/catalog"

    assert_status 1
    assert_contains "$RUN_STDERR" "contract: invalid modules: bat"
}

test_alias_collision_fails() {
    __make_catalog
    printf 'ALIAS=htop\n' >> "$SANDBOX/catalog/modules/bat/module.conf"

    run_cmd contract_modules "$SANDBOX/catalog"

    assert_status 1
    assert_contains "$RUN_STDERR" "[bat] alias htop is also the ID of module htop"
    assert_contains "$RUN_STDERR" "contract: invalid modules: bat"
}

test_unused_category_fails() {
    __make_catalog
    printf 'NAME=Web\nDESCRIPTION=x\n' > "$SANDBOX/catalog/categories/web.conf"

    __assert_only_fails contract_categories "contract: category web is not used by any module"
}

test_invalid_category_file_fails() {
    __make_catalog
    printf 'NAME=TUI\n' > "$SANDBOX/catalog/categories/tui.conf"

    __assert_only_fails contract_categories "tui.conf: missing required key DESCRIPTION"
}

test_hook_without_strict_mode_fails() {
    __make_catalog
    printf '#!/usr/bin/env bash\n\nset -euo pipefail\n' > "$SANDBOX/catalog/modules/bat/pre-install.sh"
    printf '#!/bin/bash\nset -euo pipefail\n' > "$SANDBOX/catalog/modules/bat/remove.sh"
    mkdir -p -- "$SANDBOX/catalog/modules/bat/sub"
    printf 'true\n' > "$SANDBOX/catalog/modules/bat/sub/lib.sh"

    __assert_only_fails contract_hooks "contract: modules/bat/pre-install.sh must start with"
    assert_contains "$RUN_STDERR" "contract: modules/bat/remove.sh must start with"
    assert_contains "$RUN_STDERR" "contract: modules/bat/sub/lib.sh must start with"
}

test_module_with_questions_passes() {
    __make_catalog
    printf '{"questions": [{"name": "FLAVOR", "type": "choice", "prompt": "Which?"}]}\n' \
        > "$SANDBOX/catalog/modules/bat/questions.json"
    printf 'PACKAGE="bat-{FLAVOR}"\n' >> "$SANDBOX/catalog/modules/bat/module.conf"
    printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 1\n' > "$SANDBOX/catalog/modules/bat/choices.sh"

    __assert_only_fails none ""
}

test_broken_questions_fail() {
    __make_catalog
    printf '{"questions": [{"name": "FLAVOR", "type": "text"}]}\n' > "$SANDBOX/catalog/modules/bat/questions.json"

    __assert_only_fails contract_questions "[bat] questions.json: FLAVOR: prompt must be one line of text"
}

test_unknown_placeholder_fails() {
    __make_catalog
    printf 'PACKAGE="bat-{FLAVOR}"\n' >> "$SANDBOX/catalog/modules/bat/module.conf"

    __assert_only_fails contract_questions "[bat] module.conf: PACKAGE: {FLAVOR} is not a question of the module"
}

test_missing_choices_hook_fails() {
    __make_catalog
    printf '{"questions": [{"name": "FLAVOR", "type": "multi", "prompt": "Which?"}]}\n' \
        > "$SANDBOX/catalog/modules/bat/questions.json"

    __assert_only_fails contract_questions \
        "contract: modules/bat: question FLAVOR has no choices and there is no choices.sh"
}

test_unused_choices_hook_fails() {
    __make_catalog
    printf '#!/usr/bin/env bash\nset -euo pipefail\n' > "$SANDBOX/catalog/modules/bat/choices.sh"

    __assert_only_fails contract_questions "contract: modules/bat/choices.sh is not used by any question"
}

test_purge_paths_name_files_of_the_program() {
    local value

    __make_catalog
    printf '%s\n' PURGE_PATH=.config/bat 'PURGE_PATH=".config/JetBrains/IntelliJIdea*"' PURGE_PATH=.bat \
        PURGE_PATH=.local/share/bat PURGE_PATH=.local/state/bat/ >> "$SANDBOX/catalog/modules/bat/module.conf"
    run_cmd contract_purge_paths "$SANDBOX/catalog"
    assert_status 0

    for value in /etc/bat ../bat .config/../.. .config/./bat .config .config/ '.config/*' .local .local/share \
        '.local/share/.*' .local/bin '*' '.*'; do
        __make_catalog
        printf 'PURGE_PATH="%s"\n' "$value" >> "$SANDBOX/catalog/modules/bat/module.conf"
        __assert_only_fails contract_purge_paths "contract: modules/bat: PURGE_PATH $value is not a path"
    done
}

run_tests
