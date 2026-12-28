#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __HEADER="ID            NAME                CATEGORY"
readonly __MAVEN="apache-maven  Apache Maven        dev"
readonly __VSCODE="vscode        Visual Studio Code  dev"

# A copy of the program in the sandbox with a one-module catalog of its own, so the default folders can be tested.
__make_clone() {
    local clone="$SANDBOX/clone"

    mkdir -p -- "$clone/modules/own" "$clone/categories"
    cp -r -- "$HARNESS_REPO_DIR/mp" "$HARNESS_REPO_DIR/cmd" "$HARNESS_REPO_DIR/lib" "$clone/"
    printf 'NAME=CLI\nDESCRIPTION=x\n' > "$clone/categories/cli.conf"
    printf 'NAME=Own\nDESCRIPTION=x\nCATEGORY=cli\nSOURCE=native\nSTRATEGY=package\nPACKAGE=own\n' \
        > "$clone/modules/own/module.conf"
}

test_table_lists_the_modules_sorted_by_id() {
    use_catalog basic

    mp_run list

    assert_status 0
    assert_eq "$__HEADER"$'\n'"$__MAVEN"$'\nhtop          htop                tui\n'"$__VSCODE" "$RUN_STDOUT"
    assert_eq "" "$RUN_STDERR"
}

test_each_filter_and_their_combination() {
    use_catalog basic

    mp_run list --category tui
    assert_eq $'ID    NAME  CATEGORY\nhtop  htop  tui' "$RUN_STDOUT"

    mp_run list --tag java --porcelain
    assert_contains "$RUN_STDOUT" "apache-maven"
    assert_contains "$RUN_STDOUT" "vscode"
    assert_not_contains "$RUN_STDOUT" "htop"

    mp_run list --vendor microsoft
    assert_eq $'ID      NAME                CATEGORY\nvscode  Visual Studio Code  dev' "$RUN_STDOUT"

    mp_run list --category dev --tag java --vendor microsoft --porcelain
    assert_status 0
    assert_contains "$RUN_STDOUT" "vscode"
    assert_not_contains "$RUN_STDOUT" "apache-maven"
}

test_nothing_matching_prints_the_header_or_nothing() {
    use_catalog basic

    mp_run list --tag jav
    assert_status 0
    assert_eq "ID  NAME  CATEGORY" "$RUN_STDOUT"

    mp_run list --vendor nobody --porcelain
    assert_status 0
    assert_eq "" "$RUN_STDOUT"
}

test_porcelain_columns_and_placeholders() {
    local expected

    use_catalog basic
    printf -v expected '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        apache-maven dev "Apache Maven" - java - github archive "Build tool for Java projects." \
        htop tui htop - - - native package "Interactive process viewer." \
        vscode dev "Visual Studio Code" microsoft editor,java code,visual-studio-code apt package \
        "Microsoft's extensible source-code editor."

    mp_run list --porcelain

    assert_status 0
    assert_eq "${expected%$'\n'}" "$RUN_STDOUT"
}

test_unknown_category_is_a_usage_error() {
    local category

    use_catalog basic

    for category in nope DEV ../dev; do
        mp_run list --category "$category"

        assert_status 2
        assert_eq "" "$RUN_STDOUT"
        assert_contains "$RUN_STDERR" "unknown category: $category"
    done
}

test_option_errors_are_usage_errors() {
    local -a form
    local line

    use_catalog basic

    for line in "--bogus" "htop" "--category" "--category --porcelain" "--tag -x" "--category=dev" \
        "--tag a --tag b" "--bogus --help"; do
        read -ra form <<< "$line"
        mp_run list "${form[@]}"

        assert_status 2
        assert_eq "" "$RUN_STDOUT" "mp list $line"
    done

    mp_run list --vendor ""
    assert_status 2
}

test_help_is_printed_without_reading_the_catalog() {
    MP_MODULES="$SANDBOX/missing" mp_run list --category nope -h

    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: mp list"
}

test_invalid_module_is_skipped_with_exit_1() {
    use_catalog broken

    mp_run list

    assert_status 1
    assert_contains "$RUN_STDOUT" "$__MAVEN"
    assert_not_contains "$RUN_STDOUT" "half-done"
    assert_contains "$RUN_STDERR" "[half-done]"

    mp_run list --category tui
    assert_status 1
}

test_empty_catalog_prints_only_the_header() {
    use_catalog empty

    mp_run list

    assert_status 0
    assert_eq "ID  NAME  CATEGORY" "$RUN_STDOUT"
    assert_eq "" "$RUN_STDERR"
}

test_unset_or_empty_folders_default_to_the_clone() {
    local name

    __make_clone

    unset MP_MODULES MP_CATEGORIES
    run_cmd "$SANDBOX/clone/mp" list
    assert_status 0
    assert_contains "$RUN_STDOUT" "own  Own   cli"

    for name in MP_MODULES MP_CATEGORIES; do
        run_cmd env "$name=" "$SANDBOX/clone/mp" list

        assert_status 0
        assert_contains "$RUN_STDOUT" "own  Own   cli"
    done
}

