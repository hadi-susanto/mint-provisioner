#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# A copy of the basic catalog in the sandbox, for tests that change it.
__copy_catalog() {
    cp -r -- "$HARNESS_TESTS_DIR/fixtures/catalogs/basic" "$SANDBOX/catalog"
    export MP_MODULES="$SANDBOX/catalog/modules"
    export MP_CATEGORIES="$SANDBOX/catalog/categories"
}

test_block_shows_every_key_in_order_with_aligned_labels() {
    local expected

    use_catalog basic
    printf -v expected '%s\n' \
        "ID:             vscode" \
        "Name:           Visual Studio Code" \
        "Description:    Microsoft's extensible source-code editor." \
        "Category:       Development (dev)" \
        "Vendor:         microsoft" \
        "Homepage:       https://code.visualstudio.com" \
        "Aliases:        code, visual-studio-code" \
        "Tags:           editor, java" \
        "CLI:            code" \
        "Source:         apt" \
        "Strategy:       package" \
        "Purge paths:    .config/Code, .vscode" \
        "REPO_KEY_URL:   https://packages.microsoft.com/keys/microsoft.asc" \
        "REPO_URL:       https://packages.microsoft.com/repos/code" \
        "REPO_SUITE:     stable" \
        "REPO_COMPONENT: main" \
        "PACKAGE:        code" \
        "Installed:      no"

    mp_run info vscode

    assert_status 0
    assert_eq "${expected%$'\n'}" "$RUN_STDOUT"
    assert_eq "" "$RUN_STDERR"
}

test_notes_end_the_block() {
    use_catalog basic
    cp -r -- "$MP_MODULES" "$SANDBOX/copy"
    export MP_MODULES="$SANDBOX/copy"
    printf 'Run this once:\n\n  code login' > "$MP_MODULES/vscode/NOTES.txt"

    mp_run info vscode
    assert_status 0
    assert_contains "$RUN_STDOUT" $'Installed:      no\n\nNotes for vscode:\n  Run this once:\n\n    code login'

    mp_run info vscode --porcelain
    assert_not_contains "$RUN_STDOUT" "Run this once"
}

test_aliases_resolve_and_modules_follow_argument_order_once() {
    use_catalog basic

    mp_run info code htop vscode

    assert_status 0
    assert_contains "$RUN_STDOUT" $'Installed:      no\n\nID:          htop'
    assert_eq 2 "$(grep -c '^ID:' <<< "$RUN_STDOUT")"
}

test_porcelain_rows_follow_the_schema_order() {
    local expected

    use_catalog basic
    printf -v expected 'apache-maven\t%s\t%s\n' \
        NAME "Apache Maven" \
        DESCRIPTION "Build tool for Java projects." \
        CATEGORY dev \
        TAG java \
        SOURCE github \
        STRATEGY archive \
        REPOSITORY apache/maven \
        ASSET "apache-maven-{VERSION}-bin.tar.gz" \
        ARCHIVE_ROOT "*" \
        BIN bin/mvn \
        KEEP_PATH conf/settings.xml \
        KEEP_PATH conf/toolchains.xml \
        INSTALLED 0

    mp_run info --porcelain apache-maven

    assert_status 0
    assert_eq "${expected%$'\n'}" "$RUN_STDOUT"
}

test_questions_end_the_block_and_the_rows() {
    use_catalog questions

    mp_run info code htop

    assert_status 0
    assert_contains "$RUN_STDOUT" $'PACKAGE:     {CHANNEL}\nQuestions:   CHANNEL (choice)\nInstalled:   no\n\nID:          htop'
    assert_eq 1 "$(grep -c '^Questions:' <<< "$RUN_STDOUT")"

    mp_run info mysql-server
    assert_status 0
    assert_contains "$RUN_STDOUT" "Questions:   CHANNEL (choice), CUSTOM_PORT (confirm), PORT (number), DATA_DIR (text)"

    mp_run info --porcelain code htop nerd-font
    assert_status 0
    assert_contains "$RUN_STDOUT" $'vscode\tPACKAGE\t{CHANNEL}\nvscode\tQUESTION\tCHANNEL\nvscode\tINSTALLED\t0\nhtop\tNAME\thtop'
    assert_contains "$RUN_STDOUT" \
        $'nerd-font\tQUESTION\tMORE\nnerd-font\tQUESTION\tFAMILY\nnerd-font\tQUESTION\tEXTRA'
    assert_not_contains "$RUN_STDOUT" $'htop\tQUESTION'
}

