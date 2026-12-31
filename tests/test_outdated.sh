#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# A copy of the basic catalog in the sandbox, with fresh package lists: vscode (package code) has the newer version 2,
# and htop has none.
__setup() {
    cp -r -- "$HARNESS_TESTS_DIR/fixtures/catalogs/basic" "$SANDBOX/catalog"
    export MP_MODULES="$SANDBOX/catalog/modules"
    export MP_CATEGORIES="$SANDBOX/catalog/categories"
    mkdir -p -- "$SANDBOX/root/var/lib/apt/lists/partial" "$MP_STATE_DIR/registry"
    mock_reply dpkg-query 1 --stdout $'code\tinstall\tinstalled\t1\nhtop\tinstall\tinstalled\t3.3\n'
    mock_reply apt-cache 0 --stdout $'code:\n  Candidate: 2\nhtop:\n  Candidate: 3.3\n'
    mock_reply dpkg 0 --args "--compare-versions 2 gt 1"
}

# Records a module: __record <id> <package> [strategy].
__record() {
    printf '%s\n' VERSION=1 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=native "STRATEGY=${3:-package}" "PACKAGE=$2" \
        > "$MP_STATE_DIR/registry/$1.conf"
}

test_every_recorded_module_is_checked() {
    __setup
    __record vscode code
    __record htop htop

    mp_run outdated

    assert_status 0
    assert_eq $'ID      INSTALLED  LATEST  STATE\nhtop    3.3        3.3     up-to-date\nvscode  1          2       outdated' \
        "$RUN_STDOUT"
    assert_eq "" "$RUN_STDERR"
}

test_named_modules_keep_their_order() {
    __setup
    __record vscode code
    __record htop htop

    mp_run outdated code htop vscode

    assert_status 0
    assert_eq $'vscode\nhtop' "$(tail -n +2 <<< "$RUN_STDOUT" | cut -d' ' -f1)"
}

test_porcelain_has_only_outdated_modules() {
    __setup
    __record vscode code
    __record htop htop

    mp_run outdated --porcelain
    assert_status 0
    assert_eq $'vscode\t1\t2' "$RUN_STDOUT"

    mp_run outdated --porcelain htop
    assert_status 0
    assert_eq "" "$RUN_STDOUT"
}

test_held_module_is_in_the_table_only() {
    __setup
    __record vscode code
    mock_reply dpkg-query 0 --stdout $'code\thold\tinstalled\t1\n'

    mp_run outdated
    assert_status 0
    assert_contains "$RUN_STDOUT" "vscode  1          2       held"
    assert_contains "$RUN_STDERR" "mp unhold vscode"

    mp_run outdated --porcelain
    assert_status 0
    assert_eq "" "$RUN_STDOUT"
}

test_nothing_recorded() {
    __setup

    mp_run outdated

    assert_status 0
    assert_eq "" "$RUN_STDOUT"
    assert_eq "[INFO] no module is installed with mp" "$RUN_STDERR"
    assert_mock_log ""
}

test_modules_that_are_not_installed_are_left_out() {
    __setup
    __record htop htop
    mock_reply dpkg-query 1

    # Not installed any more, and never installed.
    mp_run outdated htop vscode

    assert_status 0
    assert_eq "" "$RUN_STDOUT"
    assert_eq $'[WARN] [htop] is not installed; \'mp install htop\' installs it\n[WARN] [vscode] is not installed; \'mp install vscode\' installs it' \
        "$RUN_STDERR"
}

test_module_that_mp_did_not_install() {
    __setup
    printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 0\n' > "$MP_MODULES/htop/installed.sh"

    mp_run outdated htop

    assert_status 0
    assert_eq "" "$RUN_STDOUT"
    assert_eq "[WARN] [htop] was not installed by mp; 'mp install --force htop' installs it with mp" "$RUN_STDERR"
    assert_eq "" "$(find "$TMPDIR" -name 'mp-*')"
}

test_failing_installed_sh_of_an_unrecorded_module() {
    __setup
    printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 3\n' > "$MP_MODULES/htop/installed.sh"

    mp_run outdated htop

    assert_status 1
    assert_eq "" "$RUN_STDOUT"
    assert_eq "[ERR ] [htop] installed.sh failed with status 3" "$RUN_STDERR"
}

test_module_that_left_the_catalog() {
    __setup
    __record htop htop
    __record gone gone

    mp_run outdated
    assert_status 0
    assert_contains "$RUN_STDOUT" "htop"
    assert_not_contains "$RUN_STDOUT" "gone"
    assert_contains "$RUN_STDERR" "[WARN] [gone] is recorded as installed but is not in the catalog"

    mp_run outdated gone
    assert_status 2
    assert_eq "" "$RUN_STDOUT"
    assert_eq "[ERR ] module not found: gone" "$RUN_STDERR"
}

