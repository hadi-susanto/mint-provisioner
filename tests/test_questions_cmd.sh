#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# A copy of the questions catalog in the sandbox, for tests that change it.
__copy_catalog() {
    cp -r -- "$HARNESS_TESTS_DIR/fixtures/catalogs/questions" "$SANDBOX/catalog"
    export MP_MODULES="$SANDBOX/catalog/modules"
    export MP_CATEGORIES="$SANDBOX/catalog/categories"
}

# Makes nerd-font's choices.sh log each run before the given command: __spy_choices <command>.
# shellcheck disable=SC2016 # expanded by the hook
__spy_choices() {
    printf '#!/usr/bin/env bash\nset -euo pipefail\necho "$1" >> %q\n%s\n' "$SANDBOX/runs" "$1" \
        > "$MP_MODULES/nerd-font/choices.sh"
}

# Records a module with these answers: __record <id> <json>.
__record() {
    mkdir -p -- "$MP_STATE_DIR/registry"
    printf '%s\n' VERSION=1 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=native STRATEGY=package "PACKAGE=$1" \
        > "$MP_STATE_DIR/registry/$1.conf"
    printf '%s\n' "$2" > "$MP_STATE_DIR/registry/$1.answers.json"
}

# Checks what a jq filter gives for the last --json output, in compact form: __assert_json <filter> <expected>.
__assert_json() {
    assert_eq "$2" "$(jq -c "$1" <<< "$RUN_STDOUT")" "$1"
}

# Prints the DEFAULT cell of a question in the last table: __cell <NAME>.
__cell() {
    awk -v name="$1" '$2 == name { print $4 }' <<< "$RUN_STDOUT"
}

test_table_shows_every_type_in_argument_order() {
    local expected

    use_catalog questions
    printf -v expected '%s\n' \
        "ID            QUESTION       TYPE     DEFAULT  PROMPT" \
        "vscode        CHANNEL        choice   code     Which channel?" \
        "mysql-server  CHANNEL        choice   lts      Which version?" \
        "mysql-server  CUSTOM_PORT    confirm  0        Use a port other than 3306?" \
        "mysql-server  PORT           number   3306     Port" \
        "mysql-server  DATA_DIR       text     -        Data directory" \
        "mysql-server  TOOLS          multi    -        Extra tools" \
        "mysql-server  ROOT_PASSWORD  secret   -        Root password"

    mp_run questions code htop mysql-server vscode

    assert_status 0
    assert_eq "${expected%$'\n'}" "$RUN_STDOUT"
    assert_eq "" "$RUN_STDERR"
}

test_modules_without_questions() {
    use_catalog questions

    mp_run questions htop
    assert_status 0
    assert_eq "ID  QUESTION  TYPE  DEFAULT  PROMPT" "$RUN_STDOUT"

    mp_run questions htop --json
    assert_status 0
    assert_eq "" "$RUN_STDERR"
    __assert_json . '{"modules":[{"id":"htop","questions":[]}]}'
}

test_json_keeps_the_questions_as_written() {
    local file

    use_catalog questions
    file="$MP_MODULES/mysql-server/questions.json"

    mp_run questions mysql-server code --json

    assert_status 0
    assert_eq "" "$RUN_STDERR"
    __assert_json '[.modules[].id]' '["mysql-server","vscode"]'
    __assert_json '.modules[0].questions' "$(jq -c .questions "$file")"
    __assert_json '.modules[0].questions[2].when' '{"CUSTOM_PORT":true}'
    __assert_json '.modules[0].questions[3] | has("default")' false
    __assert_json '.modules[0].questions[5] | has("default")' false
}

test_json_defaults_have_the_type_of_the_question() {
    use_catalog questions

    mp_run questions mysql-server --json --set mysql-server.channel=innovation --set mysql-server.custom_port=yes \
        --set mysql-server.port=3307 --set mysql-server.data_dir=/data --set mysql-server.tools=shell,router

    assert_status 0
    __assert_json '[.modules[0].questions[].default]' '["innovation",true,3307,"/data",["shell","router"],null]'
}

