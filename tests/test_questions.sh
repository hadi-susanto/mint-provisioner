#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Writes modules/app/questions.json with the given list items: __questions <json>.
__questions() {
    mkdir -p -- "$MP_MODULES/app"
    printf '{"questions": [%s]}\n' "$1" > "$MP_MODULES/app/questions.json"
}

# Writes a choices.sh with the given body for the module app.
__choices_hook() {
    mkdir -p -- "$MP_MODULES/app"
    printf '#!/usr/bin/env bash\nset -euo pipefail\n%s\n' "$1" > "$MP_MODULES/app/choices.sh"
}

# Expects one question to be refused with exactly this error: __assert_refused <json> <message>.
__assert_refused() {
    __questions "$1"
    run_cmd questions_load app

    assert_status 1
    assert_eq "[ERR ] [app] questions.json: $2" "$RUN_STDERR"
}

# Expects an answer to be refused with this reason: __assert_answer_refused <NAME> <value> <problem>.
__assert_answer_refused() {
    local problem=""

    if questions_check_answer app "$1" "$2" problem; then
        printf 'accepted: %s=%s\n' "$1" "$2" >&2

        return 1
    fi

    assert_eq "$3" "$problem"
}

readonly __EVERY_TYPE='
    { "name": "CHANNEL", "type": "choice", "prompt": "Channel?", "default": "code",
      "choices": [ { "value": "code", "label": "Stable, \"best\"" }, { "value": "code-insiders", "label": "Insiders" } ] },
    { "name": "CUSTOM_PORT", "type": "confirm", "prompt": "Other port?", "default": false },
    { "name": "PORT", "type": "number", "prompt": "Port", "min": 1024, "max": 65535, "default": 3306,
      "when": { "CUSTOM_PORT": true, "CHANNEL": "code" } },
    { "name": "DATA_DIR", "type": "text", "prompt": "Données", "pattern": "^/[a-z]+$", "min": 2,
      "max": 10 },
    { "name": "PASSWORD", "type": "secret", "prompt": "Password", "min": 12 },
    { "name": "TOOLS", "type": "multi", "prompt": "Tools", "min": 0, "max": 2, "default": ["shell", "bench"],
      "choices": [ { "value": "shell", "label": "S" }, { "value": "bench", "label": "B" },
        { "value": "router", "label": "R" } ] }'

test_every_type_loads() {
    use_lib core/questions.sh
    __questions "$__EVERY_TYPE"
    questions_load app

    assert_eq $'CHANNEL\nCUSTOM_PORT\nPORT\nDATA_DIR\nPASSWORD\nTOOLS' "${QUESTION_NAMES[app]}"
    assert_eq number "${QUESTION_TYPE[app.PORT]}"
    assert_eq "Données" "${QUESTION_PROMPT[app.DATA_DIR]}"
    assert_eq $'code\tStable, "best"\ncode-insiders\tInsiders' "${QUESTION_CHOICES[app.CHANNEL]}"
    assert_eq code "${QUESTION_DEFAULT[app.CHANNEL]}"
    assert_eq 0 "${QUESTION_DEFAULT[app.CUSTOM_PORT]}"
    assert_eq 3306 "${QUESTION_DEFAULT[app.PORT]}"
    assert_eq "shell,bench" "${QUESTION_DEFAULT[app.TOOLS]}"
    assert_eq unset "${QUESTION_DEFAULT[app.DATA_DIR]-unset}"
    assert_eq $'CUSTOM_PORT\t1\nCHANNEL\tcode' "${QUESTION_WHEN[app.PORT]}"
    assert_eq unset "${QUESTION_WHEN[app.CHANNEL]-unset}"
    assert_eq $'min\t1024\nmax\t65535' "${QUESTION_LIMITS[app.PORT]}"
    assert_eq $'min\t2\nmax\t10\npattern\t^/[a-z]+$' "${QUESTION_LIMITS[app.DATA_DIR]}"
    assert_eq unset "${QUESTION_LIMITS[app.CHANNEL]-unset}"
}

