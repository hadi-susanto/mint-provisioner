#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __VALID='INSTALLED_AT="2026-12-22T10:15:00+07:00"
SOURCE="apt"
STRATEGY="package"'

__use_registry() {
    use_lib core/registry.sh
    REGISTRY="$MP_STATE_DIR/registry"
    mkdir -p -- "$REGISTRY"
}

# Writes a file into the registry folder: __put <name> <content>.
__put() {
    printf '%s\n' "$2" > "$REGISTRY/$1"
}

# Fills the arrays "record" and "answers" of the caller with a valid entry.
# shellcheck disable=SC2034 # read through the namerefs of registry_write
__fill_valid() {
    record=([INSTALLED_AT]="2026-12-22T10:15:00+07:00" [SOURCE]=apt [STRATEGY]=package)
    answers=()
}

test_write_creates_both_files_in_a_fixed_key_order() {
    use_lib core/registry.sh
    # shellcheck disable=SC2034 # read through namerefs
    local -A record=(
        [PURGE_PATH]=$'.config/Code*\n.vscode' [APT_KEY]=/etc/apt/keyrings/mp-vscode.gpg [PACKAGE]=$'code\ncode-extra'
        [APT_SOURCE]=/etc/apt/sources.list.d/mp-vscode.sources [STRATEGY]=package [SOURCE]=apt
        [INSTALLED_AT]=2026-12-22T10:15:00+07:00 [VERSION]=1.107.0-1765000000
    )
    # shellcheck disable=SC2034 # read through namerefs
    local -A answers=([CHANNEL]=code [ARCH]=amd64)

    registry_write vscode record answers

    assert_file "$MP_STATE_DIR/registry/vscode.conf" --content 'VERSION="1.107.0-1765000000"
INSTALLED_AT="2026-12-22T10:15:00+07:00"
SOURCE="apt"
STRATEGY="package"
PACKAGE="code"
PACKAGE="code-extra"
APT_SOURCE="/etc/apt/sources.list.d/mp-vscode.sources"
APT_KEY="/etc/apt/keyrings/mp-vscode.gpg"
PURGE_PATH=".config/Code*"
PURGE_PATH=".vscode"'
    assert_eq '{"ARCH":"amd64","CHANNEL":"code"}' "$(jq -c . "$MP_STATE_DIR/registry/vscode.answers.json")"
    assert_eq $'vscode.answers.json\nvscode.conf' "$(ls -A -- "$MP_STATE_DIR/registry")"
}

test_values_survive_a_round_trip() {
    use_lib core/registry.sh
    local -A record
    local -A answers
    local -A loaded=([STALE]=1)
    local key

    __fill_valid
    # shellcheck disable=SC2016 # the text is data, never expanded
    record[VERSION]='1.0 "beta" # $HOME \n'
    record[PACKAGE]=$'one\ntwo\'s'

    registry_write htop record answers
    registry_load htop loaded

    assert_eq "${#record[@]}" "${#loaded[@]}"

    for key in "${!record[@]}"; do
        assert_eq "${record[$key]}" "${loaded[$key]}" "$key differs"
    done
}

test_answers_survive_a_round_trip() {
    use_lib core/registry.sh
    local -A record
    local -A answers
    local -A loaded=([STALE]=1)
    local name

    __fill_valid
    answers=(
        [EMPTY]="" [QUOTES]="a \"b\" 'c' \\ \$HOME" [LINES]=$'one\ntwo\n' [OPTION]="--arg" [DASHES]="--" [TAB]=$'\t'
        [UNICODE]="kopi ☕" [NULL]="null" [LIST]="a,b"
    )

    registry_write htop record answers
    registry_answers htop loaded

    assert_eq "${#answers[@]}" "${#loaded[@]}"

    for name in "${!answers[@]}"; do
        assert_eq "${answers[$name]}" "${loaded[$name]}" "$name differs"
    done
}

test_no_answers_need_no_file_and_no_jq() {
    use_lib core/registry.sh
    mock_reply jq 1
    local -A record
    local -A answers
    local -A loaded=([STALE]=1)

    __fill_valid
    registry_write htop record answers
    registry_answers htop loaded

    assert_no_file "$MP_STATE_DIR/registry/htop.answers.json"
    assert_eq "0" "${#loaded[@]}"
    assert_mock_log ""
}