test_defaults_come_from_set_then_file_then_registry() {
    use_catalog questions
    __record mysql-server '{"CHANNEL":"innovation","DATA_DIR":"/recorded","TOOLS":"shell"}'
    printf '{"mysql-server": {"DATA_DIR": "/file", "TOOLS": ["router"]}, "other": {"X": 1}}\n' > answers.json

    mp_run questions mysql-server --set mysql-server.tools= --answers answers.json

    assert_status 0
    assert_eq innovation "$(__cell CHANNEL)"
    assert_eq /file "$(__cell DATA_DIR)"
    assert_eq - "$(__cell TOOLS)"

    mp_run questions mysql-server --set mysql-server.tools= --json
    __assert_json '.modules[0].questions[4].default' '[]'

    mp_run questions mysql-server --set mysql-server.data_dir=/one --set mysql-server.data_dir=/two
    assert_eq /two "$(__cell DATA_DIR)"
}

test_skipped_question_shows_its_own_default() {
    use_catalog questions
    __record mysql-server '{"CUSTOM_PORT":"0","PORT":"4000"}'

    mp_run questions mysql-server --json

    assert_status 0
    __assert_json '.modules[0].questions[2].default' 3306
}

test_control_characters_do_not_shift_the_columns() {
    use_catalog questions

    mp_run questions mysql-server --set $'mysql-server.data_dir=/a\tb'
    assert_status 0
    assert_contains "$RUN_STDOUT" "text     /a b     Data directory"

    mp_run questions mysql-server --json --set $'mysql-server.data_dir=/a\tb'
    __assert_json '.modules[0].questions[3].default' '"/a\tb"'
}

test_table_runs_choices_only_to_check_an_answer() {
    __copy_catalog
    # shellcheck disable=SC2016 # expanded by the hook
    __spy_choices 'cat -- "$MP_MODULE_DIR/families.txt"'

    mp_run questions nerd-font
    assert_status 0
    assert_eq Hack "$(__cell FAMILY)"
    assert_no_file "$SANDBOX/runs"

    mp_run questions nerd-font --set nerd-font.family=Meslo
    assert_status 0
    assert_eq Meslo "$(__cell FAMILY)"
    assert_file "$SANDBOX/runs" --content FAMILY
}

test_json_lists_the_choices_of_choices_sh() {
    __copy_catalog
    # shellcheck disable=SC2016 # expanded by the hook
    __spy_choices 'cat -- "$MP_MODULE_DIR/families.txt"'

    mp_run questions nerd-font --json --set nerd-font.family=Meslo

    assert_status 0
    __assert_json '.modules[0].questions[1].choices[1]' '{"value":"FiraCode","label":"Fira Code"}'
    __assert_json '.modules[0].questions[1].choices == .modules[0].questions[2].choices' true
    __assert_json '.modules[0].questions[0] | has("choices")' false
    __assert_json '[.modules[0].questions[].default]' '[false,"Meslo",["Hack","FiraCode"]]'
    assert_eq $'FAMILY\nEXTRA' "$(< "$SANDBOX/runs")" "each question once, also the skipped one"
    assert_eq "" "$(find "$TMPDIR" -name 'mp-*')" "work directories are deleted"
}

test_default_that_is_no_longer_a_choice_is_left_out() {
    __copy_catalog
    __record nerd-font '{"MORE":"1","FAMILY":"Gone","EXTRA":"Hack,Gone"}'

    mp_run questions nerd-font --json
    assert_status 0
    __assert_json '[.modules[0].questions[] | has("default")]' '[true,false,false]'
    assert_contains "$RUN_STDERR" "[WARN] [nerd-font] FAMILY has no default: Gone is not among the choices any more"
    assert_contains "$RUN_STDERR" "[WARN] [nerd-font] EXTRA has no default: Hack,Gone is not among the choices any more"

    mp_run questions nerd-font
    assert_status 0
    assert_eq Gone "$(__cell FAMILY)"
}

test_failing_choices_leave_the_module_out() {
    __copy_catalog
    __spy_choices 'exit 3'

    mp_run questions nerd-font code --json
    assert_status 1
    __assert_json '[.modules[].id]' '["vscode"]'
    assert_contains "$RUN_STDERR" "[nerd-font] choices.sh FAMILY failed with status 3"

    mp_run questions nerd-font --json
    assert_status 1
    __assert_json . '{"modules":[]}'
}

