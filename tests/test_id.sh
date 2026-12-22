#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

test_valid_ids_pass() {
    use_lib core/id.sh
    local id

    for id in vscode intellij-idea 7zip a a- a--b 0; do
        run_cmd id_is_valid "$id"

        assert_status 0
    done
}

test_invalid_ids_fail() {
    use_lib core/id.sh
    local id

    for id in "" VSCode -vscode vs_code "vs code" vs.code "../x" "x/y" café $'vs\ncode'; do
        run_cmd id_is_valid "$id"

        assert_status 1
        assert_eq "" "$RUN_STDOUT$RUN_STDERR"
    done
}

test_utf8_locale_keeps_ascii_rules() {
    use_lib core/id.sh
    local locale="C.UTF-8"

    if locale -a 2>/dev/null | grep -qix 'en_US.utf8'; then
        locale="en_US.UTF-8"
    fi

    export LC_ALL="$locale"

    run_cmd id_is_valid "café"
    assert_status 1

    run_cmd id_is_valid "vscode"
    assert_status 0
    assert_eq "$locale" "$LC_ALL"
}

run_tests
