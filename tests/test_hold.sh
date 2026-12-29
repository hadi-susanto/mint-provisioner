#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# A copy of the basic catalog: htop and vscode are packages, apache-maven has a strategy whose hold is in the registry.
# Every package counts as installed and is not on hold.
__setup() {
    cp -r -- "$HARNESS_TESTS_DIR/fixtures/catalogs/basic" "$SANDBOX/catalog"
    export MP_MODULES="$SANDBOX/catalog/modules"
    export MP_CATEGORIES="$SANDBOX/catalog/categories"
    REGISTRY="$MP_STATE_DIR/registry"

    mkdir -p -- "$REGISTRY"
    mock_reply sudo 0
    mock_reply apt-mark 0
    mock_reply dpkg-query 0 --stdout $'installed\t1\n'
}

# Records a package module: __record <id> <package>...
__record() {
    printf '%s\n' VERSION=1 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=native STRATEGY=package "${@:2}" \
        | sed '5,$s/^/PACKAGE=/' > "$REGISTRY/$1.conf"
}

# Records apache-maven with an answer, and makes its installed.sh find it: __record_maven [line]...
__record_maven() {
    printf '%s\n' VERSION=3.9 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=github STRATEGY=archive "$@" \
        > "$REGISTRY/apache-maven.conf"
    printf '{"CHANNEL":"a b"}\n' > "$REGISTRY/apache-maven.answers.json"
    __installed_sh apache-maven 0
}

# Gives a module an installed.sh with this status: __installed_sh <id> <status>.
__installed_sh() {
    printf '#!/usr/bin/env bash\nset -euo pipefail\nexit %s\n' "$2" > "$MP_MODULES/$1/installed.sh"
}

# Prints the calls with sudo.
__sudo_calls() {
    grep '^sudo' "$MOCK_LOG" || true
}

# Checks that nothing ran with sudo and nothing changed in the registry: __assert_untouched <message>. Call __remember
# first.
__assert_untouched() {
    assert_eq "" "$(__sudo_calls)" "$1"
    assert_eq "$BEFORE" "$(cat -- "$REGISTRY"/*)" "registry: $1"
    assert_no_file "$MP_STATE_DIR/mp.lock"
    assert_eq "" "$(find "$TMPDIR" -name 'mp-*')" "work directories: $1"
}

__remember() {
    BEFORE="$(cat -- "$REGISTRY"/*)"
}

test_packages_use_the_hold_of_apt() {
    __setup
    __record vscode code code-data
    __remember

    # By an alias, and all packages of the module in one call.
    mp_run hold code
    assert_status 0
    assert_eq $'ID      RESULT  DETAIL\nvscode  OK      on hold' "$RUN_STDOUT"
    assert_eq $'sudo -n true\nsudo apt-mark hold -- code code-data' "$(__sudo_calls)"
    assert_eq "$BEFORE" "$(cat -- "$REGISTRY"/*)"

    # Only the package on hold.
    : > "$MOCK_LOG"
    mock_hold code-data
    mp_run unhold vscode
    assert_status 0
    assert_eq $'ID      RESULT  DETAIL\nvscode  OK      not on hold any more' "$RUN_STDOUT"
    assert_eq $'sudo -n true\nsudo apt-mark unhold -- code-data' "$(__sudo_calls)"
}

test_other_strategies_are_recorded_without_sudo() {
    __setup
    __record_maven
    __remember

    mp_run hold apache-maven
    assert_status 0
    assert_contains "$RUN_STDOUT" "apache-maven  OK      on hold"
    assert_contains "$(cat -- "$REGISTRY/apache-maven.conf")" $'STRATEGY="archive"\nHOLD="1"'
    assert_contains "$(cat -- "$REGISTRY/apache-maven.conf")" 'INSTALLED_AT="2026-01-01T00:00:00Z"'
    assert_eq '{"CHANNEL":"a b"}' "$(jq -c . "$REGISTRY/apache-maven.answers.json")"

    mp_run unhold apache-maven
    assert_status 0
    assert_not_contains "$(cat -- "$REGISTRY/apache-maven.conf")" HOLD
    assert_eq '{"CHANNEL":"a b"}' "$(jq -c . "$REGISTRY/apache-maven.answers.json")"
    assert_eq "" "$(__sudo_calls)"
}

test_modules_in_the_wanted_state_are_left_out() {
    __setup
    __record htop htop
    __record vscode code code-data
    __record_maven HOLD=1
    mock_hold code
    __remember

    # One package on hold is enough (D123).
    mp_run hold vscode apache-maven
    assert_status 0
    assert_eq "" "$RUN_STDOUT"
    assert_eq $'[INFO] [vscode] is on hold already\n[INFO] [apache-maven] is on hold already' "$RUN_STDERR"
    __assert_untouched "hold"

    mp_run unhold htop
    assert_status 0
    assert_eq "[INFO] [htop] is not on hold" "$RUN_STDERR"
    __assert_untouched "unhold"

    mp_run hold vscode htop
    assert_status 0
    assert_eq $'ID    RESULT  DETAIL\nhtop  OK      on hold' "$RUN_STDOUT"
    assert_contains "$(__sudo_calls)" "sudo apt-mark hold -- htop"
}

