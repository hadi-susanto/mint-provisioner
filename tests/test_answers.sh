#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __MYSQL='{ "questions": [
    { "name": "CUSTOM_PORT", "type": "confirm", "prompt": "Other port?", "default": false },
    { "name": "PORT", "type": "number", "prompt": "Port", "min": 1024, "default": 3306,
      "when": { "CUSTOM_PORT": true } },
    { "name": "SOCKET", "type": "text", "prompt": "Socket", "when": { "PORT": 4000 } },
    { "name": "TOOLS", "type": "multi", "prompt": "Tools", "default": [],
      "choices": [ { "value": "shell", "label": "S" }, { "value": "router", "label": "R" } ] },
    { "name": "SHELL_THEME", "type": "text", "prompt": "Theme", "when": { "TOOLS": "shell" } },
    { "name": "PASSWORD", "type": "secret", "prompt": "Password", "min": 6 } ] }'

readonly __VSCODE='{ "questions": [
    { "name": "CHANNEL", "type": "choice", "prompt": "Channel?", "default": "code",
      "choices": [ { "value": "code", "label": "S" }, { "value": "code-insiders", "label": "I" } ] } ] }'

# Loads two modules, mysql and vscode (alias code), and declares the arrays of a command in the calling test.
# shellcheck disable=SC2034 # the arrays are read through namerefs
__setup() {
    use_lib core/answers.sh
    mkdir -p -- "$MP_MODULES/mysql" "$MP_MODULES/vscode"
    printf '%s\n' "$__MYSQL" > "$MP_MODULES/mysql/questions.json"
    printf '%s\n' "$__VSCODE" > "$MP_MODULES/vscode/questions.json"
    questions_load mysql
    questions_load vscode
    MODULE_ALIASES=(["mysql"]="" ["vscode"]=$'code\nvs-code')
    declare -ga targets=(mysql vscode)
    declare -gA given=()
    declare -gA answers=()
    declare -ga missing=()
}