test_missing_jq_is_reported_as_such() {
    __use_registry
    __put htop.conf "$__VALID"
    __put htop.answers.json '{"A": "1"}'
    local before
    local -A record
    local -A answers
    # shellcheck disable=SC2034 # filled through a nameref
    local -A loaded

    before="$(sha256sum "$REGISTRY"/*)"
    mock_missing jq

    run_cmd registry_answers htop loaded
    assert_status 1
    assert_eq "[ERR ] [htop] jq is not installed; it is needed for the recorded answers" "$RUN_STDERR"

    __fill_valid
    answers=([A]=2)
    run_cmd registry_write htop record answers
    assert_status 1
    assert_contains "$RUN_STDERR" "jq is not installed"
    assert_eq "$before" "$(sha256sum "$REGISTRY"/*)"
}

test_write_replaces_and_drops_old_answers() {
    use_lib core/registry.sh
    local -A record
    local -A answers

    __fill_valid
    record[PACKAGE]="old"
    answers=([A]=1)
    registry_write htop record answers

    __fill_valid
    registry_write htop record answers

    assert_file "$MP_STATE_DIR/registry/htop.conf" --content "$__VALID"
    assert_eq "htop.conf" "$(ls -A -- "$MP_STATE_DIR/registry")"
}

test_failed_write_leaves_old_files_and_no_temporary_ones() {
    __use_registry
    __put htop.conf "$__VALID"
    __put htop.answers.json '{"A": "1"}'
    local -A record
    local -A answers

    __fill_valid
    record[VERSION]=2
    # shellcheck disable=SC2034 # read through namerefs
    answers=([A]=2)

    # jq fails after the new <id>.conf was prepared.
    mock_reply jq 5
    run_cmd registry_write htop record answers

    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [htop] cannot write the registry in $REGISTRY"
    assert_file "$REGISTRY/htop.conf" --content "$__VALID"
    assert_file "$REGISTRY/htop.answers.json" --content '{"A": "1"}'
    assert_eq $'htop.answers.json\nhtop.conf' "$(ls -A -- "$REGISTRY")"
}

test_interrupted_first_write_is_not_recorded() {
    __use_registry
    local -A record
    # shellcheck disable=SC2034 # read through namerefs
    local -A answers

    __fill_valid
    answers=([A]=1)

    # The last step fails: only <id>.conf is moved to that name.
    mock_reply mv 1 --args "*htop.conf"
    mock_reply mv 0 --args "*htop.answers.json"
    run_cmd registry_write htop record answers

    assert_status 1
    __check_move_order
    run_cmd registry_exists htop
    assert_status 1
}

# Checks that the answers were moved before <id>.conf.
__check_move_order() {
    local targets

    targets="$(sed 's|.*/||' "$MOCK_LOG")"
    assert_eq $'htop.answers.json\nhtop.conf' "$targets" "order of the moves"
}

# Tries to record one bad value over an existing entry: __refuse <key> <value> <problem>.
__refuse() {
    local -A record
    local -A answers

    __fill_valid
    record["$1"]="$2"

    run_cmd registry_write htop record answers
    assert_status 1
    assert_eq "[ERR ] [htop] cannot record $1: $3" "$RUN_STDERR"
    assert_file "$REGISTRY/htop.conf" --content "$__VALID"
    assert_eq "htop.conf" "$(ls -A -- "$REGISTRY")"
}

test_values_that_cannot_be_read_back_are_refused() {
    __use_registry
    __put htop.conf "$__VALID"

    __refuse VERSION "a\"b'c" "the value holds both quote characters"
    __refuse PACKAGE $'ok\na"b\'c' "the value holds both quote characters"
    __refuse VERSION $'1\r' "the value holds a carriage return"
    __refuse VERSION $'1\n2' "the value holds a newline"
    __refuse APT_SOURCE $'/etc/one\n/etc/two' "the value holds a newline"
    __refuse APT_KEY $'/etc/one\n/etc/two' "the value holds a newline"
    __refuse VERSION "" "empty value"
    __refuse SOURCE "" "empty value"
    __refuse PACKAGE $'one\n\ntwo' "empty value"
    __refuse PACKAGE $'one\n' "empty value"
    __refuse NAME "Htop" "unknown key"
    __refuse HOLD 0 "the value must be 1"
    __refuse HOLD "" "the value must be 1"
    # A PPA is recorded as APT_SOURCE and APT_KEY (D83).
    __refuse PPA "owner/name" "unknown key"
}