test_answer_that_cannot_be_checked_ends_the_command_once() {
    __copy_catalog
    __spy_choices 'exit 3'

    mp_run questions nerd-font code --json --set nerd-font.family=Hack

    assert_status 1
    assert_eq "" "$RUN_STDOUT"
    assert_file "$SANDBOX/runs" --content FAMILY
}

test_targets_that_fail_are_left_out() {
    __copy_catalog
    printf '{\n' > "$MP_MODULES/mysql-server/questions.json"
    printf 'PURGE_PATH=".config/{CHANEL}"\n' >> "$MP_MODULES/vscode/module.conf"
    printf 'BOGUS=1\n' >> "$MP_MODULES/htop/module.conf"

    mp_run questions mysql-server vscode htop nerd-font
    assert_status 1
    assert_eq 4 "$(wc -l <<< "$RUN_STDOUT")"
    assert_eq Hack "$(__cell FAMILY)"
    assert_contains "$RUN_STDERR" "[mysql-server] questions.json: not valid JSON"
    assert_contains "$RUN_STDERR" "[vscode] module.conf: PURGE_PATH: {CHANEL} is not a question of the module"
    assert_contains "$RUN_STDERR" "BOGUS"

    mp_run questions mysql-server --json
    assert_status 1
    __assert_json . '{"modules":[]}'
}

test_broken_recorded_answers_leave_the_module_out() {
    use_catalog questions
    __record mysql-server '{'

    mp_run questions mysql-server code

    assert_status 1
    assert_eq code "$(__cell CHANNEL)"
    assert_not_contains "$RUN_STDOUT" mysql-server
    assert_contains "$RUN_STDERR" "mysql-server.answers.json: not a JSON object"
}

test_answers_for_a_target_that_did_not_load() {
    __copy_catalog
    printf '{\n' > "$MP_MODULES/mysql-server/questions.json"
    printf '{"mysql-server": {"PORT": 3307}, "vscode": {"CHANNEL": "code-insiders"}}\n' > answers.json

    mp_run questions mysql-server code --answers answers.json
    assert_status 1
    assert_eq code-insiders "$(__cell CHANNEL)"

    mp_run questions mysql-server code --set mysql-server.port=3307
    assert_status 2
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "[mysql-server] questions.json: not valid JSON"
}

test_wrong_answers_print_nothing_and_exit_2() {
    local text

    use_catalog questions

    for text in vscode.channel=beta vscode.nope=1 htop.x=1 vscode mysql-server.port= \
        mysql-server.root_password=secret; do
        mp_run questions vscode mysql-server --set "$text"

        assert_status 2
        assert_eq "" "$RUN_STDOUT" "$text"
        assert_contains "$RUN_STDERR" "[ERR ] --set" "$text"
    done

    mp_run questions vscode --answers missing.json
    assert_status 2
    assert_contains "$RUN_STDERR" "--answers missing.json: cannot read"
}

test_usage_errors_exit_2() {
    use_catalog questions

    mp_run questions
    assert_status 2
    assert_contains "$RUN_STDERR" "No module given"

    mp_run questions htop nope
    assert_status 2
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "module not found: nope"

    mp_run questions htop --bogus
    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown option: --bogus"

    mp_run questions htop --set
    assert_status 2
    assert_contains "$RUN_STDERR" "Option --set needs a value"

    mp_run questions htop --answers --json
    assert_status 2
    assert_contains "$RUN_STDERR" "Option --answers needs a value"

    mp_run questions htop --answers a --answers b
    assert_status 2
    assert_contains "$RUN_STDERR" "Option --answers is given twice"

    mp_run questions mysql-server --set-file mysql-server.root_password=pw.txt
    assert_status 2
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "Option --set-file is not used by 'mp questions', which never shows secrets"
}

test_json_needs_jq() {
    use_catalog questions
    mock_missing jq

    mp_run questions htop --json
    assert_status 1
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "jq is not installed; it is needed for --json"

    mp_run questions htop
    assert_status 0
}

test_never_prompts_and_changes_nothing() {
    use_catalog questions

    run_tty "" "$HARNESS_REPO_DIR/mp" questions mysql-server --json

    assert_status 0
    assert_contains "$RUN_STDOUT" '"ROOT_PASSWORD"'
    assert_no_file "$MP_STATE_DIR"
    assert_mock_log ""
}

run_tests
