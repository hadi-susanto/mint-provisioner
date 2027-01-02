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

# Loads two modules, mysql and vscode (alias code), and declares the array of a command in the calling test.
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

# Prints the answers of one module as sorted NAME=value lines: __print_answers <id>.
__print_answers() {
    local key

    for key in "${!ANSWERS_VALUE[@]}"; do
        if [[ "$key" == "$1".* ]]; then
            printf '%s=%s\n' "${key#*.}" "${ANSWERS_VALUE[$key]}"
        fi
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
    answers_resolve mysql

    assert_eq $'CUSTOM_PORT=0\nPORT=3306\nTOOLS=' "$(__print_answers mysql)"
    assert_eq PASSWORD "${ANSWERS_MISSING[mysql]}"
}

test_module_without_questions() {
    __setup
    mkdir -- "$MP_MODULES/plain"
    questions_load plain
    ANSWERS_VALUE["plain.STALE"]=1
    answers_resolve plain

    assert_eq "" "$(__print_answers plain)"
    assert_eq "" "${ANSWERS_MISSING[plain]-unset}"
}

test_precedence() {
    __setup
    answers_resolve vscode
    assert_eq code "${ANSWERS_VALUE[vscode.CHANNEL]}"

    __record vscode CHANNEL code-insiders
    answers_resolve vscode
    assert_eq code-insiders "${ANSWERS_VALUE[vscode.CHANNEL]}"

    printf '{ "vscode": { "CHANNEL": "code" } }' > answers.json
    answers_read_file answers.json targets
    answers_resolve vscode
    assert_eq code "${ANSWERS_VALUE[vscode.CHANNEL]}"

    answers_read_set vscode.CHANNEL=code targets
    answers_read_set vscode.CHANNEL=code-insiders targets
    answers_resolve vscode
    assert_eq code-insiders "${ANSWERS_VALUE[vscode.CHANNEL]}"
}

test_file_takes_json_types_and_registry_text() {
    __setup
    printf '{ "mysql": { "CUSTOM_PORT": true, "PORT": 3307, "TOOLS": ["shell", "router"] } }' > native.json
    printf '{ "mysql": { "CUSTOM_PORT": "1", "PORT": "3307", "TOOLS": "shell,router" }, "code": { "channel": "code" } }' \
        > text.json

    answers_read_file native.json targets
    assert_eq $'mysql.CUSTOM_PORT=1\nmysql.PORT=3307\nmysql.TOOLS=shell,router' "$(__print __ANSWERS_GIVEN)"

    __ANSWERS_GIVEN=()
    answers_read_file text.json targets
    assert_eq $'mysql.CUSTOM_PORT=1\nmysql.PORT=3307\nmysql.TOOLS=shell,router\nvscode.CHANNEL=code' \
        "$(__print __ANSWERS_GIVEN)"

    __ANSWERS_GIVEN=()
    answers_read_file <(printf '{ "mysql": { "TOOLS": [], "CUSTOM_PORT": false } }') targets
    assert_eq $'mysql.CUSTOM_PORT=0\nmysql.TOOLS=' "$(__print __ANSWERS_GIVEN)"
}

test_file_skips_modules_that_are_not_targets() {
    __setup
    printf '{ "htop": { "NOPE": 1 }, "Not An ID": 5, "vscode": { "CHANNEL": "code" } }' > answers.json
    run_cmd answers_read_file answers.json targets
    assert_status 0
    assert_eq "" "$RUN_STDERR"

    answers_read_file answers.json targets
    assert_eq "vscode.CHANNEL=code" "$(__print __ANSWERS_GIVEN)"
}

test_file_errors_are_all_reported() {
    __setup
    printf '%s' '{ "vscode": 5, "mysql": { "NOPE": "x", "PORT": 80, "CUSTOM_PORT": 1, "SOCKET": null,
        "TOOLS": ["shell,router"], "PASSWORD": "hunter2" } }' > answers.json
    run_cmd answers_read_file answers.json targets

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

    __assert_error 2 "--answers absent.json: cannot read" answers_read_file absent.json targets
    __assert_error 2 "--answers $HOME: cannot read" answers_read_file "$HOME" targets

    for content in '' '[]' '{} {}'; do
        printf '%s' "$content" > answers.json
        __assert_error 2 "--answers answers.json: must be one JSON object of module IDs" \
            answers_read_file answers.json targets
    done

    printf '{' > answers.json
    run_cmd answers_read_file answers.json targets
    assert_status 2
}

