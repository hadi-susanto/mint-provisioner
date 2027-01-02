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
    mock_reply dpkg 1 --args "--compare-versions *"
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

# Adds a module with releases that its installed.sh finds: __release <id> <source> <recorded version> [<conf line>...]
# Its repository is o/<id>. Without a recorded version, the entry has none.
__release() {
    local id="$1"
    local source="$2"
    local version="$3"
    shift 3

    mkdir -p -- "$MP_MODULES/$id"
    printf '%s\n' NAME=x DESCRIPTION=x CATEGORY=cli "SOURCE=$source" STRATEGY=archive "REPOSITORY=o/$id" ASSET=x \
        > "$MP_MODULES/$id/module.conf"
    printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 0\n' > "$MP_MODULES/$id/installed.sh"
    printf '%s\n' ${version:+"VERSION=$version"} INSTALLED_AT=2026-01-01T00:00:00Z "SOURCE=$source" STRATEGY=archive \
        "$@" > "$MP_STATE_DIR/registry/$id.conf"
}

# Publishes the latest release of a GitHub module: __latest <id> <tag>
__latest() {
    mock_redirect "https://github.com/o/$1/releases/latest" "https://github.com/o/$1/releases/tag/$2"
}

# Replaces curl with a script, which can use $url: __curl <command>
# shellcheck disable=SC2016 # expanded by the script
__curl() {
    rm -- "$SANDBOX/bin/curl"
    printf '#!/usr/bin/env bash\nset -euo pipefail\nurl="${!#}"\n%s\n' "$1" > "$SANDBOX/bin/curl"
    chmod +x -- "$SANDBOX/bin/curl"
}

# Checks that no worker and no file of a lookup is left.
__assert_nothing_left() {
    assert_eq "" "$(find "$TMPDIR" -mindepth 1 -maxdepth 1 -name 'mp-source.*')" "work directory left"
    assert_eq "" "$(jobs -p)" "worker left"
}

# APT upgraded some of them without mp (D170).
test_a_deb_has_the_version_that_dpkg_knows() {
    local id

    __setup

    for id in record epoch hook older gone; do
        __release "$id" github 1.0
        __latest "$id" v2.0
        sed -i 's/^STRATEGY=.*/STRATEGY=deb/; /^BIN=/d; $a DEB_PACKAGE='"$id" "$MP_MODULES/$id/module.conf"
        rm -- "$MP_MODULES/$id/installed.sh"
        printf '%s\n' VERSION=1.0 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=github STRATEGY=deb "PACKAGE=$id" \
            > "$MP_STATE_DIR/registry/$id.conf"
    done

    sed -i 's/^VERSION=.*/VERSION=2.0/' "$MP_STATE_DIR/registry/record.conf"
    printf '#!/usr/bin/env bash\nset -euo pipefail\n' > "$MP_MODULES/hook/post-install.sh"
    mock_reply dpkg-query 0 --stdout $'record\tinstall\tinstalled\t7\nepoch\tinstall\tinstalled\t1:2.0-1
hook\tinstall\tinstalled\t2.0
older\tinstall\tinstalled\t1.9\n'

    __find record epoch hook older gone

    assert_status 0
    __assert_result record up-to-date 2.0 2.0
    __assert_result epoch up-to-date 2.0 2.0
    # Its hook may have failed, so it has to run again.
    __assert_result hook outdated 1.0 2.0
    __assert_result older outdated 1.0 2.0
    assert_eq missing "${SOURCE_STATE[gone]}"
    assert_eq "2.0 1.0 1.0" "${SOURCE_RECORDED[record]} ${SOURCE_RECORDED[epoch]} ${SOURCE_RECORDED[older]}"
    assert_eq 1 "$(grep -c '^dpkg-query ' "$MOCK_LOG")"
    hook_cleanup
}

test_releases_of_both_sources() {
    __setup
    __release new github 1.0
    __release same github 2.0
    __release lab gitlab 1.140.0
    __latest new v1.1
    __latest same v2.0
    mock_http https://gitlab.com/api/v4/projects/o%2Flab/releases/permalink/latest 0 gitlab-glab.txt

    __find new same lab

    assert_status 0
    assert_eq "" "$RUN_STDERR"
    __assert_result new outdated 1.0 1.1
    __assert_result same up-to-date 2.0 2.0
    __assert_result lab outdated 1.140.0 1.141.0
    __assert_nothing_left
    hook_cleanup
}

# Changes the module of __release into a Python application: __python <id> <conf line>...
__python() {
    local id="$1"
    shift

    printf '%s\n' NAME=x DESCRIPTION=x CATEGORY=cli STRATEGY=venv BIN=bin/x "$@" > "$MP_MODULES/$id/module.conf"
    sed -i 's/^STRATEGY=.*/STRATEGY=venv/' "$MP_STATE_DIR/registry/$id.conf"
}

test_versions_of_python_applications() {
    local commit=2222222222222222222222222222222222222222

    __setup
    __release package pypi 1.0
    __release tags git 1.3.2
    __release branch git "$commit"
    __python package SOURCE=pypi 'PIP_PACKAGE=app[x]' PIP_PACKAGE=more
    __python tags SOURCE=git REPOSITORY_URL=https://example.com/tags "RELEASE_TAG=v{VERSION}" PIP_PACKAGE=app
    __python branch SOURCE=git REPOSITORY_URL=https://example.com/branch PIP_PACKAGE=app
    __pypi app 1.1
    mock_reply git 0 --args "*https://example.com/tags" --stdout "$commit"$'\trefs/tags/v2.4.0\n'
    mock_reply git 0 --args "*https://example.com/branch HEAD" --stdout "$commit"$'\tHEAD\n'

    __find package tags branch

    assert_status 0
    assert_eq "" "$RUN_STDERR"
    __assert_result package outdated 1.0 1.1
    __assert_result tags outdated 1.3.2 2.4.0
    __assert_result branch up-to-date "$commit" "$commit"
    __assert_nothing_left
    hook_cleanup
}

