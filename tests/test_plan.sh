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

# Makes dpkg know no package, so none is on hold. For the modules that are not installed.
__no_packages() {
    mock_reply dpkg-query 1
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

# shellcheck disable=SC2016 # expanded by the hook
test_installed_sh_gets_no_answers_and_prints_to_stderr() {
    __copy_catalog questions
    __no_packages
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
    __no_packages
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
    __no_packages
    printf 'correct horse battery\n' > pw.txt

    mp_run plan mysql-server --set $'mysql-server.data_dir=/a\tb' --set-file mysql-server.root_password=pw.txt

    assert_status 0
    assert_contains "$RUN_STDOUT" "DATA_DIR=/a b, TOOLS=, ROOT_PASSWORD=***"
    assert_not_contains "$RUN_STDOUT$RUN_STDERR" "horse"
}

test_skipped_question_without_a_default_is_not_shown() {
    __copy_catalog questions
    __no_packages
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
    __no_packages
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

test_a_changed_strategy_is_refused_unless_skipped() {
    __copy_catalog questions
    __no_packages
    __record htop archive

    # Recorded, but not detected any more.
    __installed_sh htop 'exit 1'
    mp_run plan htop vscode --porcelain
    assert_status 1
    assert_eq $'vscode\tinstall\tnative\tpackage\t{"CHANNEL":"code"}' "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "'mp remove htop', then 'mp install htop'"

    __installed_sh htop 'exit 0'
    mp_run plan htop --force --porcelain
    assert_status 1
    assert_contains "$RUN_STDERR" "'mp remove htop', then 'mp install htop'"

    mp_run plan htop --porcelain
    assert_status 0
    assert_eq $'htop\tskip\tnative\tpackage\t-' "$RUN_STDOUT"
}

# shellcheck disable=SC2034 # read through namerefs
test_a_refused_module_has_no_action() {
    local -a targets
    local -a invalid
    local -a loaded

    __copy_catalog questions
    __no_packages
    __record htop archive
    __installed_sh htop 'exit 1'
    use_lib core/resolver.sh
    use_lib dispatch/plan.sh
    resolve_targets targets invalid htop vscode
    resolve_load targets invalid loaded

    run_cmd plan_build loaded

    assert_status 1
    assert_eq vscode "${PLAN_IDS[*]}"
    assert_eq "unset install" "${PLAN_ACTION[htop]-unset} ${PLAN_ACTION[vscode]-unset}"
    hook_cleanup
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
    __no_packages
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
    __no_packages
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
    __no_packages

    run_tty "" "$HARNESS_REPO_DIR/mp" plan mysql-server htop

    assert_status 0
    assert_contains "$RUN_STDOUT" "ROOT_PASSWORD=?"
    assert_no_file "$MP_STATE_DIR"
    assert_eq "" "$(grep -v '^dpkg-query -W ' "$MOCK_LOG")"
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
    __no_packages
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

# Found here, and not after the confirmation, also for a module without questions.
test_an_unknown_ubuntu_release_fails_the_module() {
    __copy_catalog questions
    __no_packages
    rm -f -- "$MP_MODULES/htop/questions.json"
    sed -i 's/^SOURCE=.*/SOURCE=apt/' "$MP_MODULES/htop/module.conf"
    printf '%s\n' REPO_KEY_URL=https://example.com/key REPO_URL=https://example.com/apt \
        'REPO_SUITE="{UBUNTU_CODENAME}"' REPO_COMPONENT=main >> "$MP_MODULES/htop/module.conf"
    mkdir -p -- "$SANDBOX/root/etc"
    printf 'ID=debian\n' > "$SANDBOX/root/etc/os-release"

    mp_run plan htop vscode --porcelain
    assert_status 1
    assert_contains "$RUN_STDERR" "[htop] module.conf: REPO_SUITE needs the Ubuntu release"
    assert_eq $'vscode\tinstall\tnative\tpackage\t{"CHANNEL":"code"}' "$RUN_STDOUT"

    printf 'UBUNTU_CODENAME=noble\n' > "$SANDBOX/root/etc/os-release"
    mp_run plan htop --porcelain
    assert_status 0
    assert_eq $'htop\tinstall\tapt\tpackage\t-' "$RUN_STDOUT"
}

test_a_required_key_without_a_value_fails_the_module() {
    local questions='{"questions": [{"name": "MORE", "type": "confirm", "prompt": "More?"%s},
        {"name": "NAME", "type": "text", "prompt": "Name", "when": {"MORE": true}}]}'

    __copy_catalog questions
    __no_packages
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

test_a_module_on_hold_is_refused_unless_skipped() {
    use_catalog questions
    __record htop
    mock_reply dpkg-query 0 --stdout $'installed\t1\n'
    mock_hold htop

    mp_run plan htop --porcelain
    assert_status 0
    assert_eq $'htop\tskip\tnative\tpackage\t-' "$RUN_STDOUT"

    mp_run plan htop vscode --force --porcelain
    assert_status 1
    assert_eq $'vscode\tinstall\tnative\tpackage\t{"CHANNEL":"code"}' "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "[htop] is on hold, so it is not changed; end the hold with: mp unhold htop"

    # Not detected any more, so it would be installed without --force.
    mock_reply dpkg-query 1 --args "*Status-Status* htop"
    mp_run plan htop --porcelain
    assert_status 1
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "mp unhold htop"
}

test_a_package_on_hold_without_mp() {
    use_catalog questions
    mock_reply dpkg 1
    mock_reply dpkg-query 0 --stdout $'installed\t1\n'
    mock_reply apt-cache 0 --stdout $'code:\n  Candidate: 1\n'
    mock_hold code code-insiders

    # The newest version is adopted.
    mp_run plan vscode --porcelain
    assert_status 0
    assert_contains "$RUN_STDOUT" $'vscode\tinstall'

    # The answer decides which package it is.
    mock_reply dpkg-query 1 --args "*Status-Status* code-insiders"
    mp_run plan vscode --set vscode.channel=code-insiders --porcelain
    assert_status 1
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "sudo apt-mark unhold code-insiders"
}

test_plan_never_looks_up_a_release() {
    __copy_catalog basic
    __no_packages
    sed -i 's/^STRATEGY=.*/STRATEGY=deb\nDEB_PACKAGE=maven/; /^\(ARCHIVE_ROOT\|BIN\|KEEP_PATH\|DESKTOP\)/d' \
        "$MP_MODULES/apache-maven/module.conf"

    # curl and aria2c have no reply, so a lookup would fail the test.
    mp_run plan apache-maven --porcelain
    assert_status 0
    assert_eq $'apache-maven\tinstall\tgithub\tdeb\t-' "$RUN_STDOUT"
}

test_an_archive() {
    __copy_catalog basic

    mp_run plan apache-maven --porcelain
    assert_status 0
    assert_eq $'apache-maven\tinstall\tgithub\tarchive\t-' "$RUN_STDOUT"

    mkdir -p -- "$MP_BIN_DIR"
    printf 'mine\n' > "$MP_BIN_DIR/mvn"
    mp_run plan apache-maven --porcelain
    assert_status 1
    assert_contains "$RUN_STDERR" "[apache-maven] $MP_BIN_DIR/mvn exists already"
    assert_mock_log ""
}

test_a_binary_with_a_conflict_or_a_hold() {
    __copy_catalog questions
    mkdir -p -- "$MP_MODULES/yq" "$MP_INSTALL_DIR/yq"
    printf '%s\n' NAME=yq DESCRIPTION=x CATEGORY=dev SOURCE=github STRATEGY=binary REPOSITORY=o/yq ASSET=yq_amd64 \
        BIN=yq > "$MP_MODULES/yq/module.conf"

    mp_run plan yq --porcelain
    assert_status 1
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "[yq] $MP_INSTALL_DIR/yq exists already"

    mkdir -p -- "$MP_STATE_DIR/registry"
    printf '%s\n' VERSION=1.0 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=github STRATEGY=binary HOLD=1 \
        "INSTALL_PATH=$MP_INSTALL_DIR/yq" "LINK=$MP_BIN_DIR/yq" > "$MP_STATE_DIR/registry/yq.conf"
    printf '#!/bin/sh\n' > "$MP_INSTALL_DIR/yq/yq"
    chmod +x -- "$MP_INSTALL_DIR/yq/yq"
    mp_run plan yq --porcelain
    assert_status 0
    assert_eq $'yq\tskip\tgithub\tbinary\t-' "$RUN_STDOUT"
    mp_run plan yq --force --porcelain
    assert_status 1
    assert_contains "$RUN_STDERR" "end the hold with: mp unhold yq"
    assert_mock_log ""
}

run_tests