test_set_accepts_aliases_any_case_and_every_boolean() {
    __setup
    local text

    answers_read_set vs-code.channel=code-insiders targets
    assert_eq "vscode.CHANNEL=code-insiders" "$(__print __ANSWERS_GIVEN)"

    for text in yes true 1 Yes; do
        __ANSWERS_GIVEN=()
        answers_read_set "mysql.custom_port=$text" targets
        assert_eq "mysql.CUSTOM_PORT=1" "$(__print __ANSWERS_GIVEN)"
    done

    for text in no false 0; do
        __ANSWERS_GIVEN=()
        answers_read_set "mysql.custom_port=$text" targets
        assert_eq "mysql.CUSTOM_PORT=0" "$(__print __ANSWERS_GIVEN)"
    done

    __ANSWERS_GIVEN=()
    answers_read_set mysql.socket=a=b.c targets
    answers_read_set mysql.tools= targets
    assert_eq $'mysql.SOCKET=a=b.c\nmysql.TOOLS=' "$(__print __ANSWERS_GIVEN)"
}

test_set_errors() {
    __setup
    local text

    for text in mysql.PORT mysql=1 .PORT=1 mysql.=1 a.b.c=1 ""; do
        __assert_error 2 "--set needs <id>.<name>=<value>" answers_read_set "$text" targets
    done

    __assert_error 2 "--set htop.X: htop is not one of the modules of this command" \
        answers_read_set htop.X=1 targets
    __assert_error 2 "--set: [mysql] has no question NOPE" answers_read_set mysql.nope=1 targets
    __assert_error 2 "--set: [mysql] SOCKET must not be empty" answers_read_set mysql.socket= targets
    __assert_error 2 "--set: [mysql] SOCKET must be a single line" answers_read_set $'mysql.socket=a\nb' targets
    __assert_error 2 "--set: [mysql] PORT must be a whole number" answers_read_set mysql.port=3306.0 targets
    __assert_error 2 "--set: [vscode] CHANNEL must be one of: code, code-insiders" \
        answers_read_set code.channel=x targets
}

test_secrets() {
    __setup
    printf 'hunter2\nsecond line\n' > secret
    printf 'hunter3' > no-newline
    : > empty
    printf 'abc\n' > short

    answers_read_secret mysql.password=secret targets
    assert_eq hunter2 "${__ANSWERS_GIVEN[mysql.PASSWORD]}"
    answers_read_secret mysql.password=<(printf 'hunter4\n') targets
    assert_eq hunter4 "${__ANSWERS_GIVEN[mysql.PASSWORD]}"
    answers_read_secret mysql.password=no-newline targets
    answers_resolve mysql
    assert_eq hunter3 "${ANSWERS_VALUE[mysql.PASSWORD]}"
    assert_eq "" "${ANSWERS_MISSING[mysql]}"

    __assert_error 2 "--set: [mysql] PASSWORD is a secret; use --set-file mysql.PASSWORD=<path>" \
        answers_read_set mysql.password=hunter2 targets
    __assert_error 2 "--set-file: [mysql] PORT is not a secret; use --set" \
        answers_read_secret mysql.port=secret targets
    __assert_error 2 "--set-file mysql.password: cannot read absent" \
        answers_read_secret mysql.password=absent targets
    __assert_error 2 "--set-file: [mysql] PASSWORD must not be empty" \
        answers_read_secret mysql.password=empty targets
    __assert_error 2 "--set-file: [mysql] PASSWORD must have at least 6 characters" \
        answers_read_secret mysql.password=short targets
}