test_preset_folders_are_kept() {
    __make_clone
    use_catalog basic

    run_cmd "$SANDBOX/clone/mp" list

    assert_status 0
    assert_contains "$RUN_STDOUT" "$__MAVEN"
    assert_not_contains "$RUN_STDOUT" "own"
}

test_folder_that_is_not_a_folder_is_one_error() {
    local name

    for name in MP_MODULES MP_CATEGORIES; do
        use_catalog basic

        run_cmd env "$name=$SANDBOX/missing" "$HARNESS_REPO_DIR/mp" list

        assert_status 1
        assert_eq "" "$RUN_STDOUT"
        assert_eq "[ERR ] $name is not a folder: $SANDBOX/missing" "$RUN_STDERR"
    done
}

# Records modules as installed, each with the package named after it: __record <id>...
__record() {
    local id

    mkdir -p -- "$MP_STATE_DIR/registry"

    for id in "$@"; do
        printf '%s\n' INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=native STRATEGY=package "PACKAGE=$id" \
            > "$MP_STATE_DIR/registry/$id.conf"
    done
}

test_installed_shows_only_installed_modules() {
    use_catalog basic

    mp_run list --installed
    assert_status 0
    assert_eq "ID  NAME  CATEGORY" "$RUN_STDOUT"
    assert_mock_log ""

    __record htop vscode
    mock_reply dpkg-query 0 --stdout $'installed\t1\n'
    mp_run list --installed
    assert_status 0
    assert_eq $'ID      NAME                CATEGORY\nhtop    htop                tui\nvscode  Visual Studio Code  dev' \
        "$RUN_STDOUT"

    mp_run list --installed --category tui --porcelain
    assert_status 0
    assert_eq $'htop\ttui\thtop\t-\t-\t-\tnative\tpackage\tInteractive process viewer.' "$RUN_STDOUT"

    mock_reply dpkg-query 1 --args "* vscode"
    mp_run list --installed --porcelain
    assert_not_contains "$RUN_STDOUT" "vscode"
    assert_eq "" "$RUN_STDERR"
}

test_installed_runs_installed_sh() {
    cp -r -- "$HARNESS_TESTS_DIR/fixtures/catalogs/basic" "$SANDBOX/catalog"
    export MP_MODULES="$SANDBOX/catalog/modules" MP_CATEGORIES="$SANDBOX/catalog/categories"
    printf '#!/usr/bin/env bash\nset -euo pipefail\necho noise\n' > "$MP_MODULES/apache-maven/installed.sh"
    printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 5\n' > "$MP_MODULES/htop/installed.sh"

    mp_run list --installed

    assert_status 1
    assert_eq $'ID            NAME          CATEGORY\napache-maven  Apache Maven  dev' "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "[htop] installed.sh failed with status 5"
    assert_eq "" "$(find "$TMPDIR" -name 'mp-*')" "work directories are deleted"
}

test_installed_warns_about_modules_that_left_the_catalog() {
    use_catalog broken
    __record gone half-done htop
    mock_reply dpkg-query 0 --stdout $'installed\t1\n'

    mp_run list --installed
    assert_status 1
    assert_contains "$RUN_STDERR" "[WARN] [gone] is recorded as installed but is not in the catalog; 'mp remove gone'"
    assert_not_contains "$RUN_STDERR" "[WARN] [half-done]"

    use_catalog basic
    mp_run list --installed --category tui
    assert_status 0
    assert_contains "$RUN_STDOUT" "htop"

    mp_run list
    assert_status 0
    assert_eq "" "$RUN_STDERR"
}

test_folder_without_module_conf_is_no_module() {
    cp -r -- "$HARNESS_TESTS_DIR/fixtures/catalogs/basic" "$SANDBOX/catalog"
    export MP_MODULES="$SANDBOX/catalog/modules" MP_CATEGORIES="$SANDBOX/catalog/categories"

    # code is an alias of vscode, as after a rename. Git left both folders behind.
    mkdir -- "$MP_MODULES/code" "$MP_MODULES/gone"
    printf 'x\n' > "$MP_MODULES/gone/notes.txt"

    mp_run list
    assert_status 0
    assert_eq "$__HEADER"$'\n'"$__MAVEN"$'\nhtop          htop                tui\n'"$__VSCODE" "$RUN_STDOUT"
    assert_eq "" "$RUN_STDERR"

    __record gone htop
    mock_reply dpkg-query 0 --stdout $'installed\t1\n'
    mp_run list --installed
    assert_status 0
    assert_eq $'ID    NAME  CATEGORY\nhtop  htop  tui' "$RUN_STDOUT"
    assert_eq "[WARN] [gone] is recorded as installed but is not in the catalog; 'mp remove gone' removes it" "$RUN_STDERR"
}

run_tests