test_any_other_version_is_newer() {
    __setup
    __release older github 2.0
    __release unknown github ""
    __latest older v1.9
    __latest unknown v1.9

    __find older unknown

    assert_status 0
    __assert_result older outdated 2.0 1.9
    __assert_result unknown outdated "" 1.9
    hook_cleanup
}

test_release_on_hold() {
    __setup
    __release new github 1 HOLD=1
    __release same github 2 HOLD=1
    __latest new v2
    __latest same v2

    __find new same

    assert_status 0
    __assert_result new held 1 2
    __assert_result same up-to-date 2 2
    assert_eq "[INFO] [new] is on hold, so it is not upgraded; end the hold with: mp unhold new" "$RUN_STDERR"
    hook_cleanup
}

test_apt_and_releases_together() {
    __setup
    __module htop htop
    __packages htop=install:3.3:3.4
    __newer 3.4 3.3
    __release tool github 1
    __latest tool v2

    __find tool htop

    assert_status 0
    __assert_result htop outdated 3.3 3.4
    __assert_result tool outdated 1 2
    hook_cleanup
}

test_a_failed_lookup_does_not_stop_the_others() {
    __setup
    __release bad github 1
    __release good github 1
    mock_redirect https://github.com/o/bad/releases/latest https://github.com/o/bad/releases
    __latest good v1

    __find bad good

    assert_status 1
    __assert_result bad error 1 ""
    __assert_result good up-to-date 1 1
    assert_eq "[ERR ] o/bad has no release on GitHub
[ERR ] [bad] cannot find the latest version" "$RUN_STDERR"
    __assert_nothing_left
    hook_cleanup
}

# shellcheck disable=SC2016 # expanded by the script
test_logs_keep_the_order_of_the_modules() {
    local id

    __setup

    # The first ones take longest, and every one logs two lines.
    for id in a b c d; do
        __release "$id" github 1
    done

    __curl 'case "$url" in */a/*) sleep 0.4 ;; */b/*) sleep 0.2 ;; esac
printf "%s" "${url%/latest}"'

    __find a b c d

    assert_status 1
    assert_eq "a a b b c c d d" "$(grep -oE 'o/[a-d]|\[[a-d]\]' <<< "$RUN_STDERR" | tr -d 'o/[]' | paste -sd' ')"
    hook_cleanup
}

# Counts how many lookups run at the same time: __assert_parallel <expected> <modules> [--jobs <n>]
# shellcheck disable=SC2016,SC2034 # expanded by the script; read through a nameref
__assert_parallel() {
    local expected="$1"
    local count="$2"
    shift 2

    local -a valid
    local -a invalid
    local -a wanted_ids=()
    local index

    rm -rf -- "$SANDBOX/running" "$SANDBOX/most"
    mkdir -- "$SANDBOX/running"
    : > "$SANDBOX/most"

    for (( index = 0; index < count; index++ )); do
        __release "app$index" github 1
        wanted_ids+=("app$index")
    done

    module_load_all valid invalid
    run_cmd source_find_states wanted_ids "$@"
    assert_status 0
    assert_eq "$expected" "$(sort -n "$SANDBOX/most" | tail -n 1)" "lookups at the same time"
    assert_eq "$count" "$(printf '%s\n' "${SOURCE_LATEST[@]}" | grep -cx 2)"
}

# shellcheck disable=SC2016 # expanded by the script
test_number_of_workers() {
    __setup
    __curl 'touch "$SANDBOX/running/$$"
sleep 0.2
ls "$SANDBOX/running" | wc -l >> "$SANDBOX/most"
sleep 0.1
rm "$SANDBOX/running/$$"
printf "%s/tag/v2" "${url%/latest}"'

    __assert_parallel 1 3 --jobs 1
    __assert_parallel 6 8
    __assert_parallel 2 2 --jobs 16
    hook_cleanup
}

# shellcheck disable=SC2034 # read through a nameref
test_unknown_option() {
    __setup
    local -a none=()

    run_cmd source_find_states none --bogus
    assert_status 2
    run_cmd source_find_states none --jobs
    assert_status 2
}

# shellcheck disable=SC2016 # expanded by the script
test_a_worker_that_dies() {
    __setup
    __release bad github 1
    __release good github 1

    # The worker is the ancestor of curl whose parent is this shell.
    export TEST_SHELL="$BASHPID"
    __curl 'if [[ "$url" == */bad/* ]]; then
    worker="$PPID"
    while parent="$(ps -o ppid= -p "$worker" | tr -d " ")" && [[ "$parent" != "$TEST_SHELL" ]]; do worker="$parent"; done
    kill -KILL "$worker"
    exit 1
fi
sleep 0.2
printf "%s/tag/v1" "${url%/latest}"'

    __find bad good

    assert_status 1
    __assert_result bad error 1 ""
    __assert_result good up-to-date 1 1
    assert_contains "$RUN_STDERR" "[bad] the lookup of the latest version ended without a result"
    __assert_nothing_left
    hook_cleanup
}

