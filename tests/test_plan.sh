#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# A copy of a fixture catalog in the sandbox, for tests that change it: __copy_catalog <name>.
__copy_catalog() {
    cp -r -- "$HARNESS_TESTS_DIR/fixtures/catalogs/$1" "$SANDBOX/catalog"
    export MP_MODULES="$SANDBOX/catalog/modules"
    export MP_CATEGORIES="$SANDBOX/catalog/categories"
}

# Records a module as installed, with the package named after it: __record <id> [strategy] [answers_json].
__record() {
    mkdir -p -- "$MP_STATE_DIR/registry"
    printf '%s\n' VERSION=1 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=native "STRATEGY=${2:-package}" "PACKAGE=$1" \
        > "$MP_STATE_DIR/registry/$1.conf"

    if [[ -n "${3:-}" ]]; then
        printf '%s\n' "$3" > "$MP_STATE_DIR/registry/$1.answers.json"
    fi
}

# Gives a module an installed.sh that ends with these lines: __installed_sh <id> <lines>.
__installed_sh() {
    printf '#!/usr/bin/env bash\nset -euo pipefail\n%s\n' "$2" > "$MP_MODULES/$1/installed.sh"
}

test_detect_uses_the_registry_and_the_packages() {
    use_lib dispatch/plan.sh
    use_catalog basic

    run_cmd plan_detect htop
    assert_status 1
    assert_eq "" "$RUN_STDERR"
    # A package installed outside mp does not count, so dpkg is not asked.
    assert_mock_log ""

    __record htop
    mock_reply dpkg-query 0 --stdout $'installed\t1\n'
    run_cmd plan_detect htop
    assert_status 0

    mock_reply dpkg-query 1
    run_cmd plan_detect htop
    assert_status 1
}

test_detect_errors() {
    use_lib dispatch/plan.sh
    use_catalog basic

    __record htop archive
    run_cmd plan_detect htop
    assert_status 2
    assert_contains "$RUN_STDERR" "[htop] strategy archive is not supported yet"

    printf 'BOGUS\n' > "$MP_STATE_DIR/registry/htop.conf"
    run_cmd plan_detect htop
    assert_status 2
    assert_contains "$RUN_STDERR" "htop.conf"
}

test_installed_sh_replaces_the_registry() {
    local status

    use_lib dispatch/plan.sh
    __copy_catalog basic
    __record htop

    for status in 0 1; do
        __installed_sh htop "exit $status"
        run_cmd plan_detect htop
        assert_status "$status"
        assert_eq "" "$RUN_STDERR"
    done

    __installed_sh htop 'exit 3'
    run_cmd plan_detect htop
    assert_status 2
    assert_eq "[ERR ] [htop] installed.sh failed with status 3" "$RUN_STDERR"
}

# shellcheck disable=SC2016 # expanded by the hook
test_installed_sh_gets_no_answers_and_prints_to_stderr() {
    __copy_catalog questions
    __installed_sh vscode 'echo "action=$MP_ACTION answer=${ANSWER_CHANNEL-unset}"; exit 1'

    mp_run plan vscode --porcelain

    assert_status 0
    assert_eq $'vscode\tinstall\tnative\tpackage\t{"CHANNEL":"code"}' "$RUN_STDOUT"
    assert_eq "action=detect answer=unset" "$RUN_STDERR"
    assert_eq "" "$(find "$TMPDIR" -name 'mp-*')" "work directories are deleted"
}