# Records a module with the given answers: __record <id> <NAME> <value>...
__record() {
    local id="$1"
    shift
    # shellcheck disable=SC2034 # read through a nameref
    local -A values=([INSTALLED_AT]=now [SOURCE]=native [STRATEGY]=package)
    local -A recorded=()

    while (( $# > 0 )); do
        recorded["$1"]="$2"
        shift 2
    done

    registry_write "$id" values recorded
}

# Prints an associative array as sorted NAME=value lines.
__print() {
    local -n print_ref="$1"
    local name

    for name in "${!print_ref[@]}"; do
        printf '%s=%s\n' "$name" "${print_ref[$name]}"
    done | sort
}

# Expects a call to fail with this status and one error: __assert_error <status> <message> <command>...
__assert_error() {
    local status="$1"
    local message="$2"
    shift 2

    run_cmd "$@"
    assert_status "$status"
    assert_eq "[ERR ] $message" "$RUN_STDERR"
}

test_defaults_and_missing_answers() {
    __setup
    answers_resolve mysql given answers missing

    assert_eq $'CUSTOM_PORT=0\nPORT=3306\nTOOLS=' "$(__print answers)"
    assert_eq PASSWORD "${missing[*]}"
}

test_module_without_questions() {
    __setup
    mkdir -- "$MP_MODULES/plain"
    questions_load plain
    answers=([STALE]=1)
    answers_resolve plain given answers missing

    assert_eq 0 "${#answers[@]}"
    assert_eq 0 "${#missing[@]}"
}

test_precedence() {
    __setup
    answers_resolve vscode given answers missing
    assert_eq code "${answers[CHANNEL]}"

    __record vscode CHANNEL code-insiders
    answers_resolve vscode given answers missing
    assert_eq code-insiders "${answers[CHANNEL]}"

    printf '{ "vscode": { "CHANNEL": "code" } }' > answers.json
    answers_read_file answers.json targets given
    answers_resolve vscode given answers missing
    assert_eq code "${answers[CHANNEL]}"

    answers_read_set vscode.CHANNEL=code targets given
    answers_read_set vscode.CHANNEL=code-insiders targets given
    answers_resolve vscode given answers missing
    assert_eq code-insiders "${answers[CHANNEL]}"
}

test_file_takes_json_types_and_registry_text() {
    __setup
    printf '{ "mysql": { "CUSTOM_PORT": true, "PORT": 3307, "TOOLS": ["shell", "router"] } }' > native.json
    printf '{ "mysql": { "CUSTOM_PORT": "1", "PORT": "3307", "TOOLS": "shell,router" }, "code": { "channel": "code" } }' \
        > text.json

    answers_read_file native.json targets given
    assert_eq $'mysql.CUSTOM_PORT=1\nmysql.PORT=3307\nmysql.TOOLS=shell,router' "$(__print given)"

    given=()
    answers_read_file text.json targets given
    assert_eq $'mysql.CUSTOM_PORT=1\nmysql.PORT=3307\nmysql.TOOLS=shell,router\nvscode.CHANNEL=code' "$(__print given)"

    given=()
    answers_read_file <(printf '{ "mysql": { "TOOLS": [], "CUSTOM_PORT": false } }') targets given
    assert_eq $'mysql.CUSTOM_PORT=0\nmysql.TOOLS=' "$(__print given)"
}

test_file_skips_modules_that_are_not_targets() {
    __setup
    printf '{ "htop": { "NOPE": 1 }, "Not An ID": 5, "vscode": { "CHANNEL": "code" } }' > answers.json
    run_cmd answers_read_file answers.json targets given
    assert_status 0
    assert_eq "" "$RUN_STDERR"

    answers_read_file answers.json targets given
    assert_eq "vscode.CHANNEL=code" "$(__print given)"
}

test_file_errors_are_all_reported() {
    __setup
    printf '%s' '{ "vscode": 5, "mysql": { "NOPE": "x", "PORT": 80, "CUSTOM_PORT": 1, "SOCKET": null,
        "TOOLS": ["shell,router"], "PASSWORD": "hunter2" } }' > answers.json
    run_cmd answers_read_file answers.json targets given

    assert_status 2
    assert_eq '[ERR ] --answers answers.json: vscode must be an object of NAME: value pairs
[ERR ] --answers: [mysql] has no question NOPE
[ERR ] --answers: [mysql] PORT must be at least 1024
[ERR ] --answers: [mysql] CUSTOM_PORT has the wrong JSON type for a confirm question
[ERR ] --answers: [mysql] SOCKET has the wrong JSON type for a text question
[ERR ] --answers: [mysql] TOOLS has the wrong JSON type for a multi question
[ERR ] --answers: [mysql] PASSWORD is a secret; use --set-file mysql.PASSWORD=<path>' "$RUN_STDERR"
}

test_file_that_is_not_an_object() {
    __setup
    local content

    __assert_error 2 "--answers absent.json: cannot read" answers_read_file absent.json targets given
    __assert_error 2 "--answers $HOME: cannot read" answers_read_file "$HOME" targets given

    for content in '' '[]' '{} {}'; do
        printf '%s' "$content" > answers.json
        __assert_error 2 "--answers answers.json: must be one JSON object of module IDs" \
            answers_read_file answers.json targets given
    done

    printf '{' > answers.json
    run_cmd answers_read_file answers.json targets given
    assert_status 2
}

test_set_accepts_aliases_any_case_and_every_boolean() {
    __setup
    local text

    answers_read_set vs-code.channel=code-insiders targets given
    assert_eq "vscode.CHANNEL=code-insiders" "$(__print given)"

    for text in yes true 1 Yes; do
        given=()
        answers_read_set "mysql.custom_port=$text" targets given
        assert_eq "mysql.CUSTOM_PORT=1" "$(__print given)"
    done

    for text in no false 0; do
        given=()
        answers_read_set "mysql.custom_port=$text" targets given
        assert_eq "mysql.CUSTOM_PORT=0" "$(__print given)"
    done

    given=()
    answers_read_set mysql.socket=a=b.c targets given
    answers_read_set mysql.tools= targets given
    assert_eq $'mysql.SOCKET=a=b.c\nmysql.TOOLS=' "$(__print given)"
}