# shellcheck disable=SC2034 # filled and read through namerefs
test_a_hold_is_1_or_absent() {
    local -A record answers loaded

    __use_registry
    __fill_valid
    record[HOLD]=1
    registry_write htop record answers
    registry_load htop loaded
    assert_eq 1 "${loaded[HOLD]}"

    __put htop.conf "$__VALID"$'\nHOLD=0'
    run_cmd registry_load htop loaded
    assert_status 1
    assert_eq "[ERR ] $REGISTRY/htop.conf: HOLD must be 1" "$RUN_STDERR"
}

test_quotes_split_over_two_lines_are_accepted() {
    use_lib core/registry.sh
    local -A record
    # shellcheck disable=SC2034 # read through namerefs
    local -A answers
    local -A loaded

    __fill_valid
    record[PURGE_PATH]=$'a"b\nc\'d'
    registry_write htop record answers
    registry_load htop loaded

    assert_eq $'a"b\nc\'d' "${loaded[PURGE_PATH]}"
}

test_write_needs_the_required_keys() {
    use_lib core/registry.sh
    # shellcheck disable=SC2034 # read through namerefs
    local -A record=([VERSION]=1)
    # shellcheck disable=SC2034 # read through namerefs
    local -A answers=()

    run_cmd registry_write htop record answers

    assert_status 1
    assert_contains "$RUN_STDERR" "cannot record the module without INSTALLED_AT"
    assert_contains "$RUN_STDERR" "cannot record the module without SOURCE"
    assert_contains "$RUN_STDERR" "cannot record the module without STRATEGY"
    assert_no_file "$MP_STATE_DIR"
}

test_write_refuses_a_bad_answer_name() {
    use_lib core/registry.sh
    local -A record
    local -A answers

    __fill_valid
    # shellcheck disable=SC2034 # read through namerefs
    answers=([channel]=code)
    run_cmd registry_write htop record answers

    assert_status 1
    assert_eq "[ERR ] [htop] cannot record an answer named channel" "$RUN_STDERR"
    assert_no_file "$MP_STATE_DIR"
}

test_load_refuses_empty_incomplete_and_broken_files() {
    __use_registry
    # shellcheck disable=SC2034 # filled through a nameref
    local -A loaded

    : > "$REGISTRY/htop.conf"
    run_cmd registry_load htop loaded
    assert_status 1
    assert_contains "$RUN_STDERR" "$REGISTRY/htop.conf: SOURCE is missing"

    __put htop.conf $'INSTALLED_AT=x\nSOURCE=apt'
    run_cmd registry_load htop loaded
    assert_status 1
    assert_eq "[ERR ] $REGISTRY/htop.conf: STRATEGY is missing" "$RUN_STDERR"

    __put htop.conf $'INSTALLED_AT=x\nSOURCE=apt\nSTRATEGY=pipx'
    run_cmd registry_load htop loaded
    assert_status 1
    assert_eq "[ERR ] $REGISTRY/htop.conf: unknown STRATEGY pipx" "$RUN_STDERR"

    __put htop.conf "$__VALID"$'\nFOO=1'
    run_cmd registry_load htop loaded
    assert_status 1
    assert_contains "$RUN_STDERR" "htop.conf:4: unknown key FOO"

    # Broken is not the same as not installed.
    run_cmd registry_exists htop
    assert_status 0
}

test_load_of_an_unrecorded_module_fails() {
    use_lib core/registry.sh
    # shellcheck disable=SC2034 # filled through a nameref
    local -A loaded

    run_cmd registry_load htop loaded

    assert_status 1
    assert_eq "[ERR ] [htop] not in the registry" "$RUN_STDERR"
}

test_broken_answers_are_an_error() {
    __use_registry
    __put htop.conf "$__VALID"
    # shellcheck disable=SC2034 # filled through a nameref
    local -A loaded
    local content

    for content in "" "{" "[]" '"text"' '{"A": 1}' '{"A": null}' '{"": "x"}' '{"a": "x"}' '{"A": "x"} {"B": "y"}' \
        '{"A": "x\u0000y"}'; do
        __put htop.answers.json "$content"
        run_cmd registry_answers htop loaded
        assert_status 1
        assert_eq "[ERR ] $REGISTRY/htop.answers.json: not a JSON object of NAME: \"text\" pairs" "$RUN_STDERR" "$content"
    done

    __put htop.answers.json '{}'
    run_cmd registry_answers htop loaded
    assert_status 0
}

test_answers_without_a_conf_file_are_ignored() {
    __use_registry
    __put htop.answers.json '{"A": "1"}'
    local -A loaded=()
    local -a ids

    registry_answers htop loaded
    registry_ids ids

    assert_eq "0" "${#loaded[@]}"
    assert_eq "0" "${#ids[@]}"
    run_cmd registry_exists htop
    assert_status 1
}