test_table_shows_every_action() {
    local expected

    use_catalog questions
    __record htop
    mock_reply dpkg-query 0 --stdout $'installed\t1\n'
    printf -v expected '%s\n' \
        "ID            ACTION   SOURCE  STRATEGY  ANSWERS" \
        "vscode        install  native  package   CHANNEL=code" \
        "htop          skip     native  package   -" \
        "mysql-server  install  native  package   CHANNEL=lts, CUSTOM_PORT=0, PORT=3306, DATA_DIR=?, TOOLS=, ROOT_PASSWORD=?"

    mp_run plan code htop mysql-server vscode
    assert_status 0
    assert_eq "${expected%$'\n'}" "$RUN_STDOUT"
    assert_eq "" "$RUN_STDERR"

    mp_run plan htop code --force
    assert_status 0
    assert_eq $'ID      ACTION     SOURCE  STRATEGY  ANSWERS\nhtop    reinstall  native  package   -
vscode  install    native  package   CHANNEL=code' "$RUN_STDOUT"
}

test_porcelain_answers_have_the_type_of_the_question() {
    local answers

    use_catalog questions
    printf 'correct horse battery\n' > pw.txt

    mp_run plan mysql-server htop --porcelain --set mysql-server.custom_port=yes --set mysql-server.port=3307 \
        --set $'mysql-server.data_dir=/a\tb,"c"' --set mysql-server.tools=shell,router \
        --set-file mysql-server.root_password=pw.txt

    assert_status 0
    answers='{"CHANNEL":"lts","CUSTOM_PORT":true,"PORT":3307,"DATA_DIR":"/a\tb,\"c\"","TOOLS":["shell","router"],'
    answers+='"ROOT_PASSWORD":"***"}'
    assert_eq $'mysql-server\tinstall\tnative\tpackage\t'"$answers"$'\nhtop\tinstall\tnative\tpackage\t-' "$RUN_STDOUT"
    assert_not_contains "$RUN_STDOUT$RUN_STDERR" "horse"
}

test_porcelain_shows_missing_answers_as_null() {
    use_catalog questions

    mp_run plan mysql-server --porcelain

    assert_status 0
    assert_eq '[null,[],null]' \
        "$(cut -f 5 <<< "$RUN_STDOUT" | jq -c '[.DATA_DIR, .TOOLS, .ROOT_PASSWORD]')"
}

test_table_masks_secrets_and_control_characters() {
    use_catalog questions
    printf 'correct horse battery\n' > pw.txt

    mp_run plan mysql-server --set $'mysql-server.data_dir=/a\tb' --set-file mysql-server.root_password=pw.txt

    assert_status 0
    assert_contains "$RUN_STDOUT" "DATA_DIR=/a b, TOOLS=, ROOT_PASSWORD=***"
    assert_not_contains "$RUN_STDOUT$RUN_STDERR" "horse"
}

test_skipped_question_without_a_default_is_not_shown() {
    __copy_catalog questions
    printf '%s\n' '{"questions": [{"name": "MORE", "type": "confirm", "prompt": "More?", "default": false},
        {"name": "NAME", "type": "text", "prompt": "Name", "when": {"MORE": true}}]}' \
        > "$MP_MODULES/htop/questions.json"

    mp_run plan htop --porcelain
    assert_status 0
    assert_eq '{"MORE":false}' "$(cut -f 5 <<< "$RUN_STDOUT")"
}

test_answers_come_from_set_then_file_then_registry() {
    use_catalog questions
    __record vscode package '{"CHANNEL":"code-insiders"}'
    mock_reply dpkg-query 0 --stdout $'installed\t1\n'
    printf '{"vscode": {"CHANNEL": "code"}, "other": {"X": 1}}\n' > answers.json

    mp_run plan vscode --force
    assert_contains "$RUN_STDOUT" "CHANNEL=code-insiders"

    mp_run plan vscode --force --answers answers.json
    assert_not_contains "$RUN_STDOUT" "insiders"

    mp_run plan vscode --force --set code.channel=code-insiders --answers answers.json
    assert_contains "$RUN_STDOUT" "CHANNEL=code-insiders"
}

