#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Loads the library with an empty catalog and fresh package lists. dpkg finds nothing newer until __newer says so.
__setup() {
    use_lib dispatch/source.sh
    export MP_MODULES="$SANDBOX/modules"
    export MP_CATEGORIES="$SANDBOX/categories"
    mkdir -p -- "$MP_MODULES" "$MP_CATEGORIES" "$MP_STATE_DIR/registry" "$SANDBOX/root/var/lib/apt/lists/partial"
    printf 'NAME=CLI\nDESCRIPTION=x\n' > "$MP_CATEGORIES/cli.conf"
    mock_reply dpkg 1
}

# Adds a module to the catalog and records it with these packages: __module <id> <package>...
__module() {
    local id="$1"
    shift

    mkdir -p -- "$MP_MODULES/$id"
    printf '%s\n' NAME=x DESCRIPTION=x CATEGORY=cli SOURCE=native STRATEGY=package "${@/#/PACKAGE=}" \
        > "$MP_MODULES/$id/module.conf"
    printf '%s\n' VERSION=1 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=native STRATEGY=package "${@/#/PACKAGE=}" \
        > "$MP_STATE_DIR/registry/$id.conf"
}

# Sets what dpkg and APT know: __packages <package>=<wanted>:<installed>:<candidate>...
__packages() {
    local entry
    local wanted
    local installed
    local candidate
    local rows=""
    local policy=""

    for entry in "$@"; do
        IFS=: read -r wanted installed candidate <<< "${entry#*=}"
        rows+="${entry%%=*}"$'\t'"$wanted"$'\tinstalled\t'"$installed"$'\n'
        policy+="${entry%%=*}:"$'\n  Installed: '"$installed"$'\n  Candidate: '"$candidate"$'\n'
    done

    mock_reply dpkg-query 0 --stdout "$rows"
    mock_reply apt-cache 0 --stdout "$policy"
}

# Makes one version newer than another: __newer <version> <than>.
__newer() {
    mock_reply dpkg 0 --args "--compare-versions $1 gt $2"
}

# Loads the catalog and looks up the modules: __find <id>...
# shellcheck disable=SC2034 # read through a nameref
__find() {
    local -a valid
    local -a invalid
    local -a wanted_ids=("$@")

    module_load_all valid invalid
    run_cmd source_find_states wanted_ids
}

# Checks one result: __assert_result <id> <state> <installed> <latest>.
__assert_result() {
    assert_eq "$2|$3|$4" "${SOURCE_STATE[$1]}|${SOURCE_INSTALLED[$1]}|${SOURCE_LATEST[$1]}" "$1"
}

test_sources_that_do_not_exist_yet_are_an_error() {
    local source

    use_lib dispatch/source.sh

    for source in native ppa apt; do
        run_cmd source_check app "$source"
        assert_status 0
    done

    for source in github gitlab external pypi git; do
        run_cmd source_check app "$source"
        assert_status 1
        assert_eq "[ERR ] [app] source $source is not supported yet" "$RUN_STDERR"
    done
}

test_all_modules_are_looked_up_with_one_call_each() {
    __setup
    __module bat bat
    __module htop htop
    __module two one second
    __packages bat=install:1:1 htop=install:3.3:3.4 one=install:1:1 second=install:5:5
    __newer 3.4 3.3

    __find htop bat two

    assert_status 0
    assert_eq "" "$RUN_STDERR"
    __assert_result htop outdated 3.3 3.4
    __assert_result bat up-to-date 1 1
    __assert_result two up-to-date 1 1
    assert_eq 1 "$(grep -c '^apt-cache ' "$MOCK_LOG")"
    assert_eq 1 "$(grep -c '^dpkg-query ' "$MOCK_LOG")"
    # Equal versions are not compared.
    assert_eq 1 "$(grep -c '^dpkg ' "$MOCK_LOG")"

    # Results of the last call only, and dpkg is asked again.
    __packages bat=install:2:2
    __find bat
    __assert_result bat up-to-date 2 2
    assert_eq unset "${SOURCE_STATE[htop]-unset}"
}

test_versions_are_those_of_the_outdated_package() {
    __setup
    __module app one second third
    __packages one=install:1:1 second=install:5:6 third=install:7:8
    __newer 6 5
    __newer 8 7

    __find app

    __assert_result app outdated 5 6
}

test_an_older_candidate_is_not_an_update() {
    __setup
    __module app app
    __packages app=install:2:1

    __find app

    assert_status 0
    __assert_result app up-to-date 2 1
}

