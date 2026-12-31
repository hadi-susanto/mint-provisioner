#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __PGCLI=https://pypi.org/pypi/pgcli/json

test_latest_version() {
    use_lib fetch/pypi.sh
    local found=old

    mock_http "$__PGCLI" 0 pypi-pgcli.txt
    pypi_latest_version pgcli found

    assert_eq 4.8.1 "$found"
}

test_a_package_that_does_not_exist() {
    use_lib fetch/pypi.sh
    local found=old

    mock_http "$__PGCLI" 22 pypi-404.txt
    run_cmd pypi_latest_version pgcli found

    assert_status 1
    assert_eq "" "$found"
    assert_contains "$RUN_STDERR" "cannot read $__PGCLI"
}

test_replies_without_a_valid_version() {
    use_lib fetch/pypi.sh
    local found
    local value

    for value in '{}' '{ "info": {} }' '{ "info": { "version": "" } }' '{ "info": { "version": 4 } }' 'x'; do
        mock_reply curl 0 --args "*-- $__PGCLI" --stdout $'HTTP/2 200 \r\n\r\n'"$value"
        found=old
        run_cmd pypi_latest_version pgcli found
        assert_status 1
        assert_eq "" "$found"
        assert_contains "$RUN_STDERR" "$__PGCLI did not send the expected JSON"
    done

    # It would become another argument, or another package.
    for value in '4.8 --user' '-r' '4.8;x' '1,>2'; do
        mock_reply curl 0 --args "*-- $__PGCLI" --stdout $'HTTP/2 200 \r\n\r\n{ "info": { "version": "'"$value"$'" } }'
        found=old
        run_cmd pypi_latest_version pgcli found
        assert_status 1
        assert_eq "" "$found"
        assert_eq "[ERR ] PyPI has no valid version of pgcli: $value" "$RUN_STDERR"
    done
}

run_tests