test_answers_given_for_a_skipped_module_are_a_warning() {
    use_catalog questions
    __record vscode
    mock_reply dpkg-query 0 --stdout $'installed\t1\n'

    mp_run plan vscode mysql-server --set vscode.channel=code-insiders --porcelain
    assert_status 0
    assert_contains "$RUN_STDOUT" $'vscode\tskip\tnative\tpackage\t-'
    assert_eq "[WARN] [vscode] is already installed, so the answers given for it are not used; --force installs it again" \
        "$RUN_STDERR"

    # A skipped module was not resolved, which the table must accept too.
    mp_run plan vscode
    assert_status 0
    assert_contains "$RUN_STDOUT" "vscode  skip    native  package   -"

    mp_run plan vscode mysql-server --set mysql-server.port=4000
    assert_not_contains "$RUN_STDERR" "[vscode]"

    mp_run plan vscode --set vscode.channel=code-insiders --force
    assert_eq "" "$RUN_STDERR"
}

test_targets_that_fail_are_left_out() {
    __copy_catalog questions
    printf 'PACKAGE="{CHANEL}"\n' >> "$MP_MODULES/vscode/module.conf"
    printf 'PURGE_PATH=".config/{CHANEL}"\n' >> "$MP_MODULES/mysql-server/module.conf"
    __installed_sh nerd-font 'exit 7'

    mp_run plan vscode mysql-server nerd-font htop --porcelain

    assert_status 1
    assert_eq $'htop\tinstall\tnative\tpackage\t-' "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "[vscode] module.conf: PACKAGE: {CHANEL} is not a question of the module"
    assert_contains "$RUN_STDERR" "[mysql-server] module.conf: PURGE_PATH: {CHANEL} is not a question of the module"
    assert_contains "$RUN_STDERR" "[nerd-font] installed.sh failed with status 7"
}

test_unsupported_strategy_is_an_error_also_with_installed_sh() {
    __copy_catalog basic

    mp_run plan apache-maven htop --porcelain
    assert_status 1
    assert_eq $'htop\tinstall\tnative\tpackage\t-' "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "[apache-maven] strategy archive is not supported yet"

    __installed_sh apache-maven 'exit 0'
    mp_run plan apache-maven --porcelain
    assert_status 1
    assert_eq "" "$RUN_STDOUT"
}

test_broken_recorded_answers_leave_the_module_out() {
    use_catalog questions
    __record vscode package '{'
    mock_reply dpkg-query 1

    mp_run plan vscode htop --porcelain

    assert_status 1
    assert_eq $'htop\tinstall\tnative\tpackage\t-' "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "vscode.answers.json: not a JSON object"
}

test_answers_for_a_target_that_did_not_load() {
    __copy_catalog questions
    printf '{\n' > "$MP_MODULES/mysql-server/questions.json"
    printf '{"mysql-server": {"PORT": 3307}}\n' > answers.json

    mp_run plan mysql-server htop --answers answers.json --porcelain
    assert_status 1
    assert_contains "$RUN_STDOUT" htop

    mp_run plan mysql-server htop --set mysql-server.port=3307
    assert_status 2
    assert_eq "" "$RUN_STDOUT"
}

test_answer_that_cannot_be_checked_prints_nothing_and_exits_1() {
    __copy_catalog questions
    printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 3\n' > "$MP_MODULES/nerd-font/choices.sh"

    mp_run plan nerd-font htop --set nerd-font.family=Hack
    assert_status 1
    assert_eq "" "$RUN_STDOUT"

    mp_run plan nerd-font htop
    assert_status 0
}

test_usage_errors_exit_2() {
    local line
    local -a form

    use_catalog questions

    for line in "" "--force" "nope htop" "htop --bogus" "htop --set" "htop --set-file --force" \
        "htop --answers a --answers b" "htop --answers missing.json" "vscode --set vscode.channel=beta" \
        "vscode --set-file vscode.channel=x" "mysql-server --set mysql-server.root_password=x"; do
        read -ra form <<< "$line"
        mp_run plan "${form[@]}"

        assert_status 2
        assert_eq "" "$RUN_STDOUT" "mp plan $line"
        assert_contains "$RUN_STDERR" "[ERR ]" "mp plan $line"
    done
}