test_secrets_and_missing_answers_are_not_recorded() {
    __setup
    # shellcheck disable=SC2034 # filled through a nameref
    local -A recorded=([STALE]=1)

    printf 'hunter2\n' > secret
    answers_read_secret mysql.password=secret targets
    answers_resolve mysql
    answers_record mysql recorded
    assert_eq $'CUSTOM_PORT=0\nPORT=3306\nTOOLS=' "$(__print recorded)"

    # A secret that an edited registry holds is not used.
    __record mysql PASSWORD hunter2
    __ANSWERS_GIVEN=()
    answers_resolve mysql
    assert_eq PASSWORD "${ANSWERS_MISSING[mysql]}"
}

test_when_depends_on_earlier_answers() {
    __setup
    answers_read_set mysql.custom_port=yes targets
    answers_read_set mysql.tools=router,shell targets
    answers_resolve mysql
    assert_eq 3306 "${ANSWERS_VALUE[mysql.PORT]}"
    assert_eq $'SHELL_THEME\nPASSWORD' "${ANSWERS_MISSING[mysql]}"

    answers_read_set mysql.port=4000 targets
    answers_resolve mysql
    assert_eq $'SOCKET\nSHELL_THEME\nPASSWORD' "${ANSWERS_MISSING[mysql]}"
}

test_skipped_question_uses_its_default() {
    __setup
    __record mysql CUSTOM_PORT 0 PORT 3308
    run_cmd answers_resolve mysql
    assert_eq "" "$RUN_STDERR"
    answers_resolve mysql
    assert_eq 3306 "${ANSWERS_VALUE[mysql.PORT]}"

    answers_read_set mysql.port=3306 targets
    run_cmd answers_resolve mysql
    assert_eq "" "$RUN_STDERR"

    answers_read_set mysql.port=3307 targets
    run_cmd answers_resolve mysql
    assert_status 0
    assert_eq "[WARN] [mysql] the answer given for PORT is not used: the other answers skip this question" "$RUN_STDERR"
    answers_resolve mysql 2>/dev/null
    assert_eq 3306 "${ANSWERS_VALUE[mysql.PORT]}"
}

test_invalid_recorded_answer_falls_back() {
    __setup
    __record vscode CHANNEL code-exploration
    run_cmd answers_resolve vscode
    assert_status 0
    assert_eq "[WARN] [vscode] the recorded answer for CHANNEL is not used: it must be one of: code, code-insiders" \
        "$RUN_STDERR"
    answers_resolve vscode 2>/dev/null
    assert_eq code "${ANSWERS_VALUE[vscode.CHANNEL]}"
}

test_strict_refuses_an_invalid_recorded_answer() {
    __setup
    __record vscode CHANNEL code-exploration
    run_cmd answers_resolve vscode --strict
    assert_status 1
    assert_eq "[ERR ] [vscode] the recorded answer for CHANNEL is not valid any more: it must be one of: code, code-insiders; 'mp install --force vscode' asks again" \
        "$RUN_STDERR"
    assert_eq unset "${ANSWERS_MISSING[vscode]-unset}" "the answers must not be used"

    __record vscode CHANNEL code-insiders
    run_cmd answers_resolve vscode --strict
    assert_status 0
    assert_eq "" "$RUN_STDERR"
    assert_eq code-insiders "${ANSWERS_VALUE[vscode.CHANNEL]}"

    run_cmd answers_resolve vscode --strict --ask
    assert_status 2
}

test_broken_registry_is_an_error() {
    __setup
    __record vscode CHANNEL code
    printf '{' > "$MP_STATE_DIR/registry/vscode.answers.json"
    run_cmd answers_resolve vscode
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

    answers_resolve fonts
    assert_eq Hack "${ANSWERS_VALUE[fonts.FAMILY]}"
    __record fonts FAMILY Gone
    answers_resolve fonts
    assert_eq Gone "${ANSWERS_VALUE[fonts.FAMILY]}"
    assert_no_file "$HOME/runs"

    answers_read_set fonts.family=Fira targets
    assert_file "$HOME/runs"
    __assert_error 2 "--set: [fonts] FAMILY must be one of: Fira" answers_read_set fonts.family=Hack targets

    # The recorded answer is still accepted once the choices are known.
    __ANSWERS_GIVEN=()
    answers_resolve fonts
    assert_eq Gone "${ANSWERS_VALUE[fonts.FAMILY]}"

    printf '#!/usr/bin/env bash\nexit 1\n' > "$MP_MODULES/fonts/choices.sh"
    questions_load fonts
    __assert_error 1 "[fonts] choices.sh FAMILY failed with status 1" answers_read_set fonts.family=Fira targets
}

