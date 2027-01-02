#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __FINGERPRINT=BC528686B50D79E339D3721CEB3E94ADBE1229CF
readonly __SOURCES=/etc/apt/sources.list.d
readonly __KEYS=/etc/apt/keyrings

# Loads the library with a repository in `config`, an empty `record`, and replies for a download that works.
# shellcheck disable=SC2034 # read through namerefs
__setup() {
    use_lib pkg/apt-repo.sh
    ROOT="$SANDBOX/root"
    WORK="$SANDBOX/work"
    mkdir -p -- "$WORK"
    config=(
        [REPO_KEY_URL]="https://example.com/key.asc" [REPO_URL]="https://example.com/repos/code"
        [REPO_SUITE]=stable [REPO_COMPONENT]=main
    )
    record=()
    __configured
    mock_reply curl 0 --stdout "armored key"
    mock_reply dpkg 0 --stdout $'amd64\n'
    mock_reply gpg 0 --args "*--dearmor*" --stdout "binary key"
    __key_has "$__FINGERPRINT"
}

# Sets the rows that APT reports for the configured sources: __configured <row>...
__configured() {
    local rows=""

    if (( $# > 0 )); then
        printf -v rows '%s\n' "$@"
    fi

    mock_reply apt-get 0 --args "indextargets --no-release-info *" --stdout "$rows"
}

# Makes gpg show a key with this fingerprint, and a subkey.
__key_has() {
    mock_reply gpg 0 --args "*--show-keys*" \
        --stdout $'pub:-:2048:1:EB3E94ADBE1229CF::::::\nfpr:::::::::'"$1"$':\nsub:-:\nfpr:::::::::AAAA:\n'
}

# Puts a file on the system: __put <path> <content>.
__put() {
    mkdir -p -- "$(dirname -- "$ROOT$1")"
    printf '%s\n' "$2" > "$ROOT$1"
}

# Checks that apt_repo_add used the repository of the user and changed nothing.
__assert_used() {
    record=()
    run_cmd apt_repo_add vscode config "$WORK" record
    assert_status 0
    assert_eq 0 "${#record[@]}"
    assert_no_file "$ROOT$__SOURCES/mp-vscode.sources"
    assert_no_file "$ROOT$__KEYS/mp-vscode.gpg"
}

# Checks that apt_repo_add fails with this message and leaves neither files nor a record.
__assert_refused() {
    run_cmd apt_repo_add vscode config "$WORK" record
    assert_status 1
    assert_contains "$RUN_STDERR" "$1"
    assert_eq 0 "${#record[@]}"
    assert_no_file "$ROOT$__SOURCES/mp-vscode.sources"
    assert_no_file "$ROOT$__KEYS/mp-vscode.gpg"
}

test_add_writes_and_records_both_files() {
    local -A config record

    __setup
    apt_repo_add vscode config "$WORK" record

    assert_file "$ROOT$__KEYS/mp-vscode.gpg" --content "binary key"
    assert_file "$ROOT$__SOURCES/mp-vscode.sources" --content "Types: deb
URIs: https://example.com/repos/code
Suites: stable
Components: main
Architectures: amd64
Signed-By: /etc/apt/keyrings/mp-vscode.gpg"
    assert_eq 2 "${#record[@]}"
    assert_eq "$__SOURCES/mp-vscode.sources" "${record[APT_SOURCE]}"
    assert_eq "$__KEYS/mp-vscode.gpg" "${record[APT_KEY]}"
    assert_contains "$(< "$MOCK_LOG")" "curl -fsSL -- https://example.com/key.asc"
    # Without --homedir gpg creates files in ~/.gnupg.
    assert_eq 2 "$(grep -c "^gpg --homedir $WORK/" "$MOCK_LOG")"
    assert_eq 2 "$(grep -c "^gpg" "$MOCK_LOG")"
}

test_add_and_remove_make_the_lists_stale() {
    local -A config record

    __setup
    mock_reply apt-get 0 --args update
    mkdir -p -- "$ROOT/var/lib/apt/lists/partial"

    apt_repo_add vscode config "$WORK" record
    : > "$MOCK_LOG"
    apt_update_if_needed
    assert_mock_log $'sudo apt-get update\napt-get update'

    apt_repo_remove vscode "${record[APT_SOURCE]}" "${record[APT_KEY]}"
    : > "$MOCK_LOG"
    apt_update_if_needed
    assert_mock_log $'sudo apt-get update\napt-get update'
}

test_flat_repository_has_no_component() {
    local -A config record

    __setup
    config[REPO_SUITE]=/
    unset 'config[REPO_COMPONENT]'
    apt_repo_add vscode config "$WORK" record
    assert_contains "$(< "$ROOT$__SOURCES/mp-vscode.sources")" $'Suites: /\nArchitectures: amd64'

    __setup
    config[REPO_COMPONENT]="non-free contrib"
    apt_repo_add vscode config "$WORK" record
    assert_contains "$(< "$ROOT$__SOURCES/mp-vscode.sources")" $'Suites: stable\nComponents: non-free contrib\n'
}

test_component_that_does_not_fit_is_refused() {
    local -A config record

    __setup
    config[REPO_SUITE]=/
    __assert_refused "[vscode] REPO_COMPONENT is not valid"

    __setup
    unset 'config[REPO_COMPONENT]'
    __assert_refused "[vscode] missing required key REPO_COMPONENT"
}

test_bad_keys_are_refused() {
    local -A config record

    __setup
    mock_reply curl 22
    __assert_refused "[vscode] cannot download the APT key https://example.com/key.asc"

    __setup
    mock_reply gpg 2 --args "*--dearmor*"
    __assert_refused "[vscode] not an OpenPGP key: https://example.com/key.asc"

    # gpg --dearmor accepts some binary files that are not keys.
    __setup
    mock_reply gpg 2 --args "*--show-keys*"
    __assert_refused "[vscode] not an OpenPGP key"

    __setup
    mock_reply gpg 0 --args "*--show-keys*"
    __assert_refused "[vscode] not an OpenPGP key"
}

test_fingerprint_must_match_the_primary_key() {
    local -A config record

    __setup
    config[REPO_KEY_FINGERPRINT]=AAAA
    __assert_refused "has the fingerprint $__FINGERPRINT instead of AAAA"

    __setup
    config[REPO_KEY_FINGERPRINT]="$__FINGERPRINT"
    apt_repo_add vscode config "$WORK" record
    assert_file "$ROOT$__KEYS/mp-vscode.gpg"
}

test_second_key_next_to_the_expected_one_is_refused() {
    local -A config record
    local type

    for type in pub sec; do
        __setup
        config[REPO_KEY_FINGERPRINT]="$__FINGERPRINT"
        mock_reply gpg 0 --args "*--show-keys*" \
            --stdout $'pub:-:\nfpr:::::::::'"$__FINGERPRINT"$':\n'"$type"$':-:\nfpr:::::::::AAAA:\n'
        __assert_refused "holds 2 keys instead of only $__FINGERPRINT"
    done

    # Without an expected fingerprint a repository may have several keys.
    unset 'config[REPO_KEY_FINGERPRINT]'
    apt_repo_add vscode config "$WORK" record
    assert_file "$ROOT$__KEYS/mp-vscode.gpg"
}

test_missing_tools_are_named() {
    local -A config record

    __setup
    mock_missing curl
    __assert_refused "curl is not installed; install it with: sudo apt-get install curl"
    mock_missing gpg
    __assert_refused "gpg is not installed; install it with: sudo apt-get install gpg"
}

test_unknown_architecture_is_an_error() {
    local -A config record

    __setup
    mock_reply dpkg 1
    __assert_refused "cannot find the architecture"
}

test_repository_of_the_user_is_used() {
    local -A config record
    local row
    local file

    __setup

    for row in "https://example.com/repos/code/|stable|main|$__SOURCES/vscode.sources:1" \
        "http://example.com/repos/code|stable|main|$__SOURCES/vscode.list:3" \
        "https://example.com/repos/code//|stable|main|/etc/apt/sources.list:12"; do
        __configured "https://other.example.com/|stable|main|/etc/apt/sources.list:1" "$row"
        __assert_used
        file="${row##*|}"
        assert_contains "$RUN_STDERR" "already configured in ${file%:*}"
    done

    assert_not_contains "$(< "$MOCK_LOG")" "curl"
}

test_every_component_of_the_user_counts() {
    local -A config record

    __setup
    config[REPO_COMPONENT]="main extra"
    __configured "https://example.com/repos/code/|stable|main|/etc/apt/sources.list:1" \
        "https://example.com/repos/code/|stable|extra|/etc/apt/sources.list:1"
    __assert_used

    __configured "https://example.com/repos/code/|stable|main|/etc/apt/sources.list:1"
    __assert_refused "already configured in /etc/apt/sources.list, without the component extra"
}

# APT shows no suite for a flat repository, and leaves $(COMPONENT) as it is.
# shellcheck disable=SC2016 # printed by APT
test_flat_repository_of_the_user_is_used() {
    local -A config record

    __setup
    config[REPO_SUITE]=/
    unset 'config[REPO_COMPONENT]'
    __configured 'https://example.com/repos/code/||$(COMPONENT)|/etc/apt/sources.list.d/a.sources:1'

    __assert_used
}

test_ppa_hosts_are_the_same() {
    local -A config record

    __setup
    config[REPO_URL]=https://ppa.launchpadcontent.net/owner/app/ubuntu
    config[REPO_SUITE]=noble
    __configured "http://ppa.launchpad.net/owner/app/ubuntu/|noble|main|$__SOURCES/owner.list:1"

    __assert_used
}

test_similar_repositories_are_not_the_same() {
    local -A config record

    __setup
    __configured "https://example.com/repos/code-insiders/|stable|main|/etc/apt/sources.list:1" \
        "https://example.com/repos/|stable|main|/etc/apt/sources.list:2" \
        "https://example.com/repos/code/|beta|main|/etc/apt/sources.list:3"

    apt_repo_add vscode config "$WORK" record

    assert_file "$ROOT$__SOURCES/mp-vscode.sources"
}

test_another_module_shares_its_key_path() {
    local -A config record

    __setup
    __put "$__SOURCES/mp-mysql.sources" "Signed-By: $__KEYS/mp-mysql.gpg"
    __put "$__KEYS/mp-mysql.gpg" "old key"
    __configured "https://example.com/repos/code/|stable|other|$__SOURCES/mp-mysql.sources:1"

    apt_repo_add mysql-tools config "$WORK" record

    assert_eq "$__SOURCES/mp-mysql-tools.sources" "${record[APT_SOURCE]}"
    assert_eq "$__KEYS/mp-mysql.gpg" "${record[APT_KEY]}"
    assert_contains "$(< "$ROOT$__SOURCES/mp-mysql-tools.sources")" "Signed-By: $__KEYS/mp-mysql.gpg"
    assert_file "$ROOT$__SOURCES/mp-mysql.sources" --content "Signed-By: $__KEYS/mp-mysql.gpg"
    assert_file "$ROOT$__KEYS/mp-mysql.gpg" --content "binary key"
    assert_no_file "$ROOT$__KEYS/mp-mysql-tools.gpg"

    apt_repo_undo mysql-tools "$WORK"
    assert_no_file "$ROOT$__SOURCES/mp-mysql-tools.sources"
    assert_file "$ROOT$__KEYS/mp-mysql.gpg" --content "old key"
}

test_modules_with_the_same_name_share_both_files() {
    local -A config record

    __setup
    config[APT_SOURCE_NAME]=brave

    apt_repo_add origin config "$WORK" record

    assert_eq "$__SOURCES/mp-brave.sources" "${record[APT_SOURCE]}"
    assert_eq "$__KEYS/mp-brave.gpg" "${record[APT_KEY]}"
    assert_contains "$(< "$ROOT$__SOURCES/mp-brave.sources")" "Signed-By: $__KEYS/mp-brave.gpg"
    assert_no_file "$ROOT$__SOURCES/mp-origin.sources"

    # Another module replaces them, and its failure puts them back.
    printf 'earlier\n' > "$ROOT$__SOURCES/mp-brave.sources"
    mkdir -p -- "$WORK/browser"
    apt_repo_add browser config "$WORK/browser" record
    apt_repo_undo browser "$WORK/browser"

    assert_file "$ROOT$__SOURCES/mp-brave.sources" --content earlier
    assert_file "$ROOT$__KEYS/mp-brave.gpg" --content "binary key"
}

test_a_known_repository_needs_no_second_update() {
    local -A config record

    __setup
    mock_reply apt-get 0 --args "update*"
    config[APT_SOURCE_NAME]=brave
    apt_repo_add browser config "$WORK" record
    apt_update_if_needed
    : > "$MOCK_LOG"
    record=()

    apt_repo_add origin config "$WORK" record
    apt_update_if_needed

    assert_eq "$__SOURCES/mp-brave.sources $__KEYS/mp-brave.gpg" "${record[APT_SOURCE]} ${record[APT_KEY]}"
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo

    # A new key does.
    mock_reply gpg 0 --args "*--dearmor*" --stdout "renewed key"
    apt_repo_add origin config "$WORK" record
    apt_update_if_needed

    assert_contains "$(cat -- "$MOCK_LOG")" "apt-get update"
    assert_file "$ROOT$__KEYS/mp-brave.gpg" --content "renewed key"
}

# The lists of an earlier run may be days old, and a repository may no longer have the packages that they name.
test_a_known_repository_is_updated_once_per_run() {
    local -A config record

    __setup
    mock_reply apt-get 0 --args "update*"
    apt_repo_add vscode config "$WORK" record
    __APT_STALE=0

    apt_repo_add vscode config "$WORK" record
    apt_update_if_needed

    assert_contains "$(cat -- "$MOCK_LOG")" "apt-get update"
}

test_strange_key_path_of_another_module_is_refused() {
    local -A config record

    __setup
    __put "$__SOURCES/mp-mysql.sources" "Signed-By: $__KEYS/../../passwd"
    __configured "https://example.com/repos/code/|stable|main|$__SOURCES/mp-mysql.sources:1"

    __assert_refused "$__SOURCES/mp-mysql.sources has no Signed-By with a key of mp"
}

test_own_file_is_replaced_and_can_be_restored() {
    local -A config record

    __setup
    __put "$__SOURCES/mp-vscode.sources" "old source"
    __put "$__KEYS/mp-vscode.gpg" "old key"
    __configured "https://old.example.com/|stable|main|$__SOURCES/mp-vscode.sources:1"

    apt_repo_add vscode config "$WORK" record
    assert_contains "$(< "$ROOT$__SOURCES/mp-vscode.sources")" "URIs: https://example.com/repos/code"
    assert_file "$ROOT$__KEYS/mp-vscode.gpg" --content "binary key"

    apt_repo_undo vscode "$WORK"
    assert_file "$ROOT$__SOURCES/mp-vscode.sources" --content "old source"
    assert_file "$ROOT$__KEYS/mp-vscode.gpg" --content "old key"

    # A second undo has nothing to do.
    : > "$MOCK_LOG"
    apt_repo_undo vscode "$WORK"
    assert_mock_log ""
}

# APT may show only one of two files with the same component, so the key path comes from the module's own file.
test_reinstall_keeps_a_shared_key_path() {
    local -A config record

    __setup
    __put "$__SOURCES/mp-vscode.sources" "URIs: https://example.com/repos/code/
Suites: stable
Signed-By: $__KEYS/mp-other.gpg"
    __configured "https://example.com/repos/code/|stable|main|$__SOURCES/mp-vscode.sources:1"

    apt_repo_add vscode config "$WORK" record

    assert_eq "$__KEYS/mp-other.gpg" "${record[APT_KEY]}"
    assert_contains "$(< "$ROOT$__SOURCES/mp-vscode.sources")" "Signed-By: $__KEYS/mp-other.gpg"
}

test_own_file_is_replaced_before_one_of_the_user_is_used() {
    local -A config record

    __setup
    __put "$__SOURCES/mp-vscode.sources" $'URIs: https://old.example.com\nSuites: stable'
    __configured "https://example.com/repos/code/|stable|main|/etc/apt/sources.list:1"

    apt_repo_add vscode config "$WORK" record

    assert_eq "$__KEYS/mp-vscode.gpg" "${record[APT_KEY]}"
    assert_contains "$(< "$ROOT$__SOURCES/mp-vscode.sources")" "URIs: https://example.com/repos/code"
}

test_undo_deletes_new_files() {
    local -A config record

    __setup
    apt_repo_add vscode config "$WORK" record
    apt_repo_undo vscode "$WORK"

    assert_no_file "$ROOT$__SOURCES/mp-vscode.sources"
    assert_no_file "$ROOT$__KEYS/mp-vscode.gpg"
}

test_undo_without_a_change_does_nothing() {
    # shellcheck disable=SC2034 # filled by __setup
    local -A config record

    __setup
    apt_repo_undo vscode "$WORK"

    assert_mock_log ""
}

test_unreadable_sources_stop_before_any_change() {
    local -A config record

    __setup
    mock_reply apt-get 100

    __assert_refused "APT cannot read its configured sources"
    assert_not_contains "$(< "$MOCK_LOG")" "sudo"
}

test_a_change_that_apt_cannot_read_is_undone() {
    local -A config record

    __setup
    # Fails as soon as the new source exists, as a conflicting Signed-By does.
    rm -- "$SANDBOX/bin/apt-get"
    printf '#!/usr/bin/env bash\n[[ ! -e "%s" ]]\n' "$ROOT$__SOURCES/mp-vscode.sources" > "$SANDBOX/bin/apt-get"
    chmod +x -- "$SANDBOX/bin/apt-get"

    __assert_refused "cannot add the APT repository https://example.com/repos/code"
}

test_failed_write_is_undone() {
    local -A config record

    __setup
    # A folder in the place of the source file: the key is written first, then the source fails.
    mkdir -p -- "$ROOT$__SOURCES/mp-vscode.sources"
    run_cmd apt_repo_add vscode config "$WORK" record

    assert_status 1
    assert_contains "$RUN_STDERR" "cannot add the APT repository"
    assert_contains "$(< "$MOCK_LOG")" "sudo install"
    assert_no_file "$ROOT$__KEYS/mp-vscode.gpg"
    assert_eq 0 "${#record[@]}"
}

# Sets the sources whose package list APT downloaded: __downloaded <row>...
__downloaded() {
    local rows

    printf -v rows '%s\n' "$@"
    mock_reply apt-get 0 --args "indextargets --format *" --stdout "$rows"
}

# Runs apt_repo_check on the source that apt_repo_add wrote and checks its status.
__assert_check() {
    run_cmd apt_repo_check vscode "$__SOURCES/mp-vscode.sources"
    assert_status "$1"

    if (( $1 )); then
        assert_eq "[ERR ] [vscode] APT did not download the package list of $__SOURCES/mp-vscode.sources" "$RUN_STDERR"
    fi
}

test_check_finds_a_downloaded_source() {
    local -A config record

    __setup
    apt_repo_add vscode config "$WORK" record

    __downloaded "https://example.com/repos/code/|stable|main|$__SOURCES/mp-vscode.sources:1"
    __assert_check 0

    # Two modules with the same component: APT shows the file of the other one.
    __downloaded "https://example.com/repos/code/|stable|main|$__SOURCES/mp-other.sources:1"
    __assert_check 0

    __downloaded "https://example.com/repos/other/|stable|main|/etc/apt/sources.list:1"
    __assert_check 1
}

test_check_needs_every_component() {
    local -A config record

    __setup
    config[REPO_COMPONENT]="main extra"
    apt_repo_add vscode config "$WORK" record

    __downloaded "https://example.com/repos/code/|stable|main|$__SOURCES/mp-vscode.sources:1"
    __assert_check 1

    __downloaded "https://example.com/repos/code/|stable|extra|$__SOURCES/mp-vscode.sources:1" \
        "https://example.com/repos/code/|stable|main|$__SOURCES/mp-vscode.sources:1"
    __assert_check 0
}

# shellcheck disable=SC2016 # printed by APT
test_check_finds_a_flat_source() {
    local -A config record

    __setup
    config[REPO_SUITE]=/
    unset 'config[REPO_COMPONENT]'
    apt_repo_add vscode config "$WORK" record

    __downloaded 'https://example.com/repos/code/||$(COMPONENT)|/etc/apt/sources.list.d/mp-vscode.sources:1'
    __assert_check 0
}

test_remove_keeps_a_key_until_its_last_user_is_gone() {
    # shellcheck disable=SC2034 # filled by __setup
    local -A config record

    __setup
    __put "$__SOURCES/mp-mysql.sources" "Signed-By: $__KEYS/mp-mysql.gpg"
    __put "$__SOURCES/mp-mysql-tools.sources" "Signed-By: $__KEYS/mp-mysql.gpg"
    __put "$__KEYS/mp-mysql.gpg" "key"

    run_cmd apt_repo_remove mysql "$__SOURCES/mp-mysql.sources" "$__KEYS/mp-mysql.gpg"
    assert_status 0
    assert_contains "$RUN_STDERR" "keeping $__KEYS/mp-mysql.gpg"
    assert_no_file "$ROOT$__SOURCES/mp-mysql.sources"
    assert_file "$ROOT$__KEYS/mp-mysql.gpg"

    apt_repo_remove mysql-tools "$__SOURCES/mp-mysql-tools.sources" "$__KEYS/mp-mysql.gpg"
    assert_no_file "$ROOT$__SOURCES/mp-mysql-tools.sources"
    assert_no_file "$ROOT$__KEYS/mp-mysql.gpg"

    # Both are gone already.
    run_cmd apt_repo_remove mysql-tools "$__SOURCES/mp-mysql-tools.sources" "$__KEYS/mp-mysql.gpg"
    assert_status 0
}

test_remove_refuses_other_paths() {
    # shellcheck disable=SC2034 # filled by __setup
    local -A config record
    local path

    __setup

    for path in "$__SOURCES/vscode.sources" "$__SOURCES/mp-.sources" "$__SOURCES/../mp-vscode.sources" ""; do
        run_cmd apt_repo_remove vscode "$path" "$__KEYS/mp-vscode.gpg"
        assert_status 1
        assert_contains "$RUN_STDERR" "refusing to delete"
    done

    for path in "$__KEYS/vscode.gpg" "$__KEYS/mp-../x.gpg" "/etc/passwd" "$__KEYS/mp-.gpg" ""; do
        run_cmd apt_repo_remove vscode "$__SOURCES/mp-vscode.sources" "$path"
        assert_status 1
        assert_contains "$RUN_STDERR" "refusing to delete"
    done

    assert_mock_log ""
}

run_tests
