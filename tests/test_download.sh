#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __URL=https://example.com/dl/app.deb
readonly __OPTIONS='--no-conf -x 4 -s 4 --allow-overwrite=true --auto-file-renaming=false --console-log-level=error --summary-interval=0 --download-result=hide'

__setup() {
    use_lib fetch/download.sh
    DIR="$SANDBOX/dl"
    mkdir -- "$DIR"
    printf 'new\n' > "$SANDBOX/published"
    mock_download "$__URL" "$SANDBOX/published"
}

test_a_leftover_is_deleted_without_resume() {
    __setup
    printf 'old\n' > "$DIR/app.deb"
    printf 'control\n' > "$DIR/app.deb.aria2"

    run_cmd download_file app "$__URL" "$DIR" app.deb

    assert_status 0
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "[app] downloading app.deb"
    assert_file "$DIR/app.deb" --content new
    assert_no_file "$DIR/app.deb.aria2"
    assert_mock_log "aria2c $__OPTIONS --show-console-readout=false -d $DIR -o app.deb -- $__URL"
}

test_resume_keeps_a_leftover() {
    __setup
    mock_reply aria2c 3
    printf 'old\n' > "$DIR/app.deb"
    printf 'control\n' > "$DIR/app.deb.aria2"

    run_cmd download_file app "$__URL" "$DIR" app.deb --resume

    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [app] cannot download $__URL"
    assert_file "$DIR/app.deb" --content old
    assert_file "$DIR/app.deb.aria2"
    assert_mock_log "aria2c $__OPTIONS -c --show-console-readout=false -d $DIR -o app.deb -- $__URL"
}

test_output_of_aria2c_goes_to_stderr() {
    __setup
    mock_reply aria2c 3 --stdout "Resource not found"

    run_cmd download_file app "$__URL" "$DIR" app.deb

    assert_status 1
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "Resource not found"
}

# shellcheck disable=SC2016 # expanded by the script
test_progress_is_shown_on_a_terminal() {
    __setup
    printf '%s\n' 'source "$MP_LIB/fetch/download.sh"' 'download_file app "$1" "$2" app.deb' > "$SANDBOX/run.sh"

    run_tty "" bash "$SANDBOX/run.sh" "$__URL" "$DIR"

    assert_status 0
    assert_mock_log "aria2c $__OPTIONS -d $DIR -o app.deb -- $__URL"
}

test_unknown_option() {
    __setup
    run_cmd download_file app "$__URL" "$DIR" app.deb --bogus
    assert_status 2
    assert_mock_log ""
}

run_tests
