#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Writes modules/<id>/<hook> with strict mode: __hook <id> <hook> <body>.
__hook() {
    mkdir -p -- "$MP_MODULES/$1"
    printf '#!/usr/bin/env bash\nset -euo pipefail\n\n%s\n' "$3" > "$MP_MODULES/$1/$2"
}

# shellcheck disable=SC2016 # expanded by the hook
readonly __PRINT_ENV='for name in MP_ID MP_ACTION MP_PURGE MP_VERSION MP_DOWNLOAD_DIR MP_ARCH MP_LIB MP_MODULE_DIR MP_INSTALL_DIR \
    MP_BIN_DIR MP_SYSTEM_ROOT; do
    printf "%s=%s\n" "$name" "${!name}"
done
[[ "$PWD" == "$MP_WORK_DIR" ]] && echo in-work-dir'

test_exists_only_for_regular_files() {
    use_lib core/hooks.sh
    __hook htop post-install.sh true
    mkdir -- "$MP_MODULES/htop/remove.sh"
    ln -s post-install.sh "$MP_MODULES/htop/install.sh"

    hook_exists htop post-install.sh
    run_cmd hook_exists htop remove.sh
    assert_status 1
    run_cmd hook_exists htop install.sh
    assert_status 1
    run_cmd hook_exists htop pre-install.sh
    assert_status 1
}

test_hook_gets_every_variable() {
    use_lib core/hooks.sh
    local -A env

    __hook htop post-install.sh "$__PRINT_ENV"
    hook_env htop install env
    run_cmd hook_run htop post-install.sh env

    assert_status 0
    assert_eq "MP_ID=htop
MP_ACTION=install
MP_PURGE=0
MP_VERSION=
MP_DOWNLOAD_DIR=
MP_ARCH=amd64
MP_LIB=$MP_LIB
MP_MODULE_DIR=$MP_MODULES/htop
MP_INSTALL_DIR=$MP_INSTALL_DIR
MP_BIN_DIR=$MP_BIN_DIR
MP_SYSTEM_ROOT=$MP_SYSTEM_ROOT
in-work-dir" "$RUN_STDOUT"
    assert_eq "" "$RUN_STDERR"
}

test_directories_have_defaults() {
    use_lib core/hooks.sh
    local -A env

    unset MP_INSTALL_DIR MP_BIN_DIR MP_SYSTEM_ROOT
    hook_env htop remove env --purge

    assert_eq 1 "${env[MP_PURGE]}"
    assert_eq "$HOME/.local/opt" "${env[MP_INSTALL_DIR]}"
    assert_eq "$HOME/.local/bin" "${env[MP_BIN_DIR]}"
    assert_eq "" "${env[MP_SYSTEM_ROOT]-unset}"
}

test_the_install_folder_is_the_recorded_one() {
    use_lib core/hooks.sh
    local -A env

    mkdir -p -- "$MP_STATE_DIR/registry"
    printf '%s\n' INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=github STRATEGY=binary INSTALL_PATH=/data/yq \
        > "$MP_STATE_DIR/registry/yq.conf"
    hook_env yq upgrade env

    assert_eq /data "${env[MP_INSTALL_DIR]}"
}

test_relative_paths_become_absolute() {
    use_lib core/hooks.sh
    local -A env

    # shellcheck disable=SC2016 # expanded by the hook
    __hook htop post-install.sh 'cat "$MP_MODULE_DIR/data.txt"; printf "%s" "$MP_WORK_DIR"'
    printf 'data\n' > "$MP_MODULES/htop/data.txt"
    MP_MODULES=./modules
    TMPDIR=tmp
    hook_env htop install env
    run_cmd hook_run htop post-install.sh env

    assert_status 0
    assert_eq "$SANDBOX/./modules/htop" "${env[MP_MODULE_DIR]}"
    assert_contains "$RUN_STDOUT" $'data\n'"$SANDBOX/tmp/mp-htop."
}

test_arguments_output_and_status_pass_through() {
    use_lib core/hooks.sh
    local -A env

    __hook htop choices.sh 'printf "<%s>" "$@"; echo problem >&2; exit 7'
    hook_env htop choices env
    run_cmd hook_run htop choices.sh env "a b" "" --timeout

    assert_status 7
    assert_eq "<a b><><--timeout>" "$RUN_STDOUT"
    assert_eq "problem" "$RUN_STDERR"
}

test_stdin_is_empty() {
    use_lib core/hooks.sh
    local -A env

    __hook htop post-install.sh 'cat'
    hook_env htop install env

    assert_eq "" "$(printf 'typed\n' | hook_run htop post-install.sh env)"
}