test_broken_questions_make_the_target_invalid() {
    __copy_catalog
    printf '{\n' > "$MP_MODULES/vscode/questions.json"

    mp_run info vscode htop

    assert_status 1
    assert_not_contains "$RUN_STDOUT" "vscode"
    assert_contains "$RUN_STDOUT" "ID:          htop"
    assert_contains "$RUN_STDERR" "[vscode] questions.json: not valid JSON"
}

test_unknown_module_prints_nothing_and_exits_2() {
    use_catalog basic

    mp_run info htop nope

    assert_status 2
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "module not found: nope"
}

test_folder_without_module_conf_is_not_found() {
    __copy_catalog
    mkdir -- "$MP_MODULES/gone" "$MP_MODULES/code"

    mp_run info htop gone
    assert_status 2
    assert_eq "" "$RUN_STDOUT"
    assert_eq "[ERR ] module not found: gone" "$RUN_STDERR"

    # An alias still works when a folder with its name was left behind.
    mp_run info code
    assert_status 0
    assert_contains "$RUN_STDOUT" "vscode"
    assert_eq "" "$RUN_STDERR"
}

test_usage_errors_exit_2() {
    use_catalog basic

    mp_run info
    assert_status 2
    assert_contains "$RUN_STDERR" "No module given"

    mp_run info --porcelain
    assert_status 2

    mp_run info --bogus htop
    assert_status 2
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "Unknown option: --bogus"
}

test_invalid_target_is_not_printed_and_exits_1() {
    use_catalog broken

    mp_run info half-done htop

    assert_status 1
    assert_contains "$RUN_STDOUT" "ID:          htop"
    assert_not_contains "$RUN_STDOUT" "half-done"
    assert_contains "$RUN_STDERR" "[half-done]"
}

test_alias_collision_is_an_invalid_target() {
    __copy_catalog
    printf 'ALIAS=code\n' >> "$MP_MODULES/htop/module.conf"

    mp_run info htop

    assert_status 1
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "[htop] alias code is also used by module vscode"
}

test_invalid_module_not_asked_for_keeps_exit_0() {
    use_catalog broken

    mp_run info htop

    assert_status 0
    assert_contains "$RUN_STDOUT" "ID:          htop"
    assert_contains "$RUN_STDERR" "[half-done]"
}

test_broken_category_file_shows_the_id_and_exits_1() {
    __copy_catalog
    printf 'NAME=x\n' > "$MP_CATEGORIES/tui.conf"

    mp_run info htop

    assert_status 1
    assert_contains "$RUN_STDOUT" "Category:    tui"
    assert_contains "$RUN_STDERR" "tui.conf: missing required key DESCRIPTION"
}

test_folder_that_is_not_a_folder_is_an_error() {
    use_catalog basic

    MP_MODULES="$SANDBOX/missing" mp_run info htop

    assert_status 1
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "MP_MODULES is not a folder"
}

# Records htop with this version, or without one: __record_htop [version].
__record_htop() {
    mkdir -p -- "$MP_STATE_DIR/registry"
    printf '%s\n' ${1:+"VERSION=$1"} INSTALLED_AT=2026-12-22T10:15:00+07:00 SOURCE=native STRATEGY=package \
        PACKAGE=htop > "$MP_STATE_DIR/registry/htop.conf"
}

# Checks the end of the last output: __assert_end <text>.
__assert_end() {
    assert_eq "$1" "$(tail -n "$(wc -l <<< "$1")" <<< "$RUN_STDOUT")"
}