test_keys_may_be_in_any_order() {
    use_lib core/questions.sh
    __questions '{ "default": "x", "prompt": "First", "type": "text", "name": "A" },
        { "when": { "A": "x" }, "min": 1, "default": 5, "prompt": "Second", "type": "number", "name": "B" }'
    questions_load app

    assert_eq $'A\nB' "${QUESTION_NAMES[app]}"
    assert_eq text "${QUESTION_TYPE[app.A]}"
    assert_eq x "${QUESTION_DEFAULT[app.A]}"
    assert_eq unset "${QUESTION_WHEN[app.A]-unset}"
    assert_eq Second "${QUESTION_PROMPT[app.B]}"
    assert_eq 5 "${QUESTION_DEFAULT[app.B]}"
    assert_eq $'A\tx' "${QUESTION_WHEN[app.B]}"
    assert_eq $'min\t1' "${QUESTION_LIMITS[app.B]}"
}

test_module_without_questions_needs_no_jq() {
    use_lib core/questions.sh
    mock_missing jq
    mkdir -- "$MP_MODULES/plain"
    questions_load plain

    assert_eq "" "${QUESTION_NAMES[plain]-unset}"

    __questions "$__EVERY_TYPE"
    run_cmd questions_load app
    assert_status 1
    assert_contains "$RUN_STDERR" "[app] jq is not installed"
}

test_loading_again_replaces_and_keeps_other_modules() {
    use_lib core/questions.sh
    __questions "$__EVERY_TYPE"
    cp -r -- "$MP_MODULES/app" "$MP_MODULES/other"
    questions_load other
    questions_load app
    __questions '{ "name": "ONLY", "type": "text", "prompt": "x" }'
    questions_load app

    assert_eq ONLY "${QUESTION_NAMES[app]}"
    assert_eq unset "${QUESTION_TYPE[app.PORT]-unset}"
    assert_eq number "${QUESTION_TYPE[other.PORT]}"

    __questions '{}'
    run_cmd questions_load app
    questions_load app 2>/dev/null || true
    assert_eq unset "${QUESTION_NAMES[app]-unset}"
}

test_files_that_are_not_a_question_list() {
    use_lib core/questions.sh
    local content

    mkdir -- "$MP_MODULES/app"

    for content in '' '[]' '{}' '{"questions": []}' '{"questions": {}}' '{"questions": [{}], "x": 1}' '{} {}'; do
        printf '%s' "$content" > "$MP_MODULES/app/questions.json"
        run_cmd questions_load app
        assert_status 1
        assert_contains "$RUN_STDERR" '[app] questions.json: must be one object with a "questions" list'
    done

    printf '{"questions": [' > "$MP_MODULES/app/questions.json"
    run_cmd questions_load app
    assert_status 1
    assert_contains "$RUN_STDERR" "[app] questions.json: not valid JSON"

    run_cmd questions_load ../app
    assert_status 1
    assert_contains "$RUN_STDERR" "invalid module ID: ../app"
}

test_every_problem_is_reported() {
    use_lib core/questions.sh
    __questions '{ "name": "lower", "type": "text", "prompt": "" }, 5,
        { "name": "A", "type": "list", "prompt": "x" }, { "name": "A", "type": "text", "prompt": "x" }'
    run_cmd questions_load app

    assert_status 1
    assert_eq '[ERR ] [app] questions.json: lower: name must be capital letters, digits and _, starting with a letter
[ERR ] [app] questions.json: lower: prompt must be one line of text
[ERR ] [app] questions.json: question 2: must be an object
[ERR ] [app] questions.json: A: type must be one of choice, multi, text, number, confirm, secret
[ERR ] [app] questions.json: A: the name is used twice' "$RUN_STDERR"
}

test_common_field_errors() {
    use_lib core/questions.sh

    __assert_refused '{ "name": "VERSION", "type": "text", "prompt": "x" }' "VERSION: the name VERSION is reserved"
    __assert_refused '{ "name": "UBUNTU_CODENAME", "type": "text", "prompt": "x" }' \
        "UBUNTU_CODENAME: the name UBUNTU_CODENAME is reserved"
    __assert_refused '{ "name": "UBUNTU_VERSION", "type": "text", "prompt": "x" }' \
        "UBUNTU_VERSION: the name UBUNTU_VERSION is reserved"
    __assert_refused '{ "name": "A\n", "type": "text", "prompt": "x" }' \
        "question 1: name must be capital letters, digits and _, starting with a letter"
    __assert_refused '{ "name": "A", "type": "text", "prompt": "x\ny" }' "A: prompt must be one line of text"
    __assert_refused '{ "name": "A", "type": "text", "prompt": "x", "defualt": "y" }' \
        'A: unknown field "defualt" for the type text'
    __assert_refused '{ "name": "A", "type": "confirm", "prompt": "x", "min": 1 }' \
        'A: unknown field "min" for the type confirm'
    __assert_refused '{ "name": "A", "type": "secret", "prompt": "x", "default": "y" }' \
        'A: unknown field "default" for the type secret'
}