# Writes find.sh, which takes the lock and looks up two modules with a curl that does not end in time.
# shellcheck disable=SC2016 # expanded by the scripts
__write_slow_lookup() {
    __release slow github 1
    __release slower github 1
    __curl 'touch "$SANDBOX/started"; exec sleep 5'
    cat > "$SANDBOX/find.sh" <<'EOF'
source "$MP_LIB/dispatch/source.sh"
trap 'source_cleanup; hook_cleanup' EXIT
trap 'exit 130' INT
lock_acquire
module_load_all valid invalid
source_find_states valid
echo late
EOF
}

# shellcheck disable=SC2016,SC2034 # expanded by the inner bash; steps is read through a nameref
test_ctrl_c_stops_the_workers() {
    local -a steps=("checking versions: 0/2" $'\x03')

    __setup
    __write_slow_lookup

    run_dialog steps bash "$SANDBOX/find.sh"

    assert_status 130
    assert_not_contains "$RUN_STDOUT" "late"
    assert_eq "" "$(find "$TMPDIR" -mindepth 1 -maxdepth 1 -name 'mp-*')"
    assert_eq "" "$(pgrep -f "$SANDBOX/find.sh" || true)" "worker left"
}

# shellcheck disable=SC2016 # expanded by the inner bash
test_a_curl_that_is_left_does_not_keep_the_lock() {
    local pid

    __setup
    __write_slow_lookup
    bash "$SANDBOX/find.sh" 2>/dev/null &
    pid="$!"

    while [[ ! -e "$SANDBOX/started" ]]; do
        sleep 0.05
    done

    kill -TERM "$pid"
    { wait "$pid"; } 2>/dev/null || true
    run_cmd lock_acquire
    assert_status 0
}

# shellcheck disable=SC2016 # expanded by the script
test_progress_only_on_a_terminal() {
    __setup
    __release tool github 1
    __release other github 1
    __latest tool v1
    __latest other v1
    printf '%s\n' 'source "$MP_LIB/dispatch/source.sh"' "trap 'source_cleanup; hook_cleanup' EXIT" \
        'module_load_all valid invalid' 'source_find_states valid' 'echo end' > "$SANDBOX/find.sh"

    run_tty "" bash "$SANDBOX/find.sh"
    assert_status 0
    assert_contains "$RUN_STDOUT" "checking versions: 0/2"
    assert_contains "$RUN_STDOUT" "checking versions: 2/2"$'\e[Kend'

    run_cmd bash "$SANDBOX/find.sh"
    assert_status 0
    assert_eq end "$RUN_STDOUT"
    assert_eq "" "$RUN_STDERR"
}

readonly __A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
readonly __LOOKUP="[INFO] [app] looking up the latest release"
readonly __B=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb

# Publishes a GitHub release of o/app: __assets <tag> [<name>[=<checksum>]...]
__assets() {
    local tag="$1"
    shift

    mock_reply curl 0 --args "*-- https://api.github.com/repos/o/app/releases/latest" \
        --stdout $'HTTP/2 200 \r\n\r\n'"$(jq -n --arg tag "$tag" '{ tag_name: $tag, assets: [$ARGS.positional[]
            | capture("^(?<name>[^=]*)(=(?<sum>.*))?$"; "s")
            | { name, digest: (if .sum then "sha256:" + .sum else null end),
                browser_download_url: ("https://github.com/dl/" + .name) }] }' --args "$@")"
}

# Publishes the content of a sums file: __sums <name> <text>
__sums() {
    mock_reply curl 0 --args "*-- https://github.com/dl/$1" --stdout $'HTTP/2 200 \r\n\r\n'"$2"
}

# Resolves the module app with these lines in its module.conf: __resolve <architecture> <line>...
# shellcheck disable=SC2034 # filled through namerefs
__resolve() {
    local architecture="$1"
    shift

    local -A config=()

    SOURCE_RELEASE=(['app.EXTRA_FILE']=old ['other.FILE']=kept)
    __SYSTEM_ARCHITECTURE=""
    mock_reply dpkg 0 --args "--print-architecture" --stdout "$architecture"$'\n'
    mkdir -p -- "$MP_MODULES/app"
    printf '%s\n' NAME=x DESCRIPTION=x CATEGORY=cli STRATEGY=archive "$@" > "$MP_MODULES/app/module.conf"
    module_load app config
    run_cmd source_resolve app config
    __collect_files
}