test_set_errors() {
    __setup
    local text

    for text in mysql.PORT mysql=1 .PORT=1 mysql.=1 a.b.c=1 ""; do
        __assert_error 2 "--set needs <id>.<name>=<value>" answers_read_set "$text" targets given
    done

    __assert_error 2 "--set htop.X: htop is not one of the modules of this command" \
        answers_read_set htop.X=1 targets given
    __assert_error 2 "--set: [mysql] has no question NOPE" answers_read_set mysql.nope=1 targets given
    __assert_error 2 "--set: [mysql] SOCKET must not be empty" answers_read_set mysql.socket= targets given
    __assert_error 2 "--set: [mysql] SOCKET must be a single line" answers_read_set $'mysql.socket=a\nb' targets given
    __assert_error 2 "--set: [mysql] PORT must be a whole number" answers_read_set mysql.port=3306.0 targets given
    __assert_error 2 "--set: [vscode] CHANNEL must be one of: code, code-insiders" \
        answers_read_set code.channel=x targets given
}

test_secrets() {
    __setup
    printf 'hunter2\nsecond line\n' > secret
    printf 'hunter3' > no-newline
    : > empty
    printf 'abc\n' > short

    answers_read_secret mysql.password=secret targets given
    assert_eq hunter2 "${given[mysql.PASSWORD]}"
    answers_read_secret mysql.password=<(printf 'hunter4\n') targets given
    assert_eq hunter4 "${given[mysql.PASSWORD]}"
    answers_read_secret mysql.password=no-newline targets given
    answers_resolve mysql given answers missing
    assert_eq hunter3 "${answers[PASSWORD]}"
    assert_eq 0 "${#missing[@]}"

    __assert_error 2 "--set: [mysql] PASSWORD is a secret; use --set-file mysql.PASSWORD=<path>" \
        answers_read_set mysql.password=hunter2 targets given
    __assert_error 2 "--set-file: [mysql] PORT is not a secret; use --set" \
        answers_read_secret mysql.port=secret targets given
    __assert_error 2 "--set-file mysql.password: cannot read absent" \
        answers_read_secret mysql.password=absent targets given
    __assert_error 2 "--set-file: [mysql] PASSWORD must not be empty" \
        answers_read_secret mysql.password=empty targets given
    __assert_error 2 "--set-file: [mysql] PASSWORD must have at least 6 characters" \
        answers_read_secret mysql.password=short targets given
}

test_secrets_and_missing_answers_are_not_recorded() {
    __setup
    # shellcheck disable=SC2034 # filled through a nameref
    local -A recorded=([STALE]=1)

    printf 'hunter2\n' > secret
    answers_read_secret mysql.password=secret targets given
    answers_resolve mysql given answers missing
    answers_record mysql answers recorded
    assert_eq $'CUSTOM_PORT=0\nPORT=3306\nTOOLS=' "$(__print recorded)"

    # A secret that an edited registry holds is not used.
    __record mysql PASSWORD hunter2
    given=()
    answers_resolve mysql given answers missing
    assert_eq PASSWORD "${missing[*]}"
}

test_when_depends_on_earlier_answers() {
    __setup
    answers_read_set mysql.custom_port=yes targets given
    answers_read_set mysql.tools=router,shell targets given
    answers_resolve mysql given answers missing
    assert_eq 3306 "${answers[PORT]}"
    assert_eq "SHELL_THEME PASSWORD" "${missing[*]}"

    answers_read_set mysql.port=4000 targets given
    answers_resolve mysql given answers missing
    assert_eq "SOCKET SHELL_THEME PASSWORD" "${missing[*]}"
}

test_skipped_question_uses_its_default() {
    __setup
    __record mysql CUSTOM_PORT 0 PORT 3308
    run_cmd answers_resolve mysql given answers missing
    assert_eq "" "$RUN_STDERR"
    answers_resolve mysql given answers missing
    assert_eq 3306 "${answers[PORT]}"

    answers_read_set mysql.port=3306 targets given
    run_cmd answers_resolve mysql given answers missing
    assert_eq "" "$RUN_STDERR"

    answers_read_set mysql.port=3307 targets given
    run_cmd answers_resolve mysql given answers missing
    assert_status 0
    assert_eq "[WARN] [mysql] the answer given for PORT is not used: the other answers skip this question" "$RUN_STDERR"
    answers_resolve mysql given answers missing 2>/dev/null
    assert_eq 3306 "${answers[PORT]}"
}

test_invalid_recorded_answer_falls_back() {
    __setup
    __record vscode CHANNEL code-exploration
    run_cmd answers_resolve vscode given answers missing
    assert_status 0
    assert_eq "[WARN] [vscode] the recorded answer for CHANNEL is not used: it must be one of: code, code-insiders" \
        "$RUN_STDERR"
    answers_resolve vscode given answers missing 2>/dev/null
    assert_eq code "${answers[CHANNEL]}"
}