test_errors_are_rows_and_exit_1() {
    __setup
    __record htop htop archive
    __record vscode code
    __record apache-maven maven
    printf 'BOGUS=1\n' >> "$MP_MODULES/apache-maven/module.conf"

    mp_run outdated

    assert_status 1
    assert_contains "$RUN_STDOUT" "apache-maven  -          -       error"
    assert_contains "$RUN_STDOUT" "htop          -          -       error"
    assert_contains "$RUN_STDOUT" "vscode        1          2       outdated"
    assert_contains "$RUN_STDERR" "'mp remove htop', then 'mp install htop'"
    assert_eq 1 "$(grep -c BOGUS <<< "$RUN_STDERR")" "a broken module.conf is reported once"

    mp_run outdated --porcelain
    assert_status 1
    assert_eq $'vscode\t1\t2' "$RUN_STDOUT"
}

test_old_lists_are_a_warning() {
    __setup
    __record htop htop
    touch -d "8 days ago" -- "$SANDBOX/root/var/lib/apt/lists/partial"

    mp_run outdated

    assert_status 0
    assert_contains "$RUN_STDOUT" "up-to-date"
    assert_contains "$RUN_STDERR" "more than 7 days old"
    assert_not_contains "$(< "$MOCK_LOG")" "sudo"
}

test_work_directory_of_installed_sh_is_deleted() {
    __setup
    __record htop htop
    printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 0\n' > "$MP_MODULES/htop/installed.sh"

    mp_run outdated

    assert_status 0
    assert_contains "$RUN_STDOUT" "up-to-date"
    assert_eq "" "$(find "$TMPDIR" -name 'mp-*')"
}

test_usage_errors_exit_2() {
    __setup

    mp_run outdated --bogus
    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown option: --bogus. Run 'mp help outdated' for usage."

    mp_run outdated nope
    assert_status 2
    assert_contains "$RUN_STDERR" "module not found: nope"
}

# Records apache-maven, which its installed.sh finds, and publishes a release of it: __maven <recorded> <latest>
__maven() {
    printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 0\n' > "$MP_MODULES/apache-maven/installed.sh"
    printf '%s\n' "VERSION=$1" INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=github STRATEGY=archive \
        > "$MP_STATE_DIR/registry/apache-maven.conf"
    mock_redirect https://github.com/apache/maven/releases/latest "https://github.com/apache/maven/releases/tag/$2"
}

test_releases_and_packages_in_one_table() {
    __setup
    __record vscode code
    __maven 3.9 v3.10

    mp_run outdated

    assert_status 0
    assert_eq 'ID            INSTALLED  LATEST  STATE
apache-maven  3.9        3.10    outdated
vscode        1          2       outdated' "$RUN_STDOUT"
    assert_eq "" "$RUN_STDERR"
    assert_eq "" "$(find "$TMPDIR" -mindepth 1)" "work directories are deleted"

    mp_run outdated --porcelain --jobs 1 apache-maven
    assert_status 0
    assert_eq $'apache-maven\t3.9\t3.10' "$RUN_STDOUT"
}

test_number_of_jobs() {
    local value

    __setup
    __maven 1 v1

    for value in 1 9 16; do
        mp_run outdated --jobs "$value"
        assert_status 0
        assert_contains "$RUN_STDOUT" "up-to-date"
    done

    for value in 0 17 100 -1 6x "" 08; do
        mp_run outdated --jobs "$value"
        assert_status 2
        assert_eq "[ERR ] --jobs needs a number from 1 to 16. Run 'mp help outdated' for usage." "$RUN_STDERR"
    done

    mp_run outdated apache-maven --jobs
    assert_status 2
}

test_an_external_module() {
    __setup
    mkdir -p -- "$MP_MODULES/ext" "$MP_INSTALL_DIR/ext"
    printf '%s\n' NAME=Ext DESCRIPTION=x CATEGORY=dev SOURCE=external STRATEGY=archive > "$MP_MODULES/ext/module.conf"
    printf '#!/usr/bin/env bash\nset -euo pipefail\nprintf "VERSION=2.0\\nURL=https://x/a\\n"\n' \
        > "$MP_MODULES/ext/resolve.sh"
    printf '%s\n' VERSION=1.0 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=external STRATEGY=archive \
        "INSTALL_PATH=$MP_INSTALL_DIR/ext" > "$MP_STATE_DIR/registry/ext.conf"

    mp_run outdated --porcelain

    assert_status 0
    assert_eq $'ext\t1.0\t2.0' "$RUN_STDOUT"
    assert_eq "" "$RUN_STDERR"
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo
    assert_eq "" "$(find "$TMPDIR" -mindepth 1)" "work directories are deleted"
}

run_tests