test_choice_errors() {
    use_lib core/questions.sh
    local before='{ "name": "A", "type": "choice", "prompt": "x", "choices": '

    __assert_refused "$before [] }" "A: choices must be a list with at least one choice"
    __assert_refused "$before [\"a\"] }" "A: a choice must have a value and a label, and nothing else"
    __assert_refused "$before [{ \"value\": \"a,b\", \"label\": \"x\" }] }" \
        "A: a choice value must be one line of text without a comma"
    __assert_refused "$before [{ \"value\": \"\", \"label\": \"x\" }] }" \
        "A: a choice value must be one line of text without a comma"
    __assert_refused "$before [{ \"value\": \"a\", \"label\": \"x\\ty\" }] }" "A: a choice label must be one line of text"
    __assert_refused "$before [{ \"value\": \"a\", \"label\": \"x\" }, { \"value\": \"a\", \"label\": \"y\" }] }" \
        'A: choice "a" is listed twice'
}

test_limit_and_pattern_errors() {
    use_lib core/questions.sh
    local number='{ "name": "A", "type": "number", "prompt": "x"'
    local text='{ "name": "A", "type": "text", "prompt": "x"'

    __assert_refused "$number, \"min\": 1.5 }" "A: min must be a whole number"
    __assert_refused "$number, \"max\": \"9\" }" "A: max must be a whole number"
    __assert_refused "$number, \"min\": 5, \"max\": 4 }" "A: min is greater than max"
    __assert_refused "$text, \"min\": -1 }" "A: min must be a whole number, 0 or more"
    __assert_refused "$text, \"min\": 3, \"max\": 2 }" "A: min is greater than max"
    __assert_refused "$text, \"pattern\": \"^(/\" }" "A: pattern is not a valid regular expression"
    __assert_refused "$text, \"pattern\": 5 }" "A: pattern must be one line of text"
}

test_default_must_be_a_valid_answer() {
    use_lib core/questions.sh

    __assert_refused '{ "name": "A", "type": "number", "prompt": "x", "default": 3.5 }' \
        "A: default must be a whole number"
    __assert_refused '{ "name": "A", "type": "number", "prompt": "x", "default": 5, "max": 4 }' \
        "A: default must be at most 4"
    __assert_refused '{ "name": "A", "type": "confirm", "prompt": "x", "default": "yes" }' \
        "A: default must be true or false"
    __assert_refused '{ "name": "A", "type": "text", "prompt": "x", "default": "" }' "A: default must be one line of text"
    __assert_refused '{ "name": "A", "type": "text", "prompt": "x", "default": "a", "pattern": "^/" }' \
        "A: default must match ^/"
    __assert_refused '{ "name": "A", "type": "multi", "prompt": "x", "default": "a" }' \
        "A: default must be a list of choice values"
    __assert_refused '{ "name": "A", "type": "choice", "prompt": "x", "default": "b",
        "choices": [{ "value": "a", "label": "x" }] }' "A: default must be one of: a"
}

test_when_errors() {
    use_lib core/questions.sh
    local first='{ "name": "A", "type": "confirm", "prompt": "x" },
        { "name": "S", "type": "secret", "prompt": "x" },
        { "name": "C", "type": "choice", "prompt": "x", "choices": [{ "value": "a", "label": "x" }] },'
    local before='{ "name": "B", "type": "text", "prompt": "x", "when": '

    __assert_refused "$first $before {} }" "B: when must be an object with at least one question name"
    __assert_refused "$first $before { \"B\": \"x\" } }" 'B: when names "B", which is not an earlier question'
    __assert_refused "$first $before { \"A\": \"yes\" } }" "B: when: A must be true or false"
    __assert_refused "$first $before { \"S\": \"x\" } }" "B: when cannot depend on S, a secret"
    __assert_refused "$first $before { \"C\": \"b\" } }" 'B: when: "b" is not a choice of C'
}

