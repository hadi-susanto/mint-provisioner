#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

test_system_path_adds_the_prefix() {
    use_lib core/system.sh

    run_cmd mp_system_path /etc/apt/file
    assert_status 0
    assert_eq "$SANDBOX/root/etc/apt/file" "$RUN_STDOUT"

    unset MP_SYSTEM_ROOT
    run_cmd mp_system_path /etc/apt/file
    assert_eq "/etc/apt/file" "$RUN_STDOUT"
}

# Writes the os-release of the sandbox.
__os_release() {
    mkdir -p -- "$SANDBOX/root/etc"
    printf '%s' "$1" > "$SANDBOX/root/etc/os-release"
}

test_ubuntu_codename_on_mint_and_ubuntu() {
    use_lib core/system.sh
    local codename

    __os_release $'NAME="Linux Mint"\nVERSION_CODENAME=zena\nUBUNTU_CODENAME=noble\n'
    ubuntu_codename codename
    assert_eq noble "$codename"

    # Quoted, and the last line without a newline.
    __os_release $'VERSION_CODENAME=jammy\nUBUNTU_CODENAME="jammy"'
    ubuntu_codename codename
    assert_eq jammy "$codename"
}

test_unknown_ubuntu_codename_is_an_error() {
    use_lib core/system.sh
    local codename=old

    run_cmd ubuntu_codename codename
    assert_status 1
    assert_eq "" "$codename"
    assert_contains "$RUN_STDERR" "/etc/os-release has no UBUNTU_CODENAME"

    # The file is data, so nothing in it runs.
    # shellcheck disable=SC2016 # the text is never expanded
    __os_release 'UBUNTU_CODENAME=$(touch ran)'
    run_cmd ubuntu_codename codename
    assert_status 1
    assert_no_file ran
}

test_ubuntu_version_on_mint_and_ubuntu() {
    use_lib core/system.sh
    local version

    # Mint's own version is not that of Ubuntu.
    __os_release $'ID=linuxmint\nID_LIKE="ubuntu debian"\nVERSION_ID="22.3"\n'
    mkdir -- "$SANDBOX/root/etc/upstream-release"
    printf 'DISTRIB_ID=Ubuntu\nDISTRIB_RELEASE=24.04\nDISTRIB_CODENAME=noble\n' \
        > "$SANDBOX/root/etc/upstream-release/lsb-release"
    ubuntu_version version
    assert_eq 24.04 "$version"

    # In any order, quoted, and the last line without a newline.
    rm -r -- "$SANDBOX/root/etc/upstream-release"
    __os_release $'VERSION_ID="26.04"\nID=ubuntu'
    ubuntu_version version
    assert_eq 26.04 "$version"
}

test_unknown_ubuntu_version_is_an_error() {
    use_lib core/system.sh
    local version
    local text

    # No file, Mint without the file for Ubuntu, and Ubuntu without a version.
    # shellcheck disable=SC2016 # the text is never expanded
    for text in "" $'ID=linuxmint\nID_LIKE=ubuntu\nVERSION_ID="22.3"\n' $'ID=ubuntu\nVERSION_ID=$(touch ran)\n'; do
        if [[ -n "$text" ]]; then
            __os_release "$text"
        fi

        version=old
        run_cmd ubuntu_version version
        assert_status 1
        assert_eq "" "$version"
        assert_eq "[ERR ] cannot find the version of Ubuntu in /etc/upstream-release/lsb-release or /etc/os-release" \
            "$RUN_STDERR"
    done

    assert_no_file ran
}

test_architecture_is_asked_once() {
    use_lib core/system.sh
    local architecture

    mock_reply dpkg 0 --stdout $'arm64\n'
    system_architecture architecture
    assert_eq arm64 "$architecture"

    architecture=""
    system_architecture architecture
    assert_eq arm64 "$architecture"
    assert_mock_log "dpkg --print-architecture"
}

test_unknown_architecture_is_an_error() {
    use_lib core/system.sh
    local architecture=old

    mock_reply dpkg 1
    run_cmd system_architecture architecture
    assert_status 1
    assert_eq "" "$architecture"
    assert_eq "[ERR ] cannot find the architecture of the system" "$RUN_STDERR"

    # A failure is not kept.
    mock_reply dpkg 0 --stdout $'amd64\n'
    system_architecture architecture
    assert_eq amd64 "$architecture"
}

test_write_creates_folders_and_replaces_with_mode_644() {
    use_lib core/system.sh
    umask 077
    printf 'one' > "$TMPDIR/source file"

    system_write "$TMPDIR/source file" /etc/apt/keyrings/mp-x.gpg
    assert_file "$SANDBOX/root/etc/apt/keyrings/mp-x.gpg" --content "one"
    assert_eq "644" "$(stat -c %a -- "$SANDBOX/root/etc/apt/keyrings/mp-x.gpg")"
    assert_eq "sudo install" "$(cut -d ' ' -f 1,2 "$MOCK_LOG")"

    printf 'two' > "$TMPDIR/source file"
    system_write "$TMPDIR/source file" /etc/apt/keyrings/mp-x.gpg
    assert_file "$SANDBOX/root/etc/apt/keyrings/mp-x.gpg" --content "two"
}

test_write_failure_is_logged() {
    use_lib core/system.sh

    run_cmd system_write "$TMPDIR/none" /etc/file

    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] cannot write /etc/file"
    assert_no_file "$SANDBOX/root/etc/file"
}

test_remove_deletes_and_accepts_a_missing_file() {
    use_lib core/system.sh
    mkdir -p -- "$SANDBOX/root/etc"
    : > "$SANDBOX/root/etc/file"
    : > "$SANDBOX/root/etc/other"

    system_remove /etc/file
    assert_no_file "$SANDBOX/root/etc/file"
    assert_file "$SANDBOX/root/etc/other"
    assert_mock_log "sudo rm -f -- $SANDBOX/root/etc/file"

    run_cmd system_remove /etc/file
    assert_status 0
}

test_remove_failure_is_logged() {
    use_lib core/system.sh
    mkdir -p -- "$SANDBOX/root/etc/folder"

    run_cmd system_remove /etc/folder

    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] cannot delete /etc/folder"
}

test_relative_path_is_refused_without_sudo() {
    use_lib core/system.sh
    : > "$TMPDIR/source"

    run_cmd mp_system_path etc/file
    assert_status 1
    assert_eq "" "$RUN_STDOUT"
    assert_eq "[ERR ] system path must be absolute: etc/file" "$RUN_STDERR"

    run_cmd system_write "$TMPDIR/source" etc/file
    assert_status 1

    run_cmd system_remove ""
    assert_status 1

    assert_mock_log ""
}

run_tests
