#!/usr/bin/env bash
set -euo pipefail

# Contract tests: every rule on the real catalog, and on sandbox catalogs that are empty, valid and broken.

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"
# shellcheck source=tests/lib/contract.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/contract.sh"

# contract_hooks is last, because a test reads all of its output after __assert_only_fails.
readonly __CHECKS=(contract_entries contract_modules contract_categories contract_questions contract_purge_paths
    contract_apt_sources contract_resolvers contract_notes contract_hooks)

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

test_real_resolve_hooks_find_a_release() {
    run_cmd contract_resolve_hooks "$HARNESS_REPO_DIR" "$HARNESS_TESTS_DIR/fixtures/resolve"

    assert_status 0
    assert_eq "" "$RUN_STDERR"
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

# The name of a shared source may be the ID of another module, which then has no APT_SOURCE_NAME.
test_shared_source_of_different_repositories_fails() {
    local module_id

    __make_catalog

    for module_id in bat htop; do
        sed -i 's/^SOURCE=.*/SOURCE=apt/' "$SANDBOX/catalog/modules/$module_id/module.conf"
        printf '%s\n' REPO_KEY_URL=https://example.com/key REPO_URL=https://example.com REPO_SUITE=stable \
            REPO_COMPONENT=main >> "$SANDBOX/catalog/modules/$module_id/module.conf"
    done

    printf 'APT_SOURCE_NAME=bat\n' >> "$SANDBOX/catalog/modules/htop/module.conf"
    run_cmd contract_apt_sources "$SANDBOX/catalog"
    assert_status 0

    sed -i 's/^REPO_COMPONENT=.*/REPO_COMPONENT=tools/' "$SANDBOX/catalog/modules/htop/module.conf"
    __assert_only_fails contract_apt_sources \
        "contract: modules/bat and modules/htop use mp-bat.sources for different repositories"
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

test_notes_are_plain_text() {
    local module="$SANDBOX/catalog/modules/bat"

    __make_catalog
    printf 'Größe: %s\n' "$(printf '%093d' 0)" > "$module/NOTES.txt"
    run_cmd contract_notes "$SANDBOX/catalog"
    assert_status 0

    printf '%0101d\n' 0 > "$module/NOTES.txt"
    __assert_only_fails contract_notes "contract: modules/bat/NOTES.txt must be a NOTES.txt"
    printf 'a\tb\n' > "$module/NOTES.txt"
    __assert_only_fails contract_notes "contract: modules/bat/NOTES.txt must be"
    : > "$module/NOTES.txt"
    __assert_only_fails contract_notes "contract: modules/bat/NOTES.txt must be"
    rm -- "$module/NOTES.txt"
    printf '# Notes\n' > "$module/NOTES.md"
    __assert_only_fails contract_notes "contract: modules/bat/NOTES.md must be"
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

# Makes bat a module with SOURCE=external: __make_external [<conf line>...]
__make_external() {
    __make_catalog
    printf '%s\n' NAME=bat DESCRIPTION=x CATEGORY=cli SOURCE=external STRATEGY=archive "$@" \
        > "$SANDBOX/catalog/modules/bat/module.conf"
}

# Writes the resolve.sh of a module: __resolve_hook <id> <body>
__resolve_hook() {
    printf '#!/usr/bin/env bash\nset -euo pipefail\n\n%s\n' "$2" > "$SANDBOX/catalog/modules/$1/resolve.sh"
}

test_external_modules_have_one_way_to_find_a_release() {
    __make_external RESOLVER=jetbrains PRODUCT=IIU
    __assert_only_fails none ""
    __resolve_hook bat true
    __assert_only_fails contract_resolvers "contract: modules/bat has a RESOLVER and a resolve.sh"

    __make_external
    __assert_only_fails none ""
    rm -- "$SANDBOX/catalog/modules/bat/resolve.sh"
    __assert_only_fails contract_resolvers "contract: modules/bat needs a RESOLVER or a resolve.sh"

    __make_catalog
    __resolve_hook htop true
    __assert_only_fails contract_resolvers "contract: modules/htop has a resolve.sh, but only SOURCE=external uses it"
}

# shellcheck disable=SC2016 # expanded by the hook
test_resolve_hooks_run_with_canned_replies() {
    local body='source "$MP_LIB/fetch/http.sh"
http_get https://example.com/latest reply
printf "VERSION=1\nURL=https://example.com/$MP_ARCH/bat\nSHA256=%064d\n" 1'

    __make_external
    __resolve_hook bat "$body"
    mkdir -- "$SANDBOX/resolve"
    run_cmd contract_resolve_hooks "$SANDBOX/catalog" "$SANDBOX/resolve"
    assert_status 1
    assert_eq "contract: modules/bat has a resolve.sh, but no replies in tests/fixtures/resolve/bat.conf" "$RUN_STDERR"

    printf 'https://example.com/latest github-lazygit.txt\n' > "$SANDBOX/resolve/bat.conf"
    run_cmd contract_resolve_hooks "$SANDBOX/catalog" "$SANDBOX/resolve"
    assert_status 0
    assert_eq "" "$RUN_STDERR"

    __resolve_hook bat "$body"$'\n''touch "$HOME/cache"; touch "$MP_WORK_DIR/allowed"'
    run_cmd contract_resolve_hooks "$SANDBOX/catalog" "$SANDBOX/resolve"
    assert_status 1
    assert_eq "contract: modules/bat: resolve.sh writes outside MP_WORK_DIR" "$RUN_STDERR"

    __resolve_hook bat 'echo VERSION=1'
    run_cmd contract_resolve_hooks "$SANDBOX/catalog" "$SANDBOX/resolve"
    assert_status 1
    assert_contains "$RUN_STDERR" "[bat] resolve.sh printed no URL"
    assert_contains "$RUN_STDERR" "contract: modules/bat: resolve.sh finds no release that can be installed"
}

run_tests
