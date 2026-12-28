#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Writes a valid native/package module; extra lines are appended.
__valid_module() {
    local id="$1"
    local extra="${2:-}"

    mkdir -p -- "$MP_MODULES/$id"
    printf 'NAME=%s\nDESCRIPTION=x\nCATEGORY=cli\nSOURCE=native\nSTRATEGY=package\nPACKAGE=%s\n%s' "$id" "$id" "$extra" \
        > "$MP_MODULES/$id/module.conf"
}

__setup() {
    use_lib core/resolver.sh
    printf 'NAME=CLI\nDESCRIPTION=x\n' > "$MP_CATEGORIES/cli.conf"
    __valid_module vscode $'ALIAS=code\n'
    __valid_module htop
    mkdir -p -- "$MP_MODULES/broken"
    printf 'NAME=broken\n' > "$MP_MODULES/broken/module.conf"
}

test_ids_and_aliases_resolve_in_argument_order() {
    __setup
    local -a ids
    local -a bad

    run_cmd resolve_targets ids bad htop code

    assert_status 0
    assert_eq "htop vscode" "${ids[*]}"
    assert_eq 0 "${#bad[@]}"
    assert_eq "vscode" "${MODULE_NAME[vscode]}"
}

test_duplicates_resolve_once() {
    __setup
    local -a targets
    local -a bad

    run_cmd resolve_targets targets bad code vscode htop code

    assert_status 0
    assert_eq "vscode htop" "${targets[*]}"
}

test_invalid_module_id_still_resolves() {
    __setup
    local -a ids
    local -a bad

    run_cmd resolve_targets ids bad broken

    assert_status 0
    assert_eq "broken" "${ids[*]}"
    assert_eq "broken" "${bad[*]}"
    assert_contains "$RUN_STDERR" "[broken] module.conf: missing required key SOURCE"
}

test_alias_collision_is_reported_as_invalid() {
    __setup
    local -a ids
    local -a invalid

    __valid_module a $'ALIAS=shared\n'
    __valid_module b $'ALIAS=shared\n'

    run_cmd resolve_targets ids invalid b htop a

    assert_status 0
    assert_eq "b htop a" "${ids[*]}"
    assert_eq "b a" "${invalid[*]}"
}

test_unknown_category_and_case_mismatch_are_not_found() {
    __setup
    local -a ids
    local -a bad
    local expected

    run_cmd resolve_targets ids bad cli VSCode nope htop "" "@" "*"

    expected="[ERR ] module not found: cli"
    expected+=$'\n'"[ERR ] module not found: VSCode"
    expected+=$'\n'"[ERR ] module not found: nope"
    expected+=$'\n'"[ERR ] module not found: "
    expected+=$'\n'"[ERR ] module not found: @"
    expected+=$'\n'"[ERR ] module not found: *"

    assert_status 2
    assert_contains "$RUN_STDERR" "$expected"
    assert_eq "htop" "${ids[*]}"
}

test_alias_of_invalid_module_does_not_resolve() {
    __setup
    local -a ids
    local -a bad

    __valid_module bad $'ALIAS=badalias\nHOMEPAGE=x\n'

    run_cmd resolve_targets ids bad badalias

    assert_status 2
    assert_contains "$RUN_STDERR" "module not found: badalias"
}

test_unset_modules_folder_is_an_error() {
    __setup
    local -a ids
    local -a bad

    unset MP_MODULES

    run_cmd resolve_targets ids bad htop

    assert_status 1
    assert_eq "[ERR ] MP_MODULES is not set" "$RUN_STDERR"
}

# shellcheck disable=SC2034 # the array is filled through resolve_targets' nameref
test_other_caller_variable_names_work() {
    __setup
    local -a result
    local -a modules
    local -a bad

    run_cmd resolve_targets result bad code
    assert_eq "vscode" "${result[*]}"

    run_cmd resolve_targets modules bad htop
    assert_eq "htop" "${modules[*]}"
}

