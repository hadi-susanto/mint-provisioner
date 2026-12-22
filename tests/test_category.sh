#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Writes the given text, as is, to $MP_CATEGORIES/<name>.
__write_category() {
    printf '%s' "$2" > "$MP_CATEGORIES/$1"
}

__setup() {
    use_lib core/category.sh
}

test_ids_list_valid_conf_files_in_byte_order() {
    __setup
    local -a ids

    __write_category web.conf ""
    __write_category ide.conf ""
    __write_category a-b.conf ""
    __write_category 9x.conf ""
    __write_category Bad.conf ""
    __write_category bad_id.conf ""
    __write_category .hidden.conf ""
    __write_category notes.txt ""
    __write_category web.conf.bak ""
    ln -s -- "$MP_CATEGORIES/ide.conf" "$MP_CATEGORIES/link.conf"
    mkdir -- "$MP_CATEGORIES/folder.conf"

    run_cmd category_ids ids

    assert_status 0
    assert_eq "" "$RUN_STDERR"
    assert_eq "9x a-b ide web" "${ids[*]}"
}

test_ids_use_byte_order_in_any_locale() {
    __setup
    local -a ids
    local locale="C.UTF-8"

    # en_US collation sorts "a1" before "a-b"; byte order puts "a-b" first.
    if locale -a 2>/dev/null | grep -qix 'en_US.utf8'; then
        locale="en_US.UTF-8"
    fi

    export LC_ALL="$locale"
    __write_category ab.conf ""
    __write_category a1.conf ""
    __write_category a-b.conf ""

    run_cmd category_ids ids

    assert_status 0
    assert_eq "a-b a1 ab" "${ids[*]}"
    assert_eq "$locale" "$LC_ALL"
}

test_ids_ignore_caller_glob_options() {
    __setup
    local -a ids

    run_cmd category_ids ids
    assert_status 0
    assert_eq 0 "${#ids[@]}"

    shopt -s nullglob dotglob
    __write_category .hidden.conf ""
    __write_category ide.conf ""

    run_cmd category_ids ids
    assert_status 0
    assert_eq "ide" "${ids[*]}"
}

test_ids_reset_the_result() {
    __setup
    local -a ids=(stale)

    run_cmd category_ids ids

    assert_status 0
    assert_eq 0 "${#ids[@]}"
}

test_load_reads_name_description_and_icon() {
    __setup
    local -A category

    __write_category ide.conf $'NAME="IDEs and editors"\nDESCRIPTION="Code editors."\nICON="🧑‍💻"\n'

    run_cmd category_load ide category

    assert_status 0
    assert_eq "" "$RUN_STDERR"
    assert_eq "IDEs and editors" "${category[NAME]}"
    assert_eq "Code editors." "${category[DESCRIPTION]}"
    assert_eq "🧑‍💻" "${category[ICON]}"
}

test_load_icon_is_optional() {
    __setup
    local -A category

    __write_category web.conf $'NAME=Web\nDESCRIPTION="Browsers."\n'

    run_cmd category_load web category

    assert_status 0
    assert_eq "" "${category[ICON]+set}"
}

test_load_reports_every_missing_required_key() {
    __setup
    local -A category

    __write_category ide.conf $'ICON="x"\n'

    run_cmd category_load ide category

    assert_status 1
    assert_eq "[ERR ] $MP_CATEGORIES/ide.conf: missing required key NAME"$'\n'"[ERR ] $MP_CATEGORIES/ide.conf: missing required key DESCRIPTION" "$RUN_STDERR"
}

test_load_reports_parser_errors() {
    __setup
    local -A category

    __write_category ide.conf $'NAME=IDE\nDESCRIPTION=x\nTAG=editor\n'

    run_cmd category_load ide category

    assert_status 1
    assert_eq "[ERR ] $MP_CATEGORIES/ide.conf:3: unknown key TAG (allowed: NAME, DESCRIPTION, ICON)" "$RUN_STDERR"
}

test_load_unknown_category_fails() {
    __setup
    local -A category

    run_cmd category_load ide category

    assert_status 1
    assert_eq "[ERR ] unknown category: ide" "$RUN_STDERR"
}

test_load_refuses_invalid_ids() {
    __setup
    local -A category
    local id

    mkdir -- "$SANDBOX/outside"
    printf 'NAME=x\nDESCRIPTION=y\n' > "$SANDBOX/outside/evil.conf"

    for id in "../outside/evil" "Ide" "-ide" "" "ide.conf"; do
        run_cmd category_load "$id" category

        assert_status 1
        assert_eq "[ERR ] invalid category ID: $id" "$RUN_STDERR"
    done
}

test_load_refuses_symlinked_file() {
    __setup
    local -A category

    printf 'NAME=x\nDESCRIPTION=y\n' > "$SANDBOX/real.conf"
    ln -s -- "$SANDBOX/real.conf" "$MP_CATEGORIES/ide.conf"

    run_cmd category_load ide category

    assert_status 1
    assert_eq "[ERR ] unknown category: ide" "$RUN_STDERR"
}

test_exists_checks_the_file_without_parsing() {
    __setup

    __write_category ide.conf $'not parsed\n'
    printf 'NAME=x\nDESCRIPTION=y\n' > "$SANDBOX/real.conf"
    ln -s -- "$SANDBOX/real.conf" "$MP_CATEGORIES/web.conf"

    run_cmd category_exists ide
    assert_status 0
    assert_eq "" "$RUN_STDERR"

    run_cmd category_exists web
    assert_status 1

    run_cmd category_exists missing
    assert_status 1

    run_cmd category_exists "../categories/ide"
    assert_status 1
    assert_eq "" "$RUN_STDERR"
}

test_unset_categories_folder_is_an_error() {
    __setup
    local -a ids
    local -A category

    unset MP_CATEGORIES

    run_cmd category_ids ids
    assert_status 1
    assert_eq "[ERR ] MP_CATEGORIES is not set" "$RUN_STDERR"

    run_cmd category_load ide category
    assert_status 1
    assert_eq "[ERR ] MP_CATEGORIES is not set" "$RUN_STDERR"

    run_cmd category_exists ide
    assert_status 1
    assert_eq "[ERR ] MP_CATEGORIES is not set" "$RUN_STDERR"
}

test_category_folder_that_is_not_a_folder_is_an_error() {
    use_lib core/category.sh
    local -a ids
    local value

    : > "$SANDBOX/file"

    for value in "$SANDBOX/missing" "$SANDBOX/file"; do
        MP_CATEGORIES="$value" run_cmd category_ids ids

        assert_status 1
        assert_contains "$RUN_STDERR" "MP_CATEGORIES is not a folder: $value"

        MP_CATEGORIES="$value" run_cmd category_exists cli

        assert_status 1
    done
}

run_tests