test_package_on_hold() {
    __setup
    __module app one second
    __packages one=install:1:2 second=hold:5:6
    __newer 2 1
    __newer 6 5

    # The versions are those of the first outdated package, not of the one on hold.
    __find app
    assert_status 0
    __assert_result app held 1 2
    assert_eq "[INFO] [app] is on hold, so it is not upgraded; end the hold with: mp unhold app" \
        "$RUN_STDERR"

    # One package on hold is enough, also without a newer version of its own (D123).
    __packages one=install:1:2 second=hold:5:5
    : > "$MOCK_LOG"
    __find app
    __assert_result app held 1 2
    assert_eq 1 "$(grep -c '^dpkg-query ' "$MOCK_LOG")"

    # Without any newer version, the hold does not matter.
    __packages one=hold:1:1 second=hold:5:5
    __find app
    __assert_result app up-to-date 1 1
    assert_eq "" "$RUN_STDERR"
}

test_missing_modules() {
    __setup
    __module gone gone
    __module never never
    rm -- "$MP_STATE_DIR/registry/never.conf"
    mock_reply dpkg-query 1

    __find gone never

    assert_status 0
    assert_eq "" "$RUN_STDERR"
    __assert_result gone missing "" ""
    __assert_result never missing "" ""
}

test_a_broken_module_does_not_stop_the_others() {
    __setup
    __module broken broken
    __module changed changed
    __module good good
    __module unknown unknown
    printf 'BOGUS=1\n' >> "$MP_STATE_DIR/registry/broken.conf"
    sed -i 's/^STRATEGY=.*/STRATEGY=archive/' "$MP_STATE_DIR/registry/changed.conf"
    __packages good=install:1:1 unknown=install:1:"(none)"

    __find broken changed good unknown

    assert_status 1
    __assert_result broken error "" ""
    __assert_result changed error "" ""
    __assert_result good up-to-date 1 1
    __assert_result unknown error 1 ""
    assert_contains "$RUN_STDERR" "broken.conf"
    assert_contains "$RUN_STDERR" "[changed] was installed with strategy archive, but the catalog now uses package"
    assert_contains "$RUN_STDERR" "[unknown] APT has no version of package unknown to install"
}

test_failing_tools_are_errors() {
    __setup
    __module app app
    __packages app=install:1:1

    mock_reply apt-cache 100
    __find app
    assert_status 1
    __assert_result app error "" ""
    assert_eq "[ERR ] apt-cache policy failed" "$RUN_STDERR"

    mock_reply dpkg-query 2
    __find app
    assert_status 1
    __assert_result app error "" ""
    assert_contains "$RUN_STDERR" "dpkg-query failed with status 2 for package app"
}

test_module_found_by_its_installed_sh() {
    __setup
    __module app app other
    printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 0\n' > "$MP_MODULES/app/installed.sh"

    __packages other=install:1:1
    __find app
    assert_status 0
    __assert_result app up-to-date 1 1

    mock_reply dpkg-query 1
    __find app
    assert_status 1
    __assert_result app error "" ""
    assert_eq "[ERR ] [app] none of the recorded packages is installed" "$RUN_STDERR"

    hook_cleanup
}

test_old_lists_are_one_warning_in_a_run() {
    __setup
    __module app app
    __packages app=install:1:1
    touch -d "8 days ago" -- "$SANDBOX/root/var/lib/apt/lists/partial"

    __find app
    assert_status 0
    assert_contains "$RUN_STDERR" "[WARN] the APT package lists are more than 7 days old"
    assert_contains "$RUN_STDERR" "sudo apt-get update"

    __find app
    assert_eq "" "$RUN_STDERR"
}

# shellcheck disable=SC2034 # the arrays are read through namerefs
test_lists_matter_only_for_recorded_apt_modules() {
    local -a wanted_ids=(new app)
    local -a others=(tool new)
    local -a none=()

    __setup
    __module app app
    __module new new
    __module tool tool
    rm -- "$MP_STATE_DIR/registry/new.conf"
    local -A MODULE_SOURCE=([app]=ppa [new]=native [tool]=github)

    run_cmd source_needs_refresh wanted_ids
    assert_status 1

    touch -d "8 days ago" -- "$SANDBOX/root/var/lib/apt/lists/partial"
    run_cmd source_needs_refresh wanted_ids
    assert_status 0

    run_cmd source_needs_refresh others
    assert_status 1

    run_cmd source_needs_refresh none
    assert_status 1
    assert_mock_log ""

    mock_reply apt-get 0
    source_refresh 2>/dev/null
    assert_mock_log $'sudo apt-get update\napt-get update'
}

test_no_modules() {
    __setup

    __find

    assert_status 0
    assert_eq 0 "${#SOURCE_STATE[@]}"
    assert_mock_log ""
}

run_tests