test_answers_are_checked() {
    use_lib core/questions.sh
    local problem
    local answer

    __questions "$__EVERY_TYPE"
    questions_load app

    for answer in CHANNEL=code CUSTOM_PORT=1 PORT=1024 PORT=65535 DATA_DIR=/data TOOLS= TOOLS=router,shell \
        PASSWORD='with spaces, "quotes"'; do
        questions_check_answer app "${answer%%=*}" "${answer#*=}" problem
    done

    __assert_answer_refused CHANNEL cod "must be one of: code, code-insiders"
    __assert_answer_refused CHANNEL "" "must not be empty"
    __assert_answer_refused CUSTOM_PORT yes "must be yes or no"
    __assert_answer_refused PORT 1023 "must be at least 1024"
    __assert_answer_refused PORT 65536 "must be at most 65535"

    for answer in 3306.0 1e3 abc 03306 +5 "3306 " 99999999999999999999; do
        __assert_answer_refused PORT "$answer" "must be a whole number"
    done

    __assert_answer_refused DATA_DIR /data/x "must match ^/[a-z]+$"
    __assert_answer_refused DATA_DIR / "must have at least 2 characters"
    __assert_answer_refused DATA_DIR /datadatadata "must have at most 10 characters"
    __assert_answer_refused DATA_DIR $'/data\nx' "must be a single line"
    __assert_answer_refused DATA_DIR $'/data\r' "must be a single line"
    __assert_answer_refused PASSWORD short "must have at least 12 characters"
    __assert_answer_refused TOOLS shell,x "must be a comma-separated list of: shell, bench, router"
    __assert_answer_refused TOOLS shell,shell "must not name a choice twice"
    __assert_answer_refused TOOLS shell, "must not hold an empty item"
    __assert_answer_refused TOOLS , "must not hold an empty item"
    __assert_answer_refused TOOLS shell,bench,router "allows at most 2 choices"
}

test_choices_hook_runs_once() {
    use_lib core/questions.sh
    local problem

    __questions '{ "name": "FAMILIES", "type": "multi", "prompt": "x", "min": 1, "default": ["Gone"] }'
    # shellcheck disable=SC2016 # expanded by the hook
    __choices_hook 'echo run >> "$HOME/runs"; printf "FiraCode\t%s for %s\nHack\tHack\n" "$1" "$MP_ACTION"'
    questions_load app
    assert_eq unset "${QUESTION_CHOICES[app.FAMILIES]-unset}"
    questions_check_answer app FAMILIES Unknown problem
    __assert_answer_refused FAMILIES "" "needs at least 1 choices"

    questions_choices app FAMILIES
    questions_choices app FAMILIES

    assert_eq $'FiraCode\tFAMILIES for choices\nHack\tHack' "${QUESTION_CHOICES[app.FAMILIES]}"
    assert_file "$HOME/runs" --content run
    __assert_answer_refused FAMILIES FiraCod "must be a comma-separated list of: FiraCode, Hack"
    questions_check_answer app FAMILIES Gone problem --recorded
    run_cmd questions_check_answer app FAMILIES Gone problem --unknown
    assert_status 2
}

test_static_choices_run_no_hook() {
    use_lib core/questions.sh

    __questions "$__EVERY_TYPE"
    __choices_hook 'exit 1'
    questions_load app
    questions_choices app CHANNEL
}

test_choices_hook_failures() {
    use_lib core/questions.sh

    __questions '{ "name": "A", "type": "choice", "prompt": "x" }'
    questions_load app
    run_cmd questions_choices app A
    assert_status 1
    assert_contains "$RUN_STDERR" "[app] A has no choices and the module has no choices.sh"

    __choices_hook 'printf "a\tb\n"; exit 3'
    run_cmd questions_choices app A
    assert_status 1
    assert_contains "$RUN_STDERR" "[app] choices.sh A failed with status 3"

    __choices_hook 'true'
    run_cmd questions_choices app A
    assert_status 1
    assert_contains "$RUN_STDERR" "[app] choices.sh A: printed no choices"

    __choices_hook 'printf "a\tb\nplain\n"'
    run_cmd questions_choices app A
    assert_status 1
    assert_contains "$RUN_STDERR" "[app] choices.sh A: not a value<TAB>label line: plain"

    __choices_hook 'printf "a\tb\na\tc\n"'
    run_cmd questions_choices app A
    assert_status 1
    assert_contains "$RUN_STDERR" "[app] choices.sh A: printed the value a twice"
}

test_choices_hook_stops_after_ten_seconds() {
    use_lib core/questions.sh

    __questions '{ "name": "A", "type": "choice", "prompt": "x" }'
    __choices_hook 'true'
    questions_load app
    mock_reply timeout 124
    : > "$MOCK_LOG"
    run_cmd questions_choices app A

    assert_status 1
    assert_contains "$RUN_STDERR" "[app] choices.sh A took longer than 10 seconds"
    assert_mock_log "dpkg --print-architecture
timeout --kill-after=2 10 bash $MP_MODULES/app/choices.sh A"
}