test_never_prompts_and_changes_nothing() {
    use_catalog questions

    run_tty "" "$HARNESS_REPO_DIR/mp" plan mysql-server htop

    assert_status 0
    assert_contains "$RUN_STDOUT" "ROOT_PASSWORD=?"
    assert_no_file "$MP_STATE_DIR"
    assert_mock_log ""
}

# Builds the plan of all given modules with --ask on a pseudo-terminal: __plan_ask <steps_name> <set> <id>...
__plan_ask() {
    local ask_steps_name="$1"
    shift

    use_lib dispatch/plan.sh
    cat > "$SANDBOX/plan.sh" <<'EOF'
set -euo pipefail
source "$MP_LIB/core/resolver.sh"
source "$MP_LIB/core/answers.sh"
source "$MP_LIB/dispatch/plan.sh"
trap hook_cleanup EXIT
resolve_targets ids invalid "${@:2}"
resolve_load ids invalid loaded
if [[ -n "$1" ]]; then
    answers_read_set "$1" ids
fi
status=0
plan_build loaded --ask || status=$?
printf 'status=%s\n' "$status"
plan_print
EOF

    run_dialog "$ask_steps_name" bash "$SANDBOX/plan.sh" "$@"
}

test_ask_resolves_once_and_uses_an_answer_that_a_prompt_makes_needed() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Other port?" $'y\n')

    __copy_catalog questions
    printf '%s\n' '{"questions": [{"name": "MORE", "type": "confirm", "prompt": "Other port?", "default": false},
        {"name": "PORT", "type": "number", "prompt": "Port", "default": 3306, "when": {"MORE": true}}]}' \
        > "$MP_MODULES/htop/questions.json"
    __plan_ask steps htop.port=3307 htop

    assert_status 0
    assert_contains "$RUN_STDOUT" "status=0"
    assert_contains "$RUN_STDOUT" "MORE=1, PORT=3307"
    assert_not_contains "$RUN_STDOUT" "[WARN]"
}

test_ask_stops_before_the_first_question_when_a_detection_fails() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=()

    __copy_catalog questions
    __installed_sh htop 'exit 7'
    __installed_sh nerd-font 'exit 8'
    __plan_ask steps "" vscode htop nerd-font

    assert_contains "$RUN_STDOUT" "[htop] installed.sh failed with status 7"
    assert_contains "$RUN_STDOUT" "[nerd-font] installed.sh failed with status 8"
    assert_contains "$RUN_STDOUT" "status=1"
    assert_not_contains "$RUN_STDOUT" "Number"
}

test_a_required_key_without_a_value_fails_the_module() {
    local questions='{"questions": [{"name": "MORE", "type": "confirm", "prompt": "More?"%s},
        {"name": "NAME", "type": "text", "prompt": "Name", "when": {"MORE": true}}]}'

    __copy_catalog questions
    sed -i 's/^PACKAGE=.*/PACKAGE="{NAME}"/' "$MP_MODULES/htop/module.conf"
    # shellcheck disable=SC2059 # a format
    printf "$questions" ', "default": false' > "$MP_MODULES/htop/questions.json"

    mp_run plan htop vscode --porcelain
    assert_status 1
    assert_contains "$RUN_STDERR" "[htop] module.conf: no PACKAGE is left"
    assert_eq $'vscode\tinstall\tnative\tpackage\t{"CHANNEL":"code"}' "$RUN_STDOUT"

    # While an answer is missing, nobody knows.
    # shellcheck disable=SC2059 # a format
    printf "$questions" "" > "$MP_MODULES/htop/questions.json"
    mp_run plan htop --porcelain
    assert_status 0
    assert_eq $'htop\tinstall\tnative\tpackage\t{"MORE":null}' "$RUN_STDOUT"
}

run_tests