test_installed_module_shows_its_version_and_date() {
    local rows

    use_catalog basic
    __record_htop 3.3
    mock_reply dpkg-query 0 --stdout $'installed\t3.3\n'
    printf -v rows 'htop\t%s\t%s\n' INSTALLED 1 INSTALLED_VERSION 3.3 RECORDED_VERSION 3.3 \
        INSTALLED_AT 2026-12-22T10:15:00+07:00 HELD 0

    mp_run info htop
    assert_status 0
    __assert_end "Installed:   yes (3.3, 2026-12-22)"
    assert_eq "" "$RUN_STDERR"

    mp_run info htop --porcelain
    assert_status 0
    __assert_end "${rows%$'\n'}"
}

test_version_that_differs_from_the_record_is_a_warning() {
    use_catalog basic
    __record_htop 3.3
    mock_reply dpkg-query 0 --stdout $'installed\t3.4\n'

    mp_run info htop
    assert_status 0
    __assert_end "Installed:   yes (3.4, recorded 3.3, 2026-12-22)"
    assert_eq "[WARN] [htop] the installed version 3.4 differs from the recorded 3.3" "$RUN_STDERR"

    mp_run info htop --porcelain
    assert_contains "$RUN_STDOUT" $'htop\tINSTALLED_VERSION\t3.4\nhtop\tRECORDED_VERSION\t3.3'

    __record_htop
    mp_run info htop
    __assert_end "Installed:   yes (3.4, 2026-12-22)"
    assert_eq "" "$RUN_STDERR"
}

test_recorded_module_whose_package_is_gone_is_not_installed() {
    use_catalog basic
    __record_htop 3.3
    mock_reply dpkg-query 1

    mp_run info htop --porcelain

    assert_status 0
    __assert_end $'htop\tPACKAGE\thtop\nhtop\tINSTALLED\t0'
}

test_installed_sh_can_find_a_module_that_is_not_recorded() {
    __copy_catalog
    printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 0\n' > "$MP_MODULES/apache-maven/installed.sh"

    mp_run info apache-maven

    assert_status 0
    __assert_end "Installed:    yes"
    assert_eq "" "$(find "$TMPDIR" -name 'mp-*')" "work directories are deleted"
}

test_failed_detection_leaves_the_state_out_and_exits_1() {
    use_catalog basic
    __record_htop 3.3
    mock_reply dpkg-query 2

    mp_run info htop vscode

    assert_status 1
    assert_contains "$RUN_STDOUT" $'PACKAGE:     htop\n\nID:             vscode'
    assert_contains "$RUN_STDERR" "dpkg-query failed with status 2"
}

# Gives every lookup of --latest its reply: __mock_latest <installed> <latest>.
__mock_latest() {
    mock_reply dpkg-query 0 --stdout "installed"$'\t'"$1"$'\n'
    mock_reply dpkg-query 0 --stdout $'htop\tinstall\tinstalled\t'"$1"$'\n' --args "*Status-Want*"
    mock_reply apt-cache 0 --stdout $'htop:\n  Installed: '"$1"$'\n  Candidate: '"$2"$'\n'
    mock_reply dpkg 0 --args "--compare-versions $2 gt $1"
    mkdir -p -- "$SANDBOX/root/var/lib/apt/lists/partial"
}

test_latest_version_is_shown_on_request() {
    use_catalog basic
    __record_htop 3.3
    __mock_latest 3.3 3.4

    mp_run info htop --latest
    assert_status 0
    __assert_end "Installed:   yes (3.3, latest 3.4, 2026-12-22)"
    assert_eq "" "$RUN_STDERR"

    mp_run info htop --latest --porcelain
    assert_status 0
    __assert_end $'htop\tINSTALLED_AT\t2026-12-22T10:15:00+07:00\nhtop\tLATEST_VERSION\t3.4\nhtop\tHELD\t0'
}