test_substitution_is_literal() {
    __setup
    # shellcheck disable=SC2016 # the text is data, never expanded
    ANSWERS_VALUE=([vscode.SOCKET]='{CHANNEL} & \1 $HOME *' [vscode.CHANNEL]=code)
    ANSWERS_MISSING=([vscode]="")
    local -A config=(
        [SOURCE]=github [STRATEGY]=deb [NAME]=x [DESCRIPTION]=x [CATEGORY]=x [REPOSITORY]=a/b [DEB_PACKAGE]="{CHANNEL}"
        [ASSET]="{CHANNEL}-{VERSION}-{CHANNEL}.deb" [PURGE_PATH]=$'.config/{CHANNEL}\n.x/{SOCKET}/y'
    )
    answers_substitute vscode config

    assert_eq code "${config[DEB_PACKAGE]}"
    assert_eq "code-{VERSION}-code.deb" "${config[ASSET]}"
    # shellcheck disable=SC2016 # the text is data, never expanded
    assert_eq $'.config/code\n.x/{CHANNEL} & \\1 $HOME */y' "${config[PURGE_PATH]}"
}

# Makes the sandbox a Linux Mint that is based on Ubuntu 24.04.
__use_mint() {
    mkdir -p -- "$SANDBOX/root/etc/upstream-release"
    printf 'ID=linuxmint\nVERSION_ID="22.3"\nUBUNTU_CODENAME=noble\n' > "$SANDBOX/root/etc/os-release"
    printf 'DISTRIB_RELEASE=24.04\n' > "$SANDBOX/root/etc/upstream-release/lsb-release"
}

test_the_ubuntu_release_is_replaced() {
    __setup
    __use_mint
    # What an answer contains stays.
    ANSWERS_VALUE=([vscode.CHANNEL]="{UBUNTU_VERSION}")
    ANSWERS_MISSING=([vscode]="")
    local -A config=(
        [SOURCE]=github [STRATEGY]=deb [NAME]=x [DESCRIPTION]=x [CATEGORY]=x [REPOSITORY]=a/b [DEB_PACKAGE]=x
        [ASSET]="{CHANNEL}-{VERSION}-{UBUNTU_CODENAME}.deb" [ASSET_EXTRA]=$'{UBUNTU_VERSION}/{UBUNTU_VERSION}\n{UBUNTU_CODENAME}'
    )

    answers_substitute vscode config

    assert_eq "{UBUNTU_VERSION}-{VERSION}-noble.deb" "${config[ASSET]}"
    assert_eq $'24.04/24.04\nnoble' "${config[ASSET_EXTRA]}"
}

test_an_unknown_ubuntu_release_fails_only_where_it_is_needed() {
    __setup
    ANSWERS_VALUE=([vscode.CHANNEL]=code)
    ANSWERS_MISSING=([vscode]="")
    local -A config=([REPO_SUITE]="{UBUNTU_CODENAME}" [PURGE_PATH]=".config/{CHANNEL}")

    # The file of this sandbox names no Ubuntu release.
    rm -rf -- "$SANDBOX/root/etc"
    run_cmd answers_substitute vscode config --only PURGE_PATH
    assert_status 0
    assert_eq "" "$RUN_STDERR"
    assert_eq .config/code "${config[PURGE_PATH]}"

    run_cmd answers_substitute vscode config
    assert_status 1
    assert_eq "[ERR ] cannot find the Ubuntu release: /etc/os-release has no UBUNTU_CODENAME
[ERR ] [vscode] module.conf: REPO_SUITE needs the Ubuntu release" "$RUN_STDERR"
}

