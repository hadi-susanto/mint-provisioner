#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Writes modules/<id>/<hook>, which can use mp_set: __hook <id> <hook> <body>.
# shellcheck disable=SC2016 # expanded by the hook
__hook() {
    mkdir -p -- "$MP_MODULES/$1"
    printf '#!/usr/bin/env bash\nset -euo pipefail\nsource "$MP_LIB/core/hook-api.sh"\n\n%s\n' "$3" \
        > "$MP_MODULES/$1/$2"
}

# shellcheck disable=SC2016 # expanded by the hook
readonly __PRINT='printf "<%s>" "${HOOK_NAME-unset}"'

test_a_variable_reaches_the_later_hook() {
    use_lib core/hooks.sh
    local -A env

    __hook htop pre-install.sh 'mp_set NAME first; mp_set NAME "a value"; mp_set PORT_2 80'
    __hook htop post-install.sh "$__PRINT"
    hook_env htop install env
    hook_run htop pre-install.sh env --vars
    run_cmd hook_run htop post-install.sh env --vars

    assert_status 0
    assert_eq "<a value>" "$RUN_STDOUT"
    assert_eq 80 "${env[HOOK_PORT_2]}"
}

test_every_value_survives() {
    use_lib core/hooks.sh
    local -A env
    local value=$'\n line "1" \\n\n\'$HOME\' `id` $(id)=x\t\n\n'

    __hook htop pre-install.sh "$(printf 'mp_set EMPTY ""; mp_set NAME %q' "$value")"
    hook_env htop install env
    hook_run htop pre-install.sh env --vars

    assert_eq "$value" "${env[HOOK_NAME]}"
    assert_eq "" "${env[HOOK_EMPTY]-unset}"
}

test_output_and_status_do_not_change() {
    use_lib core/hooks.sh
    local -A env

    __hook htop pre-install.sh 'echo "NAME=output"; echo problem >&2; mp_set NAME sent; echo "<$*>"; exit 7'
    hook_env htop install env
    run_cmd hook_run htop pre-install.sh env --vars "a b" --timeout

    assert_status 7
    assert_eq $'NAME=output\n<a b --timeout>' "$RUN_STDOUT"
    assert_eq problem "$RUN_STDERR"
    assert_eq sent "${env[HOOK_NAME]}"

    __hook htop pre-install.sh 'sleep 30'
    run_cmd hook_run htop pre-install.sh env --vars --timeout 0.2
    assert_status 124
}

# shellcheck disable=SC2034 # filled through a nameref
test_variables_belong_to_one_module() {
    use_lib core/hooks.sh
    local -A env
    local -A other

    __hook htop pre-install.sh 'mp_set NAME secret'
    __hook bat post-install.sh "$__PRINT"
    hook_env htop install env
    hook_run htop pre-install.sh env --vars
    hook_env bat install other
    run_cmd hook_run bat post-install.sh other --vars

    assert_eq "<unset>" "$RUN_STDOUT"
    assert_eq unset "${HOOK_NAME-unset}"
}

test_a_bad_name_is_refused_by_mp_set() {
    local name

    use_lib core/hook-api.sh

    for name in "" lower 1A A-B "A B" "A=B" @FILE; do
        run_cmd mp_set "$name" value 3>/dev/null
        assert_status 1
        assert_contains "$RUN_STDERR" "mp_set: not a valid name: $name"
    done
}

# shellcheck disable=SC2016 # expanded by the hook
test_a_bad_record_fails_the_hook_without_showing_its_value() {
    use_lib core/hooks.sh
    local -A env

    __hook htop pre-install.sh 'printf "bad-name=hunter2\0" >&3; mp_set NAME kept'
    hook_env htop install env
    run_cmd hook_run htop pre-install.sh env --vars

    assert_status 1
    assert_eq "[ERR ] [htop] pre-install.sh sent a variable without a valid name; use mp_set" "$RUN_STDERR"
    assert_eq kept "${env[HOOK_NAME]}"

    __hook htop pre-install.sh 'kill -9 "$PPID"'
    run_cmd hook_run htop pre-install.sh env --vars
    assert_status 1
}

test_mp_set_fails_where_no_later_hook_can_read_it() {
    use_lib core/hooks.sh core/hook-api.sh
    local -A env

    run_cmd mp_set NAME value 3>&-
    assert_status 1
    assert_contains "$RUN_STDERR" "mp_set NAME: works only in the install and remove hooks"

    __hook htop choices.sh 'mp_set NAME value'
    hook_env htop choices env
    exec 3> "$SANDBOX/caller"
    run_cmd hook_run htop choices.sh env

    assert_status 1
    assert_contains "$RUN_STDERR" "mp_set NAME: works only in"
    assert_file "$SANDBOX/caller" --content ""
}

# shellcheck disable=SC2016 # expanded by the inner bash
test_a_program_left_running_holds_neither_the_lock_nor_the_output() {
    use_lib core/hooks.sh

    __hook htop post-install.sh 'sleep 5 </dev/null >/dev/null 2>&1 3>&- &'
    cat > run.sh <<'SCRIPT'
set -euo pipefail
source "$MP_LIB/core/hooks.sh"
source "$MP_LIB/core/lock.sh"
declare -A env
lock_acquire
hook_env htop install env
hook_run htop post-install.sh env $1
hook_cleanup
SCRIPT

    SECONDS=0
    assert_eq "" "$(bash run.sh --vars)"
    bash run.sh --vars
    bash run.sh ""
    bash run.sh ""

    if (( SECONDS >= 4 )); then
        return 1
    fi
}

run_tests