# Records apache-maven, which its installed.sh finds.
__record_maven() {
    __copy_catalog
    printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 0\n' > "$MP_MODULES/apache-maven/installed.sh"
    mkdir -p -- "$MP_STATE_DIR/registry"
    printf '%s\n' VERSION=3.9 INSTALLED_AT=2026-12-22T10:15:00+07:00 SOURCE=github STRATEGY=archive \
        > "$MP_STATE_DIR/registry/apache-maven.conf"
}

test_latest_version_of_a_release() {
    __record_maven
    mock_redirect https://github.com/apache/maven/releases/latest \
        https://github.com/apache/maven/releases/tag/maven-3.10

    mp_run info apache-maven --latest

    assert_status 0
    __assert_end "Installed:    yes (3.9, latest maven-3.10, 2026-12-22)"
    assert_eq "" "$RUN_STDERR"
    assert_eq "" "$(find "$TMPDIR" -name 'mp-*')" "work directories are deleted"
}

test_ctrl_c_during_the_lookup() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("checking versions: 0/1" $'\x03')

    __record_maven
    rm -- "$SANDBOX/bin/curl"
    printf '#!/usr/bin/env bash\nexec sleep 5\n' > "$SANDBOX/bin/curl"
    chmod +x -- "$SANDBOX/bin/curl"

    run_dialog steps "$HARNESS_REPO_DIR/mp" info apache-maven --latest

    assert_status 130
    assert_not_contains "$RUN_STDOUT" "Installed:"
    assert_eq "" "$(find "$TMPDIR" -name 'mp-*')" "work directories are deleted"
}

test_latest_version_is_not_looked_up_without_the_option() {
    use_catalog basic
    __record_htop 3.3
    mock_reply dpkg-query 0 --stdout $'installed\t3.3\n'

    # A call of apt-cache has no reply here, and would fail the test.
    mp_run info htop --porcelain

    assert_status 0
    assert_not_contains "$RUN_STDOUT" LATEST_VERSION
}

test_latest_version_of_a_module_that_is_not_installed() {
    use_catalog basic

    mp_run info htop --latest

    assert_status 0
    __assert_end "Installed:   no"
    assert_eq "" "$RUN_STDERR"
    assert_mock_log ""
}

test_failed_lookup_still_shows_the_module() {
    use_catalog basic
    __record_htop 3.3
    __mock_latest 3.3 3.4
    mock_reply apt-cache 0

    mp_run info htop --latest

    assert_status 1
    __assert_end "Installed:   yes (3.3, 2026-12-22)"
    assert_eq "[ERR ] [htop] APT has no version of package htop to install" "$RUN_STDERR"
}

test_a_hold_is_shown() {
    __copy_catalog
    __record_htop 3.3
    __mock_latest 3.3 3.4
    mock_hold htop

    mp_run info htop
    assert_status 0
    __assert_end "Installed:   yes (3.3, on hold, 2026-12-22)"

    mp_run info htop --latest
    assert_status 0
    __assert_end "Installed:   yes (3.3, latest 3.4, on hold, 2026-12-22)"

    mp_run info htop --porcelain
    __assert_end $'htop\tINSTALLED_AT\t2026-12-22T10:15:00+07:00\nhtop\tHELD\t1'

    # A strategy whose hold is in the registry.
    printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 0\n' > "$MP_MODULES/apache-maven/installed.sh"
    printf '%s\n' VERSION=3.9 INSTALLED_AT=2026-12-22T10:15:00+07:00 SOURCE=github STRATEGY=archive HOLD=1 \
        > "$MP_STATE_DIR/registry/apache-maven.conf"
    mp_run info apache-maven
    assert_status 0
    __assert_end "Installed:    yes (3.9, on hold, 2026-12-22)"
    mp_run info apache-maven --porcelain
    __assert_end $'apache-maven\tHELD\t1'

    # Not recorded, or not installed.
    rm -- "$MP_STATE_DIR/registry/apache-maven.conf"
    mock_reply dpkg-query 1
    mp_run info apache-maven htop --porcelain
    assert_status 0
    assert_not_contains "$RUN_STDOUT" HELD
}

run_tests
