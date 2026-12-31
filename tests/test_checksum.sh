#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
readonly __B=BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB

# Looks an asset up and compares the checksum: __assert_sum <expected> <text> <asset>
__assert_sum() {
    local sum=old

    checksum_from_sums "$2" "$3" sum
    assert_eq "$1" "$sum"
}

test_asset_is_found_by_its_whole_name() {
    use_lib fetch/checksum.sh
    local sums="$__B  app.deb.sig
$__A  app.deb
$__B  other-app.deb"

    __assert_sum "$__A" "$sums" app.deb
    __assert_sum "${__B,,}" "$sums" other-app.deb
}

test_marks_folders_and_windows_line_ends() {
    use_lib fetch/checksum.sh

    __assert_sum "$__A" "$__A *app.deb" app.deb
    __assert_sum "$__A" "$__A  ./dist/app.deb" app.deb
    __assert_sum "$__A" "$__A  app.deb"$'\r' app.deb
    __assert_sum "$__A" "$__A  my app.deb" "my app.deb"
}

test_single_checksum_without_a_name() {
    use_lib fetch/checksum.sh

    __assert_sum "$__A" "$__A" app.deb
    __assert_sum "${__B,,}" $'\n'"$__B "$'\r\n' app.deb
}

test_missing_asset_is_an_error() {
    use_lib fetch/checksum.sh
    local sum
    local text

    for text in "" "$__A  other.deb" "$__A"$'\n'"$__B" "${__A:1}  app.deb" "${__A}a  app.deb" "app.deb $__A" \
        "<html>"; do
        sum=old
        run_cmd checksum_from_sums "$text" app.deb sum
        assert_status 1
        assert_eq "" "$sum" "$text"
    done
}

test_a_file_with_another_checksum_is_deleted() {
    local sum

    use_lib fetch/checksum.sh
    printf 'text\n' > app.deb
    sum="$(sha256sum app.deb | cut -d' ' -f1)"

    run_cmd checksum_verify app.deb "$sum"
    assert_status 0
    assert_eq "" "$RUN_STDERR"
    assert_file app.deb

    : > app.deb.aria2
    run_cmd checksum_verify "$SANDBOX/app.deb" "$__A"
    assert_status 1
    assert_eq "[ERR ] app.deb has the checksum $sum instead of $__A, so it is deleted" "$RUN_STDERR"
    assert_no_file app.deb
    assert_no_file app.deb.aria2

    run_cmd checksum_verify "$SANDBOX/app.deb" "$__A"
    assert_status 1
    assert_contains "$RUN_STDERR" "cannot read $SANDBOX/app.deb"
}

test_the_length_tells_the_algorithm() {
    local sum

    use_lib fetch/checksum.sh
    printf 'text\n' > app.tgz
    sum="$(sha512sum app.tgz | cut -d' ' -f1)"

    run_cmd checksum_verify app.tgz "$sum"
    assert_status 0
    assert_eq "" "$RUN_STDERR"

    run_cmd checksum_verify app.tgz "$__A$__A"
    assert_status 1
    assert_eq "[ERR ] app.tgz has the checksum $sum instead of $__A$__A, so it is deleted" "$RUN_STDERR"
    assert_no_file app.tgz
}

run_tests