test_lines_without_an_answer_are_left_out() {
    __setup
    ANSWERS_VALUE=([vscode.CHANNEL]=code)
    ANSWERS_MISSING=([vscode]="")
    local -A config=(
        [SOURCE]=native [STRATEGY]=package [NAME]=x [DESCRIPTION]=x [CATEGORY]=x [PACKAGE]=$'{CHANNEL}\n{SOCKET}\nfixed'
        [PURGE_PATH]=".config/foo/{SOCKET}"
    )
    answers_substitute vscode config
    assert_eq $'code\nfixed' "${config[PACKAGE]}"
    assert_eq unset "${config[PURGE_PATH]-unset}"

    config[PACKAGE]="{SOCKET}"
    __assert_error 1 "[vscode] module.conf: no PACKAGE is left, because its placeholders have no answer" \
        answers_substitute vscode config
}

test_env_has_every_question() {
    __setup
    # shellcheck disable=SC2034 # filled through a nameref
    local -A env=([MP_ID]=mysql)

    answers_resolve mysql
    answers_env mysql env

    assert_eq 'ANSWER_CUSTOM_PORT=0
ANSWER_PASSWORD=
ANSWER_PORT=3306
ANSWER_SHELL_THEME=
ANSWER_SOCKET=
ANSWER_TOOLS=
MP_ID=mysql' "$(__print env)"
}

# Resolves the answers of the mysql or vscode module with --ask on a pseudo-terminal, and prints them as NAME=<value>
# lines after "status=<n>": __ask <steps_name> <id> [NAME value]... The pairs are given answers.
__ask() {
    local ask_steps_name="$1"
    shift

    cat > "$SANDBOX/ask.sh" <<'EOF'
set -euo pipefail
source "$MP_LIB/core/answers.sh"
trap hook_cleanup EXIT
id="$1"
shift
while (( $# > 0 )); do
    __ANSWERS_GIVEN["$id.$1"]="$2"
    shift 2
done
questions_load "$id"
status=0
answers_resolve "$id" --ask || status=$?
printf 'status=%s\n' "$status"
for key in "${!ANSWERS_VALUE[@]}"; do
    printf '%s=<%s>\n' "${key#*.}" "${ANSWERS_VALUE[$key]}"
done | sort
printf 'missing=<%s>\n' "${ANSWERS_MISSING[$id]-unset}"
EOF

    run_dialog "$ask_steps_name" bash "$SANDBOX/ask.sh" "$@"
}

# Checks what __ask printed after the prompts.
__assert_asked() {
    assert_status 0
    assert_eq "$1" "status=${RUN_STDOUT##*status=}"
}

test_ask_covers_every_type_and_when() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=(
        "[mysql] Other port? [y/N] " $'y\n'
        "[mysql] Port: 3306" $'\x154000\n'
        "[mysql] Socket: " $'/run/a b\n'
        "Numbers, separated by spaces (empty for none): " $'2 1\n'
        "[mysql] Theme: " $'dark\n'
        "[mysql] Password: " $'hunter2\n'
        "[mysql] Password (again): " $'hunter2\n'
    )

    __setup
    __ask steps mysql

    __assert_asked "status=0
CUSTOM_PORT=<1>
PASSWORD=<hunter2>
PORT=<4000>
SHELL_THEME=<dark>
SOCKET=</run/a b>
TOOLS=<shell,router>
missing=<>"
}

test_ask_skips_given_answers_and_unasked_questions() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Other port? [y/N] " $'n\n' "for none): " $'\n')

    __setup
    __ask steps mysql PASSWORD hunter2

    # "No" is an answer, not a cancel.
    __assert_asked "status=0
CUSTOM_PORT=<0>
PASSWORD=<hunter2>
PORT=<3306>
TOOLS=<>
missing=<>"
}

test_ask_starts_from_the_recorded_answer() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Number [2]: " $'\n')

    __setup
    __record vscode CHANNEL code-insiders
    __ask steps vscode
    __assert_asked $'status=0\nCHANNEL=<code-insiders>\nmissing=<>'

    # Without --ask it is used as it is.
    answers_resolve vscode
    assert_eq CHANNEL=code-insiders "$(__print_answers vscode)"
}