test_placeholders() {
    use_lib core/questions.sh
    # shellcheck disable=SC2034 # read through a nameref
    local -A config=(
        [NAME]="App" [PACKAGE]=$'{CHANNEL}\nx-{PORT}-{CHANNEL}' [ASSET]="app-{VERSION}-{CHANNEL}.deb" [ASSET_ARM64]="app-{VERSION}.deb" [SHA256_ASSET_ARM64]="{VERSION}.sha256" [RELEASE_TAG]="v{VERSION}"
        [PURGE_PATH]=".config/{CHANNEL}"
    )

    __questions "$__EVERY_TYPE"
    questions_load app
    questions_check_placeholders app config

    # shellcheck disable=SC2034 # read through a nameref
    config=(
        [NAME]="{CHANNEL}" [PACKAGE]=$'{NOPE}\n{PASSWORD}{TOOLS}' [REPO_URL]="{VERSION}" [REPO_SUITE]="{a,b}"
        [PURGE_PATH]="x{" [PRODUCT]="{CHANNEL}"
    )
    run_cmd questions_check_placeholders app config

    assert_status 1
    assert_eq '[ERR ] [app] module.conf: NAME: "{" is not allowed, because this key is used before any answer is known
[ERR ] [app] module.conf: PACKAGE: {NOPE} is not a question of the module
[ERR ] [app] module.conf: PACKAGE: {PASSWORD} is a secret question, which cannot be a placeholder
[ERR ] [app] module.conf: PACKAGE: {TOOLS} is a multi question, which cannot be a placeholder
[ERR ] [app] module.conf: PRODUCT: "{" is not allowed, because this key is used before any answer is known
[ERR ] [app] module.conf: PURGE_PATH: "{" must start a placeholder such as {CHANNEL}
[ERR ] [app] module.conf: REPO_SUITE: "{" must start a placeholder such as {CHANNEL}
[ERR ] [app] module.conf: REPO_URL: {VERSION} is allowed only in ASSET ASSET_ARM64 SHA256_ASSET SHA256_ASSET_ARM64 ASSET_EXTRA RELEASE_TAG' "$RUN_STDERR"
}

test_placeholders_of_the_ubuntu_release() {
    use_lib core/questions.sh
    # shellcheck disable=SC2034 # read through a nameref
    local -A config
    local key
    local name

    for name in UBUNTU_CODENAME UBUNTU_VERSION; do
        for key in REPO_URL REPO_KEY_URL REPO_SUITE ASSET ASSET_ARM64 SHA256_ASSET SHA256_ASSET_ARM64 ASSET_EXTRA; do
            config=(["$key"]="x-{$name}-{$name}")
            run_cmd questions_check_placeholders app config
            assert_status 0
        done

        for key in PACKAGE REPO_COMPONENT DEB_PACKAGE BIN PURGE_PATH RELEASE_TAG; do
            config=(["$key"]="{$name}")
            run_cmd questions_check_placeholders app config
            assert_status 1
            assert_contains "$RUN_STDERR" "[app] module.conf: $key: {$name} is allowed only in REPO_URL REPO_KEY_URL"
        done
    done
}

test_purge_path_takes_only_a_choice() {
    use_lib core/questions.sh
    # shellcheck disable=SC2034 # read through a nameref
    local -A config=([PURGE_PATH]=$'.config/{CHANNEL}\n.a/{PORT}\n.b/{DATA_DIR}\n.c/{CUSTOM_PORT}\n.d/{PASSWORD}')

    __questions "$__EVERY_TYPE"
    questions_load app
    run_cmd questions_check_placeholders app config

    assert_status 1
    assert_eq "[ERR ] [app] module.conf: PURGE_PATH: {PORT} is a number question, but only a choice can be a placeholder here
[ERR ] [app] module.conf: PURGE_PATH: {DATA_DIR} is a text question, but only a choice can be a placeholder here
[ERR ] [app] module.conf: PURGE_PATH: {CUSTOM_PORT} is a confirm question, but only a choice can be a placeholder here
[ERR ] [app] module.conf: PURGE_PATH: {PASSWORD} is a secret question, which cannot be a placeholder" "$RUN_STDERR"
}

run_tests