test_ids_lists_valid_names_in_byte_order() {
    __use_registry
    local -a ids=(stale)

    __put b.conf ""
    __put a-b.conf ""
    __put a1.conf ""
    __put a1.answers.json "{}"
    __put Upper.conf ""
    __put .a1.conf.AbC123 ""
    __put notes.txt ""
    mkdir -- "$REGISTRY/folder.conf"
    ln -s -- b.conf "$REGISTRY/link.conf"

    registry_ids ids
    assert_eq "a-b a1 b" "${ids[*]}"

    shopt -s nullglob dotglob
    registry_ids ids
    assert_eq "a-b a1 b" "${ids[*]}"
}

test_ids_without_a_registry_folder_is_empty() {
    use_lib core/registry.sh
    local -a ids=(stale)

    registry_ids ids

    assert_eq "0" "${#ids[@]}"
    assert_no_file "$MP_STATE_DIR"
}

test_delete_removes_only_that_module() {
    __use_registry
    __put htop.conf "$__VALID"
    __put htop.answers.json "{}"
    __put htop-extra.conf "$__VALID"

    registry_delete htop
    assert_eq "htop-extra.conf" "$(ls -A -- "$REGISTRY")"

    run_cmd registry_delete htop
    assert_status 0
}

test_invalid_id_never_becomes_a_path() {
    __use_registry
    printf '%s\n' "$__VALID" > "$MP_STATE_DIR/x.conf"
    local -A record
    # shellcheck disable=SC2034 # read through namerefs
    local -A answers

    __fill_valid

    run_cmd registry_exists ../x
    assert_status 1
    assert_eq "" "$RUN_STDERR"

    run_cmd registry_load ../x record
    assert_status 1
    assert_eq "[ERR ] invalid module ID: ../x" "$RUN_STDERR"

    run_cmd registry_answers ../x answers
    assert_status 1

    run_cmd registry_write ../y record answers
    assert_status 1
    assert_no_file "$MP_STATE_DIR/y.conf"

    run_cmd registry_delete ../x
    assert_status 1
    assert_file "$MP_STATE_DIR/x.conf"
}

test_files_of_a_module_are_recorded() {
    __use_registry
    local -A record
    local -A answers
    local -A loaded

    __fill_valid
    record[INSTALL_PATH]=/opt/yq
    record[LINK]=$'/bin/yq\n/bin/yq2'
    record[DESKTOP]=/menu/mp-yq.desktop
    record[FILE]=$'/etc/yq\n/etc/yq2'
    registry_write yq record answers

    assert_eq 'INSTALL_PATH="/opt/yq"
LINK="/bin/yq"
LINK="/bin/yq2"
DESKTOP="/menu/mp-yq.desktop"
FILE="/etc/yq"
FILE="/etc/yq2"' "$(grep -E 'PATH|LINK|DESKTOP|FILE' "$REGISTRY/yq.conf")"
    registry_load yq loaded
    assert_eq $'/bin/yq\n/bin/yq2' "${loaded[LINK]}"
    assert_eq /menu/mp-yq.desktop "${loaded[DESKTOP]}"
    assert_eq $'/etc/yq\n/etc/yq2' "${loaded[FILE]}"
}

test_the_install_folder_is_the_recorded_one() {
    __use_registry
    local folder=""
    local path

    registry_install_dir yq folder
    assert_eq "$MP_INSTALL_DIR" "$folder" "not recorded"

    # Such as a package.
    __put yq.conf "$__VALID"
    registry_install_dir yq folder
    assert_eq "$MP_INSTALL_DIR" "$folder" "without a folder"

    __put yq.conf "$__VALID"$'\nINSTALL_PATH="/data/my apps/yq"'
    registry_install_dir yq folder
    assert_eq "/data/my apps" "$folder" "recorded"

    for path in /data/other data/yq /data/../yq /yq/; do
        __put yq.conf "$__VALID"$'\n'"INSTALL_PATH=$path"
        run_cmd registry_install_dir yq folder
        assert_status 1
        assert_eq "[ERR ] [yq] the recorded INSTALL_PATH is not a folder of this module: $path" "$RUN_STDERR"
    done
}

test_missing_state_directory_setting_is_an_error() {
    use_lib core/registry.sh
    unset HOME MP_STATE_DIR
    # shellcheck disable=SC2034 # filled through a nameref
    local -a ids

    run_cmd registry_ids ids

    assert_status 1
    assert_contains "$RUN_STDERR" "HOME is not set"
}

run_tests
