#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# SOURCE is a folder with the file app/program.
__setup() {
    use_lib pkg/extract.sh
    SOURCE="$SANDBOX/source"
    mkdir -p -- "$SOURCE/app"
    printf 'text\n' > "$SOURCE/app/program"
}

# Packs the content of SOURCE: __pack <file name> [tar option]...
__pack() {
    if [[ "$1" == *.zip ]]; then
        (cd -- "$SOURCE" && zip -qr "$SANDBOX/$1" -- *)

        return
    fi

    (cd -- "$SOURCE" && tar --force-local "${@:2}" -cf "$SANDBOX/$1" -- *)
}

# tar finds the compression in the content, so a name without an extension works too (D136).
test_formats() {
    local format

    __setup

    for format in "app.tgz -z" "app.txz -J" "app.tar.bz2 -j" "app.tar" "linux64 -z" "with:colon.tar.gz -z" "app.zip"; do
        # shellcheck disable=SC2086 # the name, and the option of tar
        __pack $format
        run_cmd extract_archive app "$SANDBOX/${format% *}" "$SANDBOX/new"
        assert_status 0
        assert_eq "" "$RUN_STDOUT$RUN_STDERR" "$format"
        assert_file "$SANDBOX/new/app/program" --content text
        rm -r -- "$SANDBOX/new"
    done
}

test_unzip_is_needed_only_for_zip() {
    use_lib pkg/extract.sh
    mock_missing unzip

    run_cmd extract_require app app.zip
    assert_status 1
    assert_eq "[ERR ] [app] unzip is not installed; install it with: sudo apt-get install unzip" "$RUN_STDERR"
    run_cmd extract_require app app.tar.gz
    assert_status 0
}

test_a_file_that_is_no_archive() {
    local name

    __setup

    # tar accepts the last one, but finds nothing in it.
    printf '<html>\n' > "$SANDBOX/page.tar.gz"
    printf '<html>\n' > "$SANDBOX/page.zip"
    : > "$SANDBOX/empty.tar.gz"
    printf 'hi\n' | gzip > "$SANDBOX/text.gz"

    for name in page.tar.gz page.zip empty.tar.gz text.gz; do
        run_cmd extract_archive app "$SANDBOX/$name" "$SANDBOX/new.$name"
        assert_status 1

        if [[ "$name" == text.gz ]]; then
            assert_contains "$RUN_STDERR" "[ERR ] [app] text.gz is empty, or not an archive"
        else
            assert_contains "$RUN_STDERR" "[ERR ] [app] cannot extract $name"
        fi
    done
}

test_the_folder_must_be_new() {
    __setup
    __pack app.tar
    mkdir -- "$SANDBOX/new"

    run_cmd extract_archive app "$SANDBOX/app.tar" "$SANDBOX/new"

    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [app] cannot extract app.tar"
    assert_eq "" "$(ls -A -- "$SANDBOX/new")"
}

test_the_user_can_change_what_was_read_only() {
    __setup
    chmod 444 -- "$SOURCE/app/program"
    chmod 555 -- "$SOURCE/app"
    __pack app.tar
    chmod 755 -- "$SOURCE/app"

    extract_archive app "$SANDBOX/app.tar" "$SANDBOX/new"

    printf 'changed\n' > "$SANDBOX/new/app/program"
    rm -r -- "$SANDBOX/new/app"
}

run_tests