# Fills FILES with the entries of app in SOURCE_RELEASE, which must not touch those of other modules.
__collect_files() {
    local key

    FILES=()
    assert_eq kept "${SOURCE_RELEASE[other.FILE]}"

    for key in "${!SOURCE_RELEASE[@]}"; do
        if [[ "$key" == app.* ]]; then
            FILES[${key#app.}]="${SOURCE_RELEASE[$key]}"
        fi
    done
}

# Checks the result: __assert_files <file> <checksum>
__assert_files() {
    assert_status 0
    assert_eq "$1|https://github.com/dl/$1|$2" "${FILES[FILE]}|${FILES[URL]}|${FILES[CHECKSUM]}"
}

# Checks that nothing was resolved, for this reason: __assert_unresolved <text>
__assert_unresolved() {
    assert_status 1
    assert_eq 0 "${#FILES[@]}"
    assert_contains "$RUN_STDERR" "[app] $1"
}

# shellcheck disable=SC2034 # filled through a nameref
test_resolve_has_nothing_to_do_for_apt() {
    local -A FILES
    local -A config=([SOURCE]=native [PACKAGE]=app)

    __setup
    SOURCE_RELEASE=(['app.FILE']=old ['other.FILE']=kept)
    run_cmd source_resolve app config
    __collect_files
    assert_status 0
    assert_eq 0 "${#FILES[@]}"
    assert_mock_log ""
}

# Publishes the version of a package on PyPI: __pypi <package> <version>
__pypi() {
    mock_reply curl 0 --args "*-- https://pypi.org/pypi/$1/json" \
        --stdout $'HTTP/2 200 \r\n\r\n{ "info": { "version": "'"$2"$'" } }'
}

# Resolves a module whose files pip or git fetches, then downloads it: __resolve_ref <strategy> <conf line>...
# shellcheck disable=SC2034 # filled through namerefs
__resolve_ref() {
    local -A config=()

    mkdir -p -- "$MP_MODULES/app"
    printf '%s\n' NAME=x DESCRIPTION=x CATEGORY=cli "STRATEGY=$1" BIN=bin/app "${@:2}" \
        > "$MP_MODULES/app/module.conf"
    __resolve_again
    module_load app config
    source_download app config
    DOWNLOADED="${config[VERSION]:-}|${config[REQUIREMENT]:-}${config[REF]:-}|${config[DOWNLOAD_DIR]:-}"
}

test_resolve_a_package_of_pypi() {
    local -A FILES
    local DOWNLOADED

    __setup
    SOURCE_RELEASE=(['app.URL']=old ['other.FILE']=kept)
    mock_missing aria2c
    __pypi app 4.8.1

    __resolve_ref venv SOURCE=pypi 'PIP_PACKAGE=app[gui]' PIP_PACKAGE=more
    assert_status 0
    assert_eq "2|4.8.1|app[gui]==4.8.1" "${#FILES[@]}|${FILES[VERSION]}|${FILES[REQUIREMENT]}"
    assert_eq "4.8.1|app[gui]==4.8.1|" "$DOWNLOADED"
    assert_eq "$__LOOKUP" "$RUN_STDERR"
    assert_no_file "$MP_CACHE_DIR"

    __pypi app ""
    __resolve_ref venv SOURCE=pypi PIP_PACKAGE=app
    __assert_unresolved "cannot find the latest version"
    assert_eq "||" "$DOWNLOADED"
}

test_resolve_a_tag_and_a_branch() {
    local -A FILES
    local DOWNLOADED
    local url=https://example.com/o/app.git
    local commit=1111111111111111111111111111111111111111

    __setup
    SOURCE_RELEASE=(['other.FILE']=kept)
    mock_reply git 0 --args "ls-remote --tags *" --stdout "$commit"$'\trefs/tags/v2.4.0RC1\n'"$commit"$'\trefs/tags/v2.4.0\n'
    mock_reply git 0 --args "ls-remote -- $url refs/heads/main" --stdout "$commit"$'\trefs/heads/main\n'

    __resolve_ref venv SOURCE=git "REPOSITORY_URL=$url" "RELEASE_TAG=v{VERSION}" PIP_PACKAGE=app
    assert_status 0
    assert_eq "2.4.0|app @ git+$url@v2.4.0|" "$DOWNLOADED"

    # The commit, so that pip installs what was confirmed.
    __resolve_ref venv SOURCE=git "REPOSITORY_URL=$url" BRANCH=main PIP_PACKAGE=app
    assert_status 0
    assert_eq "$commit|app @ git+$url@$commit|" "$DOWNLOADED"

    __resolve_ref venv SOURCE=git "REPOSITORY_URL=$url" "RELEASE_TAG=x{VERSION}" PIP_PACKAGE=app
    __assert_unresolved "$url has no tag like RELEASE_TAG=x{VERSION}"

    # A checkout gets the full name of the tag. What pip needed before is gone.
    __resolve_ref git SOURCE=git "REPOSITORY_URL=$url" "RELEASE_TAG=v{VERSION}"
    assert_status 0
    assert_eq "2|2.4.0|refs/tags/v2.4.0" "${#FILES[@]}|${FILES[VERSION]}|${FILES[REF]}"
    assert_eq "2.4.0|refs/tags/v2.4.0|" "$DOWNLOADED"

    __resolve_ref git SOURCE=git "REPOSITORY_URL=$url" BRANCH=main
    assert_status 0
    assert_eq "$commit|$commit|" "$DOWNLOADED"

    __resolve_ref venv SOURCE=git "REPOSITORY_URL=$url" BRANCH=main PIP_PACKAGE=app
    assert_eq "2|unset" "${#FILES[@]}|${FILES[REF]-unset}"

    mock_missing git
    __resolve_ref venv SOURCE=git "REPOSITORY_URL=$url" PIP_PACKAGE=app
    __assert_unresolved "git is not installed; install it with: sudo apt-get install git"
}

test_resolve_github_asset() {
    local -A FILES
    local base=(SOURCE=github REPOSITORY=o/app)

    __setup
    __assets v1.2 app_1.2_amd64.deb="$__A" app_1.2_arm64.deb="$__B" app_1.3_amd64.deb="$__B"

    __resolve amd64 "${base[@]}" 'ASSET=app_{VERSION}_amd64.deb'
    __assert_files app_1.2_amd64.deb "$__A"
    assert_eq 1.2 "${FILES[VERSION]}"
    assert_eq "CHECKSUM FILE URL VERSION" "$(printf '%s\n' "${!FILES[@]}" | sort | paste -sd' ')"
    assert_eq "$__LOOKUP" "$RUN_STDERR"
}

test_resolve_gitlab_asset() {
    local -A FILES

    __setup
    mock_http https://gitlab.com/api/v4/projects/o%2Fapp/releases/permalink/latest 0 gitlab-glab.txt
    mock_reply curl 0 --args "*/downloads/checksums.txt" \
        --stdout $'HTTP/2 200 \r\n\r\n'"$__A  glab_1.141.0_linux_amd64.deb"$'\n'"$__B  glab_1.141.0_linux_arm64.deb"

    __resolve arm64 SOURCE=gitlab REPOSITORY=o/app 'ASSET=*_linux_amd64.deb' 'ASSET_ARM64=*_linux_arm64.deb' \
        SHA256_ASSET=checksums.txt
    assert_status 0
    assert_eq "glab_1.141.0_linux_arm64.deb|$__B" "${FILES[FILE]}|${FILES[CHECKSUM]}"
    assert_contains "${FILES[URL]}" "glab_1%2E141%2E0_linux_arm64%2Edeb"
}

# shellcheck disable=SC2034 # read through a nameref
test_resolve_picks_the_architecture() {
    local -A FILES
    local -A config=([SOURCE]=github [REPOSITORY]=o/app [ASSET]=app)
    local base=(SOURCE=github REPOSITORY=o/app 'ASSET=*x86_64*')

    __setup
    __assets v1 app-x86_64="$__A" app-aarch64="$__B"

    __resolve amd64 "${base[@]}" 'ASSET_ARM64=*aarch64'
    __assert_files app-x86_64 "$__A"
    __resolve arm64 "${base[@]}" 'ASSET_ARM64=*aarch64'
    __assert_files app-aarch64 "$__B"

    # Never the file of another architecture, and nothing is looked up.
    : > "$MOCK_LOG"
    __resolve arm64 "${base[@]}"
    __assert_unresolved "is not available for arm64"
    __resolve armhf "${base[@]}" 'ASSET_ARM64=*aarch64'
    __assert_unresolved "is not available for armhf"
    assert_not_contains "$(< "$MOCK_LOG")" "curl"

    mock_reply dpkg 1
    __SYSTEM_ARCHITECTURE=""
    run_cmd source_resolve app config
    assert_status 1
    assert_eq "[ERR ] cannot find the architecture of the system" "$RUN_STDERR"
}

test_asset_must_match_exactly_once() {
    local -A FILES
    local base=(SOURCE=github REPOSITORY=o/app)
    local -a many

    __setup
    __assets v1 app.deb="$__A" app.rpm="$__A"

    __resolve amd64 "${base[@]}" 'ASSET=*.zip'
    __assert_unresolved "ASSET=*.zip matches no asset of the release v1, which has: app.deb, app.rpm"
    __resolve amd64 "${base[@]}" 'ASSET=app.*'
    __assert_unresolved "ASSET=app.* matches 2 assets of the release v1: app.deb, app.rpm"
    __resolve amd64 "${base[@]}" ASSET=app
    __assert_unresolved "ASSET=app matches no asset"

    __assets v1
    __resolve amd64 "${base[@]}" ASSET=app
    __assert_unresolved "ASSET=app matches no asset of the release v1, which has: none"

    mapfile -t many < <(seq -f 'file%g' 25)
    __assets v1 "${many[@]}"
    __resolve amd64 "${base[@]}" ASSET=app
    __assert_unresolved "ASSET=app matches no asset"
    assert_contains "$RUN_STDERR" "file19, file20 and 5 more"
}

test_version_is_text_in_the_glob() {
    local -A FILES

    __setup
    __assets 'v1[2]*' 'app-1[2]*.deb'="$__A" app-12x.deb="$__B"
    __resolve amd64 SOURCE=github REPOSITORY=o/app 'ASSET=app-{VERSION}.deb'
    __assert_files 'app-1[2]*.deb' "$__A"
}

test_asset_names_that_are_no_file_names() {
    local -A FILES
    local name

    __setup

    for name in ../app .. a/b $'a\eb'; do
        __assets v1 "$name=$__A"
        __resolve amd64 SOURCE=github REPOSITORY=o/app 'ASSET=*'
        __assert_unresolved "the release v1 has an asset whose name is not a file name"
    done
}

test_checksum_comes_from_the_digest_first() {
    local -A FILES

    __setup
    __assets v1 app="$__A" sums.txt
    # The sums file has no reply, so reading it would fail the test.
    __resolve amd64 SOURCE=github REPOSITORY=o/app ASSET=app SHA256_ASSET=sums.txt
    __assert_files app "$__A"
}

test_checksum_comes_from_the_sums_file() {
    local -A FILES
    local base=(SOURCE=github REPOSITORY=o/app ASSET=app-x64 ASSET_ARM64=app-arm)

    __setup
    __assets v1 app-x64 app-arm sums-1.txt app-arm.sha256
    __sums sums-1.txt "$__A  app-x64"$'\n'"$__B  app-arm"
    __sums app-arm.sha256 "$__A"

    __resolve amd64 "${base[@]}" 'SHA256_ASSET=sums-{VERSION}.txt' SHA256_ASSET_ARM64=app-arm.sha256
    __assert_files app-x64 "$__A"
    __resolve arm64 "${base[@]}" 'SHA256_ASSET=sums-{VERSION}.txt'
    __assert_files app-arm "$__B"
    __resolve arm64 "${base[@]}" 'SHA256_ASSET=sums-{VERSION}.txt' SHA256_ASSET_ARM64=app-arm.sha256
    __assert_files app-arm "$__A"

    # The key for arm64 alone does not matter on amd64.
    __resolve amd64 "${base[@]}" SHA256_ASSET_ARM64=app-arm.sha256
    __assert_files app-x64 ""
    assert_eq "$__LOOKUP"$'\n[WARN] [app] app-x64: no checksum published' "$RUN_STDERR"
}

test_sums_file_without_a_checksum_is_an_error() {
    local -A FILES
    local base=(SOURCE=github REPOSITORY=o/app ASSET=app SHA256_ASSET=sums.txt)

    __setup
    __assets v1 app sums.txt
    __sums sums.txt "$__A  other"
    __resolve amd64 "${base[@]}"
    __assert_unresolved "sums.txt has no checksum of app"

    mock_reply curl 22 --args "*/dl/sums.txt"
    __resolve amd64 "${base[@]}"
    __assert_unresolved "cannot read the checksums in sums.txt"

    __assets v1 app
    __resolve amd64 "${base[@]}"
    __assert_unresolved "SHA256_ASSET=sums.txt matches no asset"
}

test_extra_files() {
    local -A FILES
    local base=(SOURCE=github REPOSITORY=o/app ASSET=app 'ASSET_EXTRA=*.one' 'ASSET_EXTRA=*.two' ASSET_EXTRA=three)

    __setup
    __assets v1 app="$__A" x.one x.two="$__B" three sums.txt

    __resolve amd64 "${base[@]}"
    __assert_files app "$__A"
    assert_eq $'x.one\nx.two\nthree' "${FILES[EXTRA_FILE]}"
    assert_eq $'https://github.com/dl/x.one\nhttps://github.com/dl/x.two\nhttps://github.com/dl/three' \
        "${FILES[EXTRA_URL]}"
    assert_eq $'\n'"$__B"$'\n' "${FILES[EXTRA_CHECKSUM]}"
    assert_eq "$__LOOKUP"$'\n[WARN] [app] x.one: no checksum published\n[WARN] [app] three: no checksum published' "$RUN_STDERR"

    # The sums file is read for them too, but only the asset has to be in it.
    __sums sums.txt "$__A  three"
    __resolve amd64 "${base[@]}" SHA256_ASSET=sums.txt
    __assert_files app "$__A"
    assert_eq $'\n'"$__B"$'\n'"$__A" "${FILES[EXTRA_CHECKSUM]}"
    assert_eq "$__LOOKUP"$'\n[WARN] [app] x.one: no checksum published' "$RUN_STDERR"

    __resolve amd64 "${base[@]}" ASSET_EXTRA=four
    __assert_unresolved "ASSET_EXTRA=four matches no asset"
}

test_resolve_finds_what_would_stop_the_install() {
    local -A FILES

    __setup
    __assets v1 app.tgz="$__A"
    __resolve amd64 SOURCE=github REPOSITORY=o/app ASSET=app.tgz
    __assert_files app.tgz "$__A"

    sed -i 's/^STRATEGY=.*/STRATEGY=deb\nDEB_PACKAGE=app/' "$MP_MODULES/app/module.conf"
    __resolve_again
    __assert_unresolved "app.tgz is not a .deb or .zip file"

    : > "$MOCK_LOG"
    mock_missing aria2c
    __resolve_again
    __assert_unresolved "aria2c is not installed; install it with: sudo apt-get install aria2"
    assert_not_contains "$(< "$MOCK_LOG")" curl
}

# Resolves the module app as it is.
# shellcheck disable=SC2034 # filled through namerefs
__resolve_again() {
    local -A config=()

    module_load app config
    run_cmd source_resolve app config
    __collect_files
}

# shellcheck disable=SC2034 # read by the library
test_which_sources_are_resolved_before_the_confirmation() {
    local source

    __setup

    for source in native ppa apt; do
        MODULE_SOURCE[app]="$source"
        run_cmd source_needs_resolve app
        assert_status 1
    done

    for source in github gitlab external pypi git; do
        MODULE_SOURCE[app]="$source"
        run_cmd source_needs_resolve app
        assert_status 0
    done
}

# Publishes files whose content is their name, and prepares SOURCE_RELEASE as source_resolve does. The first and the
# last one have a checksum: __prepare_download <version>
__prepare_download() {
    local name

    for name in app.deb one two; do
        printf '%s' "$name" > "$SANDBOX/$name"
        mock_download "https://example.com/$name" "$SANDBOX/$name"
    done

    SOURCE_RELEASE=(['app.VERSION']="$1" ['app.URL']=https://example.com/app.deb ['app.FILE']=app.deb
        ['app.CHECKSUM']="$(sha256sum "$SANDBOX/app.deb" | cut -d' ' -f1)"
        ['app.EXTRA_URL']=$'https://example.com/one\nhttps://example.com/two' ['app.EXTRA_FILE']=$'one\ntwo'
        ['app.EXTRA_CHECKSUM']=$'\n'"$(sha256sum "$SANDBOX/two" | cut -d' ' -f1)")
}

# shellcheck disable=SC2034 # filled through a nameref
test_download_fills_the_configuration() {
    local -A config=()
    local dir="$MP_CACHE_DIR/app/rel_1.0"

    __setup
    __prepare_download rel/1.0
    source_download app config

    assert_eq "rel/1.0 $dir $dir/app.deb" "${config[VERSION]} ${config[DOWNLOAD_DIR]} ${config[DOWNLOAD_FILE]}"
    assert_file "$dir/app.deb" --content app.deb
    assert_file "$dir/one" --content one
    assert_file "$dir/two" --content two

    # Resumed only with a checksum (D129).
    assert_eq "app.deb two" "$(grep '^aria2c.* -c ' "$MOCK_LOG" | sed 's,.*/,,' | paste -sd' ')"

    # The downloads of every version go, and those of other modules stay.
    mkdir -p -- "$MP_CACHE_DIR/app/0.9" "$MP_CACHE_DIR/other"
    source_delete_download app
    assert_no_file "$MP_CACHE_DIR/app"
    [[ -d "$MP_CACHE_DIR/other" ]]
    run_cmd source_delete_download app
    assert_status 0
}

# shellcheck disable=SC2034 # filled through a nameref
test_download_errors() {
    local -A config=()

    __setup
    run_cmd source_download app config
    assert_status 0
    assert_mock_log ""

    __prepare_download 1.0
    SOURCE_RELEASE['app.CHECKSUM']="$__A"
    run_cmd source_download app config
    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [app] the download of app.deb is not what the project published"
    assert_no_file "$MP_CACHE_DIR/app/1.0/app.deb"
    assert_eq 0 "${#config[@]}"

    __prepare_download 1.0
    mock_reply aria2c 3 --args "*/one"
    run_cmd source_download app config
    assert_status 1
    assert_contains "$RUN_STDERR" "cannot download https://example.com/one"
    assert_file "$MP_CACHE_DIR/app/1.0/app.deb"

    rm -r -- "$MP_CACHE_DIR"
    : > "$MP_CACHE_DIR"
    run_cmd source_download app config
    assert_status 1
    assert_contains "$RUN_STDERR" "[app] cannot create $MP_CACHE_DIR/app/1.0"
}

readonly __VAULT_API="https://api.releases.hashicorp.com/v1/releases/vault?license_class=oss&limit=20"
readonly __VAULT=https://releases.hashicorp.com/vault/1.10.0

# Writes the resolve.sh of a module: __resolve_hook <id> <body>
__resolve_hook() {
    mkdir -p -- "$MP_MODULES/$1"
    printf '#!/usr/bin/env bash\nset -euo pipefail\n\n%s\n' "$2" > "$MP_MODULES/$1/resolve.sh"
}

# Writes the resolve.sh of the module app, which prints these lines, and resolves the module: __resolve_lines <line>...
__resolve_lines() {
    __resolve_hook app "$(printf "echo '%s'\n" "$@")"
    __resolve amd64 SOURCE=external
}

test_resolve_with_a_shared_resolver() {
    local -A FILES
    local base=(SOURCE=external RESOLVER=hashicorp PRODUCT=vault)

    __setup
    mock_http "$__VAULT_API" 0 hashicorp-vault.txt
    mock_reply curl 0 --args "*-- $__VAULT/vault_1.10.0_SHA256SUMS" \
        --stdout $'HTTP/2 200 \r\n\r\n'"$__A  vault_1.10.0_linux_amd64.zip"$'\n'"$__B  vault_1.10.0_linux_arm64.zip"

    __resolve arm64 "${base[@]}"
    assert_status 0
    assert_eq "1.10.0|vault_1.10.0_linux_arm64.zip|$__VAULT/vault_1.10.0_linux_arm64.zip|$__B" \
        "${FILES[VERSION]}|${FILES[FILE]}|${FILES[URL]}|${FILES[CHECKSUM]}"
    assert_eq 4 "${#FILES[@]}"
    assert_eq "$__LOOKUP" "$RUN_STDERR"

    mock_reply curl 0 --args "*_SHA256SUMS" --stdout $'HTTP/2 200 \r\n\r\n'"$__A  other.zip"$'\n'"$__A  two.zip"
    __resolve amd64 "${base[@]}"
    __assert_unresolved "$__VAULT/vault_1.10.0_SHA256SUMS has no checksum of vault_1.10.0_linux_amd64.zip"

    mock_reply curl 22 --args "*_SHA256SUMS"
    __resolve amd64 "${base[@]}"
    __assert_unresolved "cannot read the checksums in $__VAULT/vault_1.10.0_SHA256SUMS"

    __resolve armhf "${base[@]}"
    __assert_unresolved "is not available for armhf"
    assert_contains "$RUN_STDERR" "[app] cannot find the latest version"
}

test_resolve_with_the_jetbrains_resolver() {
    local -A FILES
    local url=https://download.jetbrains.com/idea/idea-2026.3.2.tar.gz

    __setup
    mock_http "https://data.services.jetbrains.com/products/releases?code=IIU&latest=true&type=release" 0 jetbrains-idea.txt
    mock_reply curl 0 --args "*-- $url.sha256" --stdout $'HTTP/2 200 \r\n\r\n'"$__A *idea-2026.3.2.tar.gz"

    __resolve amd64 SOURCE=external RESOLVER=jetbrains PRODUCT=IIU
    assert_status 0
    assert_eq "2026.3.2|idea-2026.3.2.tar.gz|$url|$__A" \
        "${FILES[VERSION]}|${FILES[FILE]}|${FILES[URL]}|${FILES[CHECKSUM]}"
}

test_resolve_with_the_hook_of_the_module() {
    local -A FILES

    __setup
    __resolve_lines VERSION=1.2 "URL=https://x/my%20app.tgz?os=linux" "SHA256=${__B^^}"
    assert_status 0
    assert_eq "1.2|my app.tgz|https://x/my%20app.tgz?os=linux|$__B" \
        "${FILES[VERSION]}|${FILES[FILE]}|${FILES[URL]}|${FILES[CHECKSUM]}"

    __resolve_lines VERSION=1.2 URL=https://x/linux64 "SHA512=$__A$__B"
    assert_status 0
    assert_eq "$__A$__B" "${FILES[CHECKSUM]}"
    assert_eq "$__LOOKUP" "$RUN_STDERR"

    __resolve_lines VERSION=1.2 URL=https://x/linux64
    assert_status 0
    assert_eq "linux64|" "${FILES[FILE]}|${FILES[CHECKSUM]}"
    assert_contains "$RUN_STDERR" "[WARN] [app] linux64: no checksum published"
    hook_cleanup
}

test_values_of_a_release_that_are_not_valid() {
    local -A FILES
    local value

    __setup

    for value in .. ../1 -1 1/2 '"1 2"' .1; do
        __resolve_lines "VERSION=$value" URL=https://x/a
        __assert_unresolved "the latest release has a VERSION that is not valid"
    done

    for value in http://x/a ftp://x/a x/a '"https://x/a b"' https://; do
        __resolve_lines VERSION=1 "URL=$value"
        __assert_unresolved "the URL of 1 is not a https:// address"
    done

    for value in https://x/ https://x/.. https://x/a%2Fb 'https://x/a%0Ab' 'https://x/?file=a'; do
        __resolve_lines VERSION=1 "URL=$value"
        __assert_unresolved "$value does not end in a file name"
    done

    __resolve_lines VERSION=1 URL=https://x/a "SHA256=$__A$__A"
    __assert_unresolved "the SHA256 of 1 does not have 64 hexadecimal digits"
    __resolve_lines VERSION=1 URL=https://x/a "SHA512=$__A"
    __assert_unresolved "the SHA512 of 1 does not have 128 hexadecimal digits"

    rm -- "$MP_MODULES/app/resolve.sh"
    __resolve amd64 SOURCE=external
    __assert_unresolved "SOURCE=external needs a RESOLVER, or a resolve.sh in the module"
    hook_cleanup
}

# Adds an installed module with SOURCE=external: __external <id> <recorded version> [<conf line>...]
__external() {
    local id="$1"
    local version="$2"
    shift 2

    __release "$id" external "$version"
    printf '%s\n' NAME=x DESCRIPTION=x CATEGORY=cli SOURCE=external STRATEGY=archive "$@" > "$MP_MODULES/$id/module.conf"
}

test_versions_of_external_modules() {
    __setup
    __external vault 1.9.8 RESOLVER=hashicorp PRODUCT=vault
    __external tool 2.0
    __external same 1.0
    __external broken 1.0
    # shellcheck disable=SC2016 # expanded by the hook
    __resolve_hook tool 'echo "$MP_WORK_DIR" > "$HOME/folder"; printf "VERSION=2.1\nURL=https://x/a\n"'
    __resolve_hook same 'printf "VERSION=1.0\nURL=https://x/a\n"'
    __resolve_hook broken 'exit 4'
    mock_http "$__VAULT_API" 0 hashicorp-vault.txt

    __find vault tool same broken

    assert_status 1
    assert_eq "[ERR ] [broken] resolve.sh failed with status 4
[ERR ] [broken] cannot find the latest version" "$RUN_STDERR"
    __assert_result vault outdated 1.9.8 1.10.0
    __assert_result tool outdated 2.0 2.1
    __assert_result same up-to-date 1.0 1.0
    __assert_result broken error 1.0 ""

    # The file with the checksums is not needed for a version.
    assert_eq 1 "$(grep -c '^curl ' "$MOCK_LOG")"

    # This shell knows the folder that the worker used.
    [[ -d "$(< "$HOME/folder")" ]]
    __assert_nothing_left
    hook_cleanup
    assert_eq "" "$(find "$TMPDIR" -mindepth 1 -maxdepth 1 -name 'mp-*')"
}

# Without installed.sh, so the folder of resolve.sh is the only one.
test_a_folder_that_cannot_be_created() {
    __setup
    __external tool 1.0
    __external vault 1.0 RESOLVER=hashicorp PRODUCT=vault
    __resolve_hook tool true
    rm -- "$MP_MODULES/tool/installed.sh" "$MP_MODULES/vault/installed.sh"
    mkdir -p -- "$MP_INSTALL_DIR/tool" "$MP_INSTALL_DIR/vault"
    printf 'INSTALL_PATH=%s\n' "$MP_INSTALL_DIR/tool" >> "$MP_STATE_DIR/registry/tool.conf"
    printf 'INSTALL_PATH=%s\n' "$MP_INSTALL_DIR/vault" >> "$MP_STATE_DIR/registry/vault.conf"
    mock_http "$__VAULT_API" 0 hashicorp-vault.txt
    # shellcheck disable=SC2329 # called by the library
    mktemp() {
        [[ "$*" != */mp-tool.* ]] && command mktemp "$@"
    }

    __find tool vault

    assert_status 1
    assert_contains "$RUN_STDERR" "[tool] cannot create a work directory"
    __assert_result tool error "" ""
    __assert_result vault outdated 1.0 1.10.0
}

# shellcheck disable=SC2016,SC2034 # expanded by the hook; steps is read through a nameref
test_ctrl_c_deletes_the_folder_of_resolve_sh() {
    local -a steps=("checking versions: 0/2" $'\x03')

    __setup
    __write_slow_lookup
    __external slow 1
    __resolve_hook slow 'exec sleep 2'

    run_dialog steps bash "$SANDBOX/find.sh"

    assert_status 130
    assert_not_contains "$RUN_STDOUT" "late"
    assert_eq "" "$(find "$TMPDIR" -mindepth 1 -maxdepth 1 -name 'mp-*')"
}

run_tests