test_variables_stay_out_of_the_caller_and_of_arguments() {
    use_lib core/hooks.sh
    local -A env

    # shellcheck disable=SC2016 # expanded by the hook
    __hook mysql post-install.sh 'tr "\0" " " < "/proc/$$/cmdline"; printf "%s" "$ANSWER_PASSWORD"'
    hook_env mysql install env
    env[ANSWER_PASSWORD]=$'it\'s "hunter2" $HOME'
    run_cmd hook_run mysql post-install.sh env --timeout 5

    assert_eq "bash $MP_MODULES/mysql/post-install.sh ${env[ANSWER_PASSWORD]}" "$RUN_STDOUT"
    assert_eq unset "${ANSWER_PASSWORD-unset}"
    assert_eq unset "${MP_ID-unset}"
}

test_missing_hook_is_success() {
    use_lib core/hooks.sh
    local -A env

    hook_env htop install env
    run_cmd hook_run htop post-install.sh env

    assert_status 0
    assert_eq "" "$RUN_STDOUT$RUN_STDERR"
}

test_timeout_stops_the_hook_and_its_programs() {
    use_lib core/hooks.sh
    local -A env

    __hook htop choices.sh 'sleep 30; echo late'
    hook_env htop choices env
    run_cmd hook_run htop choices.sh env --timeout 0.2

    assert_status 124
    assert_eq "" "$RUN_STDOUT"

    # shellcheck disable=SC2016 # expanded by the hook
    __hook htop choices.sh 'echo "$1"'
    run_cmd hook_run htop choices.sh env --timeout 5 FAMILIES
    assert_status 0
    assert_eq FAMILIES "$RUN_STDOUT"
}

test_hooks_of_one_module_share_a_private_work_directory() {
    use_lib core/hooks.sh
    local -A env
    local -A other

    __hook htop pre-install.sh 'echo shared > file'
    __hook htop post-install.sh 'cat file'
    hook_env htop install env
    hook_run htop pre-install.sh env
    hook_env htop install env
    run_cmd hook_run htop post-install.sh env
    hook_env bat install other

    assert_eq shared "$RUN_STDOUT"
    assert_eq 700 "$(stat -c %a -- "${env[MP_WORK_DIR]}")"

    if [[ "${env[MP_WORK_DIR]}" == "${other[MP_WORK_DIR]}" ]]; then
        return 1
    fi
}

test_cleanup_deletes_every_work_directory() {
    use_lib core/hooks.sh
    local -A env

    __hook htop pre-install.sh 'mkdir dir; echo x > dir/file; exit 1'
    hook_env bat install env
    hook_env htop install env
    run_cmd hook_run htop pre-install.sh env
    assert_status 1

    hook_cleanup
    assert_eq "" "$(ls -A -- "$TMPDIR")"
    hook_cleanup
}

test_env_errors() {
    use_lib core/hooks.sh
    # shellcheck disable=SC2034 # filled through a nameref
    local -A env

    run_cmd hook_env ../htop install env
    assert_status 1
    assert_contains "$RUN_STDERR" "invalid module ID: ../htop"
    run_cmd hook_env htop install env --force
    assert_status 2
    TMPDIR="$SANDBOX/absent"
    run_cmd hook_env htop install env
    assert_status 1
    assert_contains "$RUN_STDERR" "[htop] cannot create a work directory"
}

test_a_step_passes_variables_on_and_logs_a_failure() {
    use_lib core/hooks.sh
    local -A env

    # shellcheck disable=SC2016 # expanded by the hook
    __hook htop pre-remove.sh 'source "$MP_LIB/core/hook-api.sh"; mp_set PORT 80'
    __hook htop post-remove.sh 'exit 3'
    hook_env htop remove env

    hook_run_step htop pre-remove.sh env
    assert_eq 80 "${env[HOOK_PORT]}"

    run_cmd hook_run_step htop post-remove.sh env
    assert_status 1
    assert_eq "[ERR ] [htop] post-remove.sh failed with status 3" "$RUN_STDERR"

    run_cmd hook_run_step htop install.sh env
    assert_status 0
}

# What is left of Ctrl-C when only the command behind sudo in a hook got it.
# shellcheck disable=SC2016 # expanded by the inner bash
test_a_step_that_ends_with_130_interrupts_mp() {
    use_lib core/hooks.sh
    __hook htop pre-remove.sh 'exit 130'

    run_cmd bash -c 'source "$MP_LIB/core/hooks.sh"
        trap "echo interrupted; exit 130" INT
        declare -A env
        hook_env htop remove env
        hook_run_step htop pre-remove.sh env
        echo late'

    assert_status 130
    assert_eq interrupted "$RUN_STDOUT"
}

run_tests