test_broken_registry_is_an_error() {
    __setup
    __record vscode CHANNEL code
    printf '{' > "$MP_STATE_DIR/registry/vscode.answers.json"
    run_cmd answers_resolve vscode given answers missing
    assert_status 1
}

test_choices_hook_runs_only_for_given_answers() {
    __setup
    mkdir -- "$MP_MODULES/fonts"
    printf '{ "questions": [ { "name": "FAMILY", "type": "choice", "prompt": "x", "default": "Hack" } ] }' \
        > "$MP_MODULES/fonts/questions.json"
    # shellcheck disable=SC2016 # expanded by the hook
    printf '#!/usr/bin/env bash\nset -euo pipefail\necho run >> "$HOME/runs"\nprintf "Fira\\tFira\\n"\n' \
        > "$MP_MODULES/fonts/choices.sh"
    questions_load fonts
    # shellcheck disable=SC2034 # read through a nameref
    targets=(fonts)

    answers_resolve fonts given answers missing
    assert_eq Hack "${answers[FAMILY]}"
    __record fonts FAMILY Gone
    answers_resolve fonts given answers missing
    assert_eq Gone "${answers[FAMILY]}"
    assert_no_file "$HOME/runs"

    answers_read_set fonts.family=Fira targets given
    assert_file "$HOME/runs"
    __assert_error 2 "--set: [fonts] FAMILY must be one of: Fira" answers_read_set fonts.family=Hack targets given

    # The recorded answer is still accepted once the choices are known.
    given=()
    answers_resolve fonts given answers missing
    assert_eq Gone "${answers[FAMILY]}"

    printf '#!/usr/bin/env bash\nexit 1\n' > "$MP_MODULES/fonts/choices.sh"
    questions_load fonts
    __assert_error 1 "[fonts] choices.sh FAMILY failed with status 1" answers_read_set fonts.family=Fira targets given
}

test_substitution_is_literal() {
    __setup
    # shellcheck disable=SC2016 # the text is data, never expanded
    answers=([SOCKET]='{CHANNEL} & \1 $HOME *' [CHANNEL]=code)
    local -A config=(
        [SOURCE]=github [STRATEGY]=deb [NAME]=x [DESCRIPTION]=x [CATEGORY]=x [REPOSITORY]=a/b [DEB_PACKAGE]="{CHANNEL}"
        [ASSET]="{CHANNEL}-{VERSION}-{CHANNEL}.deb" [PURGE_PATH]=$'.config/{CHANNEL}\n.x/{SOCKET}/y'
    )
    answers_substitute vscode config answers

    assert_eq code "${config[DEB_PACKAGE]}"
    assert_eq "code-{VERSION}-code.deb" "${config[ASSET]}"
    # shellcheck disable=SC2016 # the text is data, never expanded
    assert_eq $'.config/code\n.x/{CHANNEL} & \\1 $HOME */y' "${config[PURGE_PATH]}"
}

test_lines_without_an_answer_are_left_out() {
    __setup
    answers=([CHANNEL]=code)
    local -A config=(
        [SOURCE]=native [STRATEGY]=package [NAME]=x [DESCRIPTION]=x [CATEGORY]=x [PACKAGE]=$'{CHANNEL}\n{SOCKET}\nfixed'
        [PURGE_PATH]=".config/foo/{SOCKET}"
    )
    answers_substitute vscode config answers
    assert_eq $'code\nfixed' "${config[PACKAGE]}"
    assert_eq unset "${config[PURGE_PATH]-unset}"

    config[PACKAGE]="{SOCKET}"
    __assert_error 1 "[vscode] module.conf: no PACKAGE is left, because its placeholders have no answer" \
        answers_substitute vscode config answers
}

test_env_has_every_question() {
    __setup
    # shellcheck disable=SC2034 # filled through a nameref
    local -A env=([MP_ID]=mysql)

    answers_resolve mysql given answers missing
    answers_env mysql answers env

    assert_eq 'ANSWER_CUSTOM_PORT=0
ANSWER_PASSWORD=
ANSWER_PORT=3306
ANSWER_SHELL_THEME=
ANSWER_SOCKET=
ANSWER_TOOLS=
MP_ID=mysql' "$(__print env)"
}

run_tests