test_ask_repeats_from_the_refused_reply() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=(
        "Port: 3306" $'\x1580\n' "PORT must be at least 1024." "" "[mysql] Port: 80" $'80\n'
        "for none): " $'\n'
        "Password: " $'short\n' "(again): " $'short\n' "PASSWORD must have at least 6 characters." ""
        "Password: " $'\n' "(again): " $'\n' "PASSWORD must not be empty." ""
        "Password: " $'longer\n' "(again): " $'longer\n'
    )

    __setup
    __ask steps mysql CUSTOM_PORT 1

    __assert_asked "status=0
CUSTOM_PORT=<1>
PASSWORD=<longer>
PORT=<8080>
TOOLS=<>
missing=<>"
    assert_not_contains "$RUN_STDOUT" short
}

test_ask_ends_when_the_user_cancels() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Other port? [y/N] " $'\x04')

    __setup
    __ask steps mysql

    assert_status 0
    assert_contains "$RUN_STDOUT" "cancelled"
    assert_contains "$RUN_STDOUT" "status=1"
    assert_contains "$RUN_STDOUT" "missing=<unset>"
}

test_ask_drops_a_default_that_choices_sh_does_not_list() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("CHANNEL has no default: beta is not among the choices any more" "" "Number: " $'\n'
        "Enter a number from 1 to 2." "" "Number: " $'2\n')

    __setup
    printf '%s\n' '{ "questions": [ { "name": "CHANNEL", "type": "choice", "prompt": "Channel?" } ] }' \
        > "$MP_MODULES/vscode/questions.json"
    printf '#!/usr/bin/env bash\nset -euo pipefail\nprintf "one\\tOne\\ntwo\\tTwo\\n"\n' \
        > "$MP_MODULES/vscode/choices.sh"
    __record vscode CHANNEL beta
    __ask steps vscode
    __assert_asked $'status=0\nCHANNEL=<two>\nmissing=<>'

    printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 3\n' > "$MP_MODULES/vscode/choices.sh"
    # shellcheck disable=SC2034 # read through a nameref
    steps=()
    __ask steps vscode
    assert_contains "$RUN_STDOUT" "[vscode] choices.sh CHANNEL failed with status 3"
    assert_contains "$RUN_STDOUT" "status=1"
}

test_ask_without_a_terminal_and_unknown_options_fail() {
    __setup

    run_cmd answers_resolve vscode --ask
    assert_status 1
    assert_eq "[ERR ] [vscode] cannot ask for CHANNEL without a terminal" "$RUN_STDERR"

    run_cmd answers_resolve vscode --prompt
    assert_status 2
}

test_substitution_of_one_key_requires_nothing() {
    __setup
    ANSWERS_VALUE=([vscode.CHANNEL]=code)
    ANSWERS_MISSING=([vscode]="")
    local -A config=([PACKAGE]="{EDITION}" [PURGE_PATH]=$'.config/{CHANNEL}\n.x/{EDITION}')

    answers_substitute vscode config --only PURGE_PATH
    assert_eq .config/code "${config[PURGE_PATH]}"
    assert_eq "{EDITION}" "${config[PACKAGE]}"

    __assert_error 2 "answers_substitute: expected --only <key>" answers_substitute vscode config --only
}

test_modules_are_kept_apart() {
    __setup
    mkdir -- "$MP_MODULES/vscode-x"
    printf '%s\n' "$__VSCODE" > "$MP_MODULES/vscode-x/questions.json"
    questions_load vscode-x
    targets+=(vscode-x)

    answers_read_set vscode-x.channel=code-insiders targets
    answers_resolve vscode-x
    answers_resolve vscode
    assert_eq code "${ANSWERS_VALUE[vscode.CHANNEL]}"
    assert_eq code-insiders "${ANSWERS_VALUE[vscode-x.CHANNEL]}"

    run_cmd answers_has_given vscode-x
    assert_status 0
    run_cmd answers_has_given vscode
    assert_status 1

    # Resolving again leaves nothing of the first result, also of a question that is gone, and keeps the other module.
    ANSWERS_VALUE[vscode.GONE]=1
    answers_resolve vscode
    assert_eq CHANNEL=code "$(__print_answers vscode)"
    assert_eq CHANNEL=code-insiders "$(__print_answers vscode-x)"
    assert_eq "" "${ANSWERS_MISSING[vscode-x]-unset}"
}

