#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# A copy of a fixture catalog in the sandbox, for tests that change it: __copy_catalog <name>.
__copy_catalog() {
    cp -r -- "$HARNESS_TESTS_DIR/fixtures/catalogs/$1" "$SANDBOX/catalog"
    export MP_MODULES="$SANDBOX/catalog/modules"
    export MP_CATEGORIES="$SANDBOX/catalog/categories"
}

# Records a module as installed, with the package named after it: __record <id> [strategy].
__record() {
    mkdir -p -- "$MP_STATE_DIR/registry"
    printf '%s\n' VERSION=1 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=native "STRATEGY=${2:-package}" "PACKAGE=$1" \
        > "$MP_STATE_DIR/registry/$1.conf"
}

# Gives a module an installed.sh that ends with these lines: __installed_sh <id> <lines>.
__installed_sh() {
    printf '#!/usr/bin/env bash\nset -euo pipefail\n%s\n' "$2" > "$MP_MODULES/$1/installed.sh"
}

test_detect_uses_the_registry_and_the_packages() {
    use_lib dispatch/detect.sh
    use_catalog basic

    run_cmd detect_module htop
    assert_status 1
    assert_eq "" "$RUN_STDERR"
    # A package installed outside mp does not count, so dpkg is not asked.
    assert_mock_log ""

    __record htop
    mock_reply dpkg-query 0 --stdout $'installed\t1\n'
    run_cmd detect_module htop
    assert_status 0

    mock_reply dpkg-query 1
    run_cmd detect_module htop
    assert_status 1
}

test_detect_errors() {
    use_lib dispatch/detect.sh
    use_catalog basic

    __record htop archive
    run_cmd detect_module htop
    assert_status 2
    assert_contains "$RUN_STDERR" "[htop] strategy archive is not supported yet"

    printf 'BOGUS\n' > "$MP_STATE_DIR/registry/htop.conf"
    run_cmd detect_module htop
    assert_status 2
    assert_contains "$RUN_STDERR" "htop.conf"
}

test_installed_sh_replaces_the_registry() {
    local status

    use_lib dispatch/detect.sh
    __copy_catalog basic
    __record htop

    for status in 0 1; do
        __installed_sh htop "exit $status"
        run_cmd detect_module htop
        assert_status "$status"
        assert_eq "" "$RUN_STDERR"
    done

    __installed_sh htop 'exit 3'
    run_cmd detect_module htop
    assert_status 2
    assert_eq "[ERR ] [htop] installed.sh failed with status 3" "$RUN_STDERR"
}

run_tests