test_one_problem_changes_nothing() {
    __setup
    __record htop htop
    __record vscode code
    mock_reply dpkg-query 1 --args "* code"
    __remember

    mp_run hold htop vscode
    assert_status 1
    assert_contains "$RUN_STDERR" "[vscode] is not installed; 'mp install vscode' installs it"
    assert_contains "$RUN_STDERR" "nothing was changed"
    __assert_untouched "not installed any more"

    mp_run hold htop apache-maven
    assert_status 1
    assert_contains "$RUN_STDERR" "[apache-maven] is not installed; 'mp install apache-maven' installs it"
    __assert_untouched "not recorded"

    __installed_sh apache-maven 0
    mp_run hold htop apache-maven
    assert_status 1
    assert_contains "$RUN_STDERR" "'mp install --force apache-maven' installs it with mp"

    mp_run unhold htop apache-maven
    assert_status 1
    assert_contains "$RUN_STDERR" "'mp install --force apache-maven' installs it with mp"
    __assert_untouched "found by installed.sh only"

    __installed_sh htop 3
    mp_run hold htop
    assert_status 1
    assert_contains "$RUN_STDERR" "installed.sh failed with status 3"
    __assert_untouched "failed detection"
}

test_a_broken_entry_is_a_problem() {
    local command

    __setup
    __record htop htop
    printf 'BOGUS=1\n' >> "$REGISTRY/htop.conf"
    __remember

    for command in hold unhold; do
        mp_run "$command" htop
        assert_status 1
        assert_contains "$RUN_STDERR" "htop.conf:6: unknown key BOGUS"
        __assert_untouched "$command"
    done
}

test_unhold_accepts_a_module_that_is_not_installed_any_more() {
    __setup
    __record_maven HOLD=1
    __installed_sh apache-maven 1

    mp_run unhold apache-maven

    assert_status 0
    assert_not_contains "$(cat -- "$REGISTRY/apache-maven.conf")" HOLD
}

test_only_the_registry_matters() {
    __setup
    __record gone gone
    __record htop htop
    printf 'BOGUS=1\n' >> "$MP_MODULES/htop/module.conf"

    mp_run hold gone htop
    assert_status 0
    assert_contains "$(__sudo_calls)" "sudo apt-mark hold -- gone"
    assert_contains "$(__sudo_calls)" "sudo apt-mark hold -- htop"

    mock_hold gone htop
    mp_run unhold gone htop
    assert_status 0
    assert_contains "$(__sudo_calls)" "sudo apt-mark unhold -- gone"
    assert_contains "$(__sudo_calls)" "sudo apt-mark unhold -- htop"
}

test_a_failed_module_does_not_stop_the_others() {
    __setup
    __record htop htop
    __record vscode code
    __record_maven
    mock_reply apt-mark 100 --args "* htop"

    mp_run hold htop vscode apache-maven

    assert_status 1
    assert_eq "ID            RESULT  DETAIL
htop          FAILED  hold
vscode        OK      on hold
apache-maven  OK      on hold" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "[htop] apt-mark hold failed: htop"
}

# Another run removes the module while sudo asks for the password: sudo is started before the entry is read again.
# shellcheck disable=SC2016 # expanded by the mock
test_the_registry_is_read_again() {
    __setup
    __record htop htop
    __record_maven
    rm -- "$SANDBOX/bin/sudo"
    printf '#!/usr/bin/env bash\nrm -f -- "$MP_STATE_DIR/registry/htop.conf"\n' > "$SANDBOX/bin/sudo"
    chmod +x -- "$SANDBOX/bin/sudo"

    mp_run hold htop apache-maven

    assert_status 1
    assert_contains "$RUN_STDOUT" "htop          FAILED  registry"
    assert_contains "$RUN_STDOUT" "apache-maven  OK      on hold"
    assert_no_file "$REGISTRY/htop.conf"
}

test_refused_sudo_changes_nothing() {
    __setup
    __record htop htop
    __record_maven
    __remember
    mock_reply sudo 1

    mp_run hold htop apache-maven

    assert_status 1
    assert_eq $'sudo -n true\nsudo -v' "$(__sudo_calls)"
    assert_eq "$BEFORE" "$(cat -- "$REGISTRY"/*)"
}

test_usage_errors_and_root() {
    local command
    local line
    local -a form

    __setup
    __record htop htop
    __remember

    for command in hold unhold; do
        for line in "" "--bogus htop" "-y htop" "nope htop" "cli"; do
            read -ra form <<< "$line"
            mp_run "$command" "${form[@]}"
            assert_status 2
            assert_eq "" "$RUN_STDOUT" "mp $command $line"
            assert_contains "$RUN_STDERR" "[ERR ]" "mp $command $line"
        done

        mp_run "$command"
        assert_contains "$RUN_STDERR" "Run 'mp help $command' for usage."
    done

    mock_reply id 0 --stdout $'0\n'
    mp_run hold htop
    assert_status 1
    assert_contains "$RUN_STDERR" "do not run mp as root"
    __assert_untouched "root"
}

# The whole way of a hold through the other commands.
test_a_hold_is_respected_until_it_ends() {
    __setup
    __record htop htop
    mkdir -p -- "$SANDBOX/root/var/lib/apt/lists/partial"
    mock_reply apt-get 0
    mock_reply dpkg 0 --args "--compare-versions 2 gt 1"
    mock_reply apt-cache 0 --stdout $'htop:\n  Candidate: 2\n'
    mock_hold htop
    mock_reply dpkg-query 0 --args "*Status-Want*Status-Status*" --stdout $'htop\thold\tinstalled\t1\n'

    mp_run outdated
    assert_contains "$RUN_STDOUT" "held"
    mp_run upgrade -y
    assert_contains "$RUN_STDERR" "nothing to upgrade"
    mp_run remove htop -y
    assert_status 1
    assert_contains "$RUN_STDERR" "end the hold with: mp unhold htop"

    mp_run unhold htop
    assert_status 0
    mock_reply dpkg-query 0 --stdout $'installed\t1\n'
    mp_run remove htop -y
    assert_status 0
    assert_no_file "$REGISTRY/htop.conf"
}

run_tests