test_recorded_answers_alone() {
    __setup
    __record mysql PORT 3308 GONE x
    answers_read_set mysql.port=3307 targets
    answers_load_recorded mysql
    assert_eq $'GONE=x\nPORT=3308' "$(__print_answers mysql)"
    assert_eq "" "${ANSWERS_MISSING[mysql]-unset}"

    __record mysql PORT 3309
    answers_load_recorded mysql
    assert_eq PORT=3309 "$(__print_answers mysql)"

    # Not recorded: no answers, which is no error.
    answers_load_recorded vscode
    assert_eq "" "$(__print_answers vscode)"
    assert_eq "" "${ANSWERS_MISSING[vscode]-unset}"

    printf '{' > "$MP_STATE_DIR/registry/mysql.answers.json"
    run_cmd answers_load_recorded mysql
    assert_status 1
    assert_eq unset "${ANSWERS_MISSING[mysql]-unset}"
}

test_unlisted_answers_are_dropped_in_question_order() {
    __setup
    printf '%s\n' '{ "questions": [ { "name": "ZETA", "type": "choice", "prompt": "x", "default": "gone" },
        { "name": "KEPT", "type": "choice", "prompt": "x", "default": "one" },
        { "name": "ALPHA", "type": "multi", "prompt": "x", "default": ["one", "gone"] } ] }' \
        > "$MP_MODULES/vscode/questions.json"
    printf '#!/usr/bin/env bash\nset -euo pipefail\nprintf "one\\tOne\\n"\n' > "$MP_MODULES/vscode/choices.sh"
    questions_load vscode
    questions_choices vscode ZETA
    questions_choices vscode KEPT
    questions_choices vscode ALPHA
    answers_resolve vscode
    run_cmd answers_drop_unlisted vscode

    assert_status 0
    assert_eq "[WARN] [vscode] ZETA has no default: gone is not among the choices any more
[WARN] [vscode] ALPHA has no default: one,gone is not among the choices any more" "$RUN_STDERR"
    assert_eq KEPT=one "$(__print_answers vscode)"
}

test_unresolved_answers_are_an_error() {
    __setup
    # shellcheck disable=SC2034 # filled and read through namerefs
    local -A config=([PURGE_PATH]=".config/{CHANNEL}") env=() recorded=()
    local message="[vscode] the answers were not resolved"

    __assert_error 1 "$message" answers_substitute vscode config --only PURGE_PATH
    assert_eq ".config/{CHANNEL}" "${config[PURGE_PATH]}"
    __assert_error 1 "$message" answers_env vscode env
    __assert_error 1 "$message" answers_record vscode recorded

    # A failure takes back an earlier success.
    answers_resolve vscode
    run_cmd answers_env vscode env
    assert_status 0
    __record vscode CHANNEL code
    printf '{' > "$MP_STATE_DIR/registry/vscode.answers.json"
    run_cmd answers_resolve vscode
    assert_status 1
    __assert_error 1 "$message" answers_env vscode env
}

test_module_without_questions_can_be_used() {
    __setup
    # shellcheck disable=SC2034 # filled and read through namerefs
    local -A config=([PURGE_PATH]=.config/plain) env=([MP_ID]=plain) recorded=([STALE]=1)

    mkdir -- "$MP_MODULES/plain"
    questions_load plain
    answers_resolve plain
    answers_substitute plain config --only PURGE_PATH
    answers_env plain env
    answers_record plain recorded

    assert_eq PURGE_PATH=.config/plain "$(__print config)"
    assert_eq MP_ID=plain "$(__print env)"
    assert_eq "" "$(__print recorded)"
}

run_tests