test_load_keeps_the_targets_that_loaded_in_order() {
    __setup
    local -a ids
    local -a bad
    local -a loaded=(old)

    __valid_module typo $'PURGE_PATH=.config/{CHANEL}\n'
    __valid_module json
    printf '{\n' > "$MP_MODULES/json/questions.json"
    resolve_targets ids bad vscode broken typo json htop 2>/dev/null

    run_cmd resolve_load ids bad loaded

    assert_status 1
    assert_eq "vscode htop" "${loaded[*]}"
    assert_contains "$RUN_STDERR" "[typo] module.conf: PURGE_PATH: {CHANEL} is not a question of the module"
    assert_contains "$RUN_STDERR" "[json] questions.json: not valid JSON"
    assert_not_contains "$RUN_STDERR" "[broken]" "resolve_targets already logged it"

    resolve_targets ids bad htop 2>/dev/null
    run_cmd resolve_load ids bad loaded
    assert_status 0
    assert_eq "htop" "${loaded[*]}"
    assert_eq "" "$RUN_STDERR"
}

# Writes registry entries, which only have to exist: __record <id>...
__record() {
    local id

    mkdir -p -- "$MP_STATE_DIR/registry"

    for id in "$@"; do
        : > "$MP_STATE_DIR/registry/$id.conf"
    done
}

test_recorded_ids_resolve_before_aliases() {
    __setup
    local -a ids
    local -a bad

    run_cmd resolve_targets ids bad --recorded code
    assert_eq vscode "${ids[*]}"

    # A folder that Git left behind counts as gone too.
    mkdir -p -- "$MP_MODULES/leftover"
    __record code gone leftover broken
    run_cmd resolve_targets ids bad --recorded gone code vscode leftover broken gone
    assert_status 0
    assert_eq "gone code vscode leftover broken" "${ids[*]}"
    assert_eq broken "${bad[*]}"

    run_cmd resolve_targets ids bad --recorded htop nowhere ../gone
    assert_status 2
    assert_contains "$RUN_STDERR" "module not found: nowhere"
    assert_contains "$RUN_STDERR" "module not found: ../gone"
}

test_leftover_folder_is_not_found_and_does_not_hide_an_alias() {
    __setup
    local -a ids
    local -a bad

    mkdir -p -- "$MP_MODULES/leftover" "$MP_MODULES/code"

    run_cmd resolve_targets ids bad code
    assert_status 0
    assert_eq vscode "${ids[*]}"
    assert_eq 0 "${#bad[@]}"

    run_cmd resolve_targets ids bad leftover
    assert_status 2
    assert_contains "$RUN_STDERR" "[ERR ] module not found: leftover"
}

test_recorded_ids_do_not_resolve_without_the_option() {
    __setup
    local -a ids
    local -a bad

    __record code gone
    run_cmd resolve_targets ids bad code gone

    assert_status 2
    assert_eq vscode "${ids[*]}"
    assert_contains "$RUN_STDERR" "module not found: gone"
}

test_every_recorded_module_resolves() {
    __setup
    local -a ids=(old)
    local -a bad=(old)

    run_cmd resolve_recorded ids bad
    assert_status 0
    assert_eq "0 0" "${#ids[@]} ${#bad[@]}"
    assert_eq "" "$RUN_STDERR" "the catalog is not read when nothing is recorded"

    # A recorded ID that is now an alias of another module does not resolve to it.
    __record vscode code broken
    run_cmd resolve_recorded ids bad
    assert_status 0
    assert_eq "broken vscode" "${ids[*]}"
    assert_eq broken "${bad[*]}"
    assert_contains "$RUN_STDERR" \
        "[WARN] [code] is recorded as installed but is not in the catalog; 'mp remove code' removes it"
}

test_recorded_modules_without_a_catalog_are_an_error() {
    __setup
    local -a ids
    local -a bad

    __record vscode
    MP_MODULES="$SANDBOX/missing" run_cmd resolve_recorded ids bad

    assert_status 1
    assert_contains "$RUN_STDERR" "MP_MODULES is not a folder"
    assert_not_contains "$RUN_STDERR" "not in the catalog"
}

run_tests
