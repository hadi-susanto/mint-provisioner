#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __UPGRADE='sudo apt-get install -y -o DPkg::Lock::Timeout=120 --only-upgrade --'

# A copy of the questions catalog with fresh package lists: htop and code have the newer version 2, mysql-server-lts has
# none. After an upgrade, every package has version 2.
__setup() {
    cp -r -- "$HARNESS_TESTS_DIR/fixtures/catalogs/questions" "$SANDBOX/catalog"
    export MP_MODULES="$SANDBOX/catalog/modules"
    export MP_CATEGORIES="$SANDBOX/catalog/categories"
    REGISTRY="$MP_STATE_DIR/registry"
    LISTS="$SANDBOX/root/var/lib/apt/lists/partial"

    mock_missing apt-fast
    mkdir -p -- "$LISTS" "$REGISTRY"
    mock_reply sudo 0
    mock_reply apt-get 0
    mock_reply dpkg 0 --args "--compare-versions 2 gt 1"
    mock_reply apt-cache 0 --stdout $'htop:\n  Candidate: 2\ncode:\n  Candidate: 2\nmysql-server-lts:\n  Candidate: 2\n'
    mock_reply dpkg-query 0 --stdout $'installed\t2\n'
    __installed $'htop\tinstall\tinstalled\t1' $'code\tinstall\tinstalled\t1' $'mysql-server-lts\tinstall\tinstalled\t2'
}

# Sets what the lookup of all packages finds: __installed <row>...
__installed() {
    mock_reply dpkg-query 0 --args "*Status-Want*" --stdout "$(printf '%s\n' "$@")"$'\n'
}

# Records a module with version 1: __record <id> <package> [line]...
__record() {
    printf '%s\n' VERSION=1 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=native STRATEGY=package "PACKAGE=$2" "${@:3}" \
        > "$REGISTRY/$1.conf"
}

# Records the answers of a module: __answers <id> <json>.
__answers() {
    printf '%s\n' "$2" > "$REGISTRY/$1.answers.json"
}

# Writes a hook with strict mode: __hook <id> <hook> <body>.
# shellcheck disable=SC2016 # expanded by the hook
__hook() {
    printf '#!/usr/bin/env bash\nset -euo pipefail\nsource "$MP_LIB/core/hook-api.sh"\n%s\n' "$3" > "$MP_MODULES/$1/$2"
}

# Prints the calls and hook lines that change something or decide the order.
__steps() {
    grep -E '^(sudo|apt-cache|pre|post)' "$MOCK_LOG"
}

# Checks that nothing ran with sudo, nothing changed in the registry, and no lock or work directory is left:
# __assert_untouched <message>. Call __remember first.
__assert_untouched() {
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo "$1"
    assert_eq "$BEFORE" "$(cat -- "$REGISTRY"/*)" "registry: $1"
    assert_no_file "$MP_STATE_DIR/mp.lock"
    assert_eq "" "$(find "$TMPDIR" -name 'mp-*')" "work directories: $1"
}

__remember() {
    BEFORE="$(cat -- "$REGISTRY"/*)"
}

# Runs mp upgrade on a pseudo-terminal: __dialog <steps_name> [arg...].
__dialog() {
    local dialog_name="$1"
    shift

    run_dialog "$dialog_name" "$HARNESS_REPO_DIR/mp" upgrade "$@"
}

# shellcheck disable=SC2016 # expanded by the hooks
test_the_steps_run_in_order_and_the_module_is_recorded() {
    __setup
    __record vscode code APT_SOURCE=/etc/apt/sources.list.d/mp-vscode.sources PURGE_PATH=.old
    __answers vscode '{"CHANNEL": "code"}'
    printf 'PURGE_PATH=".config/{CHANNEL}*"\nPURGE_PATH=.vscode\n' >> "$MP_MODULES/vscode/module.conf"
    __hook vscode pre-install.sh 'echo "pre $MP_ACTION $ANSWER_CHANNEL" >> "$MOCK_LOG"; mp_set PORT 80; echo file > f'
    __hook vscode post-install.sh 'echo "post $HOOK_PORT $(cat f)" >> "$MOCK_LOG"'

    mp_run upgrade code -y

    assert_status 0
    assert_eq "ID      INSTALLED  LATEST
vscode  1          2
ID      RESULT  DETAIL
vscode  OK      2" "$RUN_STDOUT"
    assert_eq "apt-cache policy -- code
sudo -n true
pre upgrade code
$__UPGRADE code
post 80 file" "$(__steps)"
    assert_eq 'VERSION="2"
SOURCE="native"
STRATEGY="package"
PACKAGE="code"
APT_SOURCE="/etc/apt/sources.list.d/mp-vscode.sources"
PURGE_PATH=".config/code*"
PURGE_PATH=".vscode"' "$(grep -v INSTALLED_AT "$REGISTRY/vscode.conf")"
    assert_not_contains "$(cat -- "$REGISTRY/vscode.conf")" "2026-01-01"
    assert_eq '{"CHANNEL":"code"}' "$(jq -c . "$REGISTRY/vscode.answers.json")"
    assert_eq "" "$(find "$TMPDIR" -name 'mp-*')" "work directories are deleted"
}

test_without_arguments_every_outdated_module_is_upgraded() {
    __setup
    __record htop htop
    __record vscode code
    __record mysql-server mysql-server-lts
    __record gone gone

    mp_run upgrade -y

    assert_status 0
    assert_eq "ID      RESULT  DETAIL
htop    OK      2
vscode  OK      2" "$(sed -n '/RESULT/,$p' <<< "$RUN_STDOUT")"
    assert_contains "$RUN_STDERR" "[WARN] [gone] is recorded as installed but is not in the catalog"
    assert_eq 1 "$(grep -c '^apt-cache' "$MOCK_LOG")" "one lookup for all"
    assert_eq 1 "$(grep -c 'Status-Want.*Status-Status' "$MOCK_LOG")" "one lookup for all"
}

test_nothing_to_upgrade() {
    __setup

    mp_run upgrade
    assert_status 0
    assert_eq "[INFO] no module is installed with mp" "$RUN_STDERR"

    __record mysql-server mysql-server-lts
    sed -i 's/VERSION=1/VERSION=2/' "$REGISTRY/mysql-server.conf"
    __remember

    # Without -y, because there is nothing to confirm. DATA_DIR has no answer, which does not matter here.
    mp_run upgrade
    assert_status 0
    assert_eq "" "$RUN_STDOUT"
    assert_eq "[INFO] nothing to upgrade" "$RUN_STDERR"
    __assert_untouched "nothing outdated"
}

test_held_modules_are_skipped() {
    __setup
    __record htop htop
    __record vscode code
    __installed $'htop\thold\tinstalled\t1' $'code\tinstall\tinstalled\t1'

    mp_run upgrade htop vscode -y
    assert_status 0
    assert_contains "$RUN_STDOUT" "htop    SKIPPED  on hold"
    assert_contains "$RUN_STDOUT" "vscode  OK       2"
    assert_eq 1 "$(grep -c 'mp unhold htop' <<< "$RUN_STDERR")"

    mp_run upgrade htop -y
    assert_status 0
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "nothing to upgrade"
}

test_missing_modules() {
    __setup
    __record htop htop
    __record vscode code
    __installed $'code\tinstall\tinstalled\t1'
    __remember

    # A named one is a problem, whether it was removed or never installed.
    mp_run upgrade vscode htop nerd-font -y
    assert_status 1
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "[ERR ] [htop] is not installed; 'mp install htop' installs it"
    assert_contains "$RUN_STDERR" "[ERR ] [nerd-font] is not installed; 'mp install nerd-font' installs it"
    assert_contains "$RUN_STDERR" "nothing was upgraded"
    __assert_untouched "named"

    __hook nerd-font installed.sh 'exit 0'
    mp_run upgrade nerd-font -y
    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [nerd-font] was not installed by mp; 'mp install --force nerd-font'"
    __assert_untouched "not installed by mp"

    __hook nerd-font installed.sh 'exit 7'
    mp_run upgrade nerd-font -y
    assert_status 1
    assert_contains "$RUN_STDERR" "installed.sh failed with status 7"
    __assert_untouched "failed detection"

    mp_run upgrade -y
    assert_status 0
    assert_contains "$RUN_STDERR" "[WARN] [htop] is not installed"
    assert_eq "ID      RESULT  DETAIL
vscode  OK      2" "$(sed -n '/RESULT/,$p' <<< "$RUN_STDOUT")"
}

test_a_problem_stops_only_named_targets() {
    __setup
    __record htop htop
    __record vscode code
    __record nerd-font fonts
    __record mysql-server mysql-server-lts
    sed -i 's/package/archive/' "$REGISTRY/vscode.conf"
    printf 'BOGUS=1\n' >> "$MP_MODULES/nerd-font/module.conf"
    __remember

    mp_run upgrade htop vscode -y
    assert_status 1
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "'mp remove vscode', then 'mp install vscode'"
    __assert_untouched "changed strategy"

    mp_run upgrade htop nerd-font -y
    assert_status 1
    __assert_untouched "broken module.conf"

    mp_run upgrade -y
    assert_status 1
    assert_eq "ID         RESULT  DETAIL
htop       OK      2
nerd-font  FAILED  module files
vscode     FAILED  version check" "$(sed -n '/RESULT/,$p' <<< "$RUN_STDOUT")"

    # Only the problems are left, and nothing is asked.
    __installed $'mysql-server-lts\tinstall\tinstalled\t2'
    rm -- "$REGISTRY/htop.conf"
    mp_run upgrade
    assert_status 1
    assert_contains "$RUN_STDOUT" "nerd-font  FAILED  module files"
}

test_a_failed_module_does_not_stop_the_others() {
    local before

    __setup
    __record htop htop
    __record vscode code
    before="$(cat -- "$REGISTRY/htop.conf")"
    mock_reply apt-get 100 --args "* htop"

    mp_run upgrade -y

    assert_status 1
    assert_eq "ID      RESULT  DETAIL
htop    FAILED  package upgrade
vscode  OK      2" "$(sed -n '/RESULT/,$p' <<< "$RUN_STDOUT")"
    assert_eq "$before" "$(cat -- "$REGISTRY/htop.conf")"
    assert_not_contains "$RUN_STDERR" "--force"
}

test_a_failed_hook() {
    __setup
    __record htop htop
    __remember
    __hook htop pre-install.sh 'exit 3'

    mp_run upgrade htop -y
    assert_status 1
    assert_contains "$RUN_STDOUT" "htop  FAILED  pre-install.sh"
    assert_not_contains "$(cat -- "$MOCK_LOG")" "$__UPGRADE"
    assert_eq "$BEFORE" "$(cat -- "$REGISTRY"/*)"

    # The next mp upgrade would not run this one again.
    rm -- "$MP_MODULES/htop/pre-install.sh"
    __hook htop post-install.sh 'exit 3'
    mp_run upgrade htop -y
    assert_status 1
    assert_contains "$RUN_STDOUT" "htop  FAILED  post-install.sh"
    assert_contains "$RUN_STDERR" "'mp install --force htop' does"
    assert_eq "$BEFORE" "$(cat -- "$REGISTRY"/*)"
}

# shellcheck disable=SC2016 # expanded by the hook
test_answers_are_never_asked() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=()

    __setup
    __installed $'mysql-server-lts\tinstall\tinstalled\t1' $'htop\tinstall\tinstalled\t1'
    __record mysql-server mysql-server-lts
    __record htop htop
    __remember

    # DATA_DIR has neither a recorded answer nor a default. ROOT_PASSWORD is a secret, which does not count.
    __dialog steps mysql-server -y
    assert_status 1
    assert_contains "$RUN_STDOUT" "[mysql-server] DATA_DIR has no recorded answer and no default; 'mp install --force mysql-server'"
    assert_not_contains "$RUN_STDOUT" "ROOT_PASSWORD"
    __assert_untouched "missing answer"

    mp_run upgrade -y
    assert_status 1
    assert_contains "$RUN_STDOUT" "htop          OK      2"
    assert_contains "$RUN_STDOUT" "mysql-server  FAILED  answers"

    # TOOLS and PORT, added after the install, have a default.
    __answers mysql-server '{"CHANNEL": "lts", "DATA_DIR": "/data"}'
    __hook mysql-server post-install.sh 'echo "post $ANSWER_DATA_DIR $ANSWER_PORT <$ANSWER_ROOT_PASSWORD>" >> "$MOCK_LOG"'
    mp_run upgrade mysql-server -y
    assert_status 0
    assert_contains "$(cat -- "$MOCK_LOG")" "post /data 3306 <>"
    assert_eq '{"CHANNEL":"lts","CUSTOM_PORT":"0","DATA_DIR":"/data","PORT":"3306","TOOLS":""}' \
        "$(jq -cS . "$REGISTRY/mysql-server.answers.json")"
}

test_a_recorded_answer_that_is_not_valid_any_more() {
    __setup
    __record vscode code-old
    __answers vscode '{"CHANNEL": "code-old"}'
    mock_reply apt-cache 0 --stdout $'code-old:\n  Candidate: 2\n'
    __installed $'code-old\tinstall\tinstalled\t1'
    __remember

    mp_run upgrade vscode -y

    assert_status 1
    assert_contains "$RUN_STDERR" "the recorded answer for CHANNEL is not valid any more"
    assert_contains "$RUN_STDERR" "'mp install --force vscode' asks again"
    __assert_untouched "invalid answer"
}

test_old_lists_are_updated_before_the_lookup() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("[sudo] " "" "Upgrade? [y/N] " $'y\n')

    __setup
    __record htop htop
    __record vscode code
    touch -d "8 days ago" -- "$LISTS"

    mp_run upgrade -y
    assert_status 0
    assert_eq "sudo -n true
sudo apt-get update
apt-cache policy -- htop code
$__UPGRADE htop
$__UPGRADE code" "$(__steps)"

    # The password comes before the confirmation.
    : > "$MOCK_LOG"
    mock_reply sudo 1 --args "-n true"
    mock_reply sudo 0 --args "-v" --stdout $'[sudo] password\n'
    __dialog steps htop
    assert_status 0
    assert_eq 1 "$(grep -c '^sudo -v' "$MOCK_LOG")"
    assert_eq 1 "$(grep -c '^sudo apt-get update' "$MOCK_LOG")"

    # A failure is a warning.
    mock_reply apt-get 100 --args update
    mp_run upgrade htop -y
    assert_status 0
    assert_contains "$RUN_STDERR" "[WARN] apt-get update failed"
}

test_lists_are_not_updated_without_need() {
    __setup
    __record htop htop
    __remember

    mp_run upgrade -y
    assert_status 0
    assert_not_contains "$(cat -- "$MOCK_LOG")" "apt-get update"

    # Nobody can confirm, so nothing will be upgraded.
    __record htop htop
    : > "$MOCK_LOG"
    rm -- "$MP_STATE_DIR/mp.lock"
    touch -d "8 days ago" -- "$LISTS"
    mp_run upgrade
    assert_status 2
    assert_contains "$RUN_STDERR" "more than 7 days old"
    __assert_untouched "nobody to ask"
}

test_the_confirmation() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=()

    __setup
    __record htop htop
    __remember

    mp_run upgrade htop
    assert_status 2
    assert_contains "$RUN_STDOUT" "htop  1          2"
    assert_contains "$RUN_STDERR" "cannot ask for the confirmation; use -y"
    __assert_untouched "no terminal"

    __dialog steps htop --non-interactive
    assert_status 2
    __assert_untouched "--non-interactive"

    # shellcheck disable=SC2034 # read through a nameref
    steps=("Upgrade? [y/N] " $'\n')
    __dialog steps htop
    assert_status 1
    assert_contains "$RUN_STDOUT" "nothing was upgraded"
    __assert_untouched "no"

    # shellcheck disable=SC2034 # read through a nameref
    steps=("Upgrade? [y/N] " $'\x04')
    __dialog steps htop
    assert_status 1
    __assert_untouched "Ctrl-D"

    # shellcheck disable=SC2034 # read through a nameref
    steps=("Upgrade? [y/N] " $'y\n')
    __dialog steps htop
    assert_status 0
    assert_contains "$RUN_STDOUT" "htop  OK      2"
}

# shellcheck disable=SC2016 # expanded by the inner bash
test_the_versions_are_shown_when_stdout_is_a_file() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("htop  1          2" "" "Upgrade? [y/N] " $'y\n')

    __setup
    __record htop htop
    run_dialog steps bash -c '"$1" upgrade htop > out 2> err' _ "$HARNESS_REPO_DIR/mp"

    assert_status 0
    assert_contains "$(cat out)" "htop  1          2"
    assert_contains "$(cat out)" "htop  OK"
}

test_non_interactive_warns_once() {
    __setup
    __record htop htop
    __record vscode code
    touch -d "8 days ago" -- "$LISTS"

    mp_run upgrade -y --non-interactive

    assert_status 0
    assert_eq 1 "$(grep -c 'covers only the questions of mp' <<< "$RUN_STDERR")"
}

# Another run changes the registry while the confirmation waits: sudo is started after it, before the entry is read.
# shellcheck disable=SC2016 # expanded by the mock
test_the_registry_is_read_again() {
    __setup
    __record htop htop
    __record vscode code
    mv -- "$SANDBOX/bin/sudo" "$SANDBOX/bin/plain-sudo"
    printf '#!/usr/bin/env bash\n%s\n' 'if [[ "$1" == -* ]]; then
        rm -f -- "$MP_STATE_DIR/registry/htop.conf"
        sed -i "s/^STRATEGY=.*/STRATEGY=archive/" "$MP_STATE_DIR/registry/vscode.conf"
        exit 0
    fi
    exit 9' > "$SANDBOX/bin/sudo"
    chmod +x -- "$SANDBOX/bin/sudo"

    mp_run upgrade -y

    assert_status 1
    assert_eq "ID      RESULT   DETAIL
htop    SKIPPED  not installed any more
vscode  FAILED   registry" "$(sed -n '/RESULT/,$p' <<< "$RUN_STDOUT")"
    assert_contains "$RUN_STDERR" "'mp remove vscode', then 'mp install vscode'"
    assert_no_file "$REGISTRY/htop.conf"
}

test_versions_changed_without_mp_are_corrected() {
    __setup
    __record mysql-server mysql-server-lts
    __answers mysql-server '{"CHANNEL": "lts", "DATA_DIR": "/data"}'
    __hook mysql-server post-install.sh 'exit 1'

    # Without -y and without sudo.
    mp_run upgrade
    assert_status 0
    assert_contains "$RUN_STDERR" "[mysql-server] the recorded version is corrected from 1 to 2"
    assert_eq 'VERSION="2"
INSTALLED_AT="2026-01-01T00:00:00Z"' "$(head -n 2 "$REGISTRY/mysql-server.conf")"
    assert_eq '{"CHANNEL":"lts","DATA_DIR":"/data"}' "$(jq -cS . "$REGISTRY/mysql-server.answers.json")"
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo

    # Beside an upgrade, and without a word when it is correct.
    __record mysql-server mysql-server-lts
    __record htop htop
    mp_run upgrade -y
    assert_status 0
    assert_contains "$(cat -- "$REGISTRY/mysql-server.conf")" 'VERSION="2"'
    assert_not_contains "$RUN_STDOUT" "mysql-server"
    __installed $'htop\tinstall\tinstalled\t2' $'mysql-server-lts\tinstall\tinstalled\t2'
    mp_run upgrade
    assert_eq "[INFO] nothing to upgrade" "$RUN_STDERR"
}

test_a_version_that_cannot_be_corrected_is_a_warning() {
    __setup
    __record mysql-server mysql-server-lts
    __answers mysql-server '{'

    mp_run upgrade

    assert_status 0
    assert_contains "$RUN_STDERR" "[WARN] [mysql-server] the recorded version could not be corrected"
    assert_contains "$(cat -- "$REGISTRY/mysql-server.conf")" "VERSION=1"
}

test_root_a_second_run_and_refused_sudo() {
    __setup
    __record htop htop
    __remember

    mock_reply sudo 1
    mp_run upgrade -y
    assert_status 1
    assert_eq "$BEFORE" "$(cat -- "$REGISTRY"/*)"
    assert_not_contains "$(cat -- "$MOCK_LOG")" "apt-get"

    : > "$MOCK_LOG"
    exec {lock}<> "$MP_STATE_DIR/mp.lock"
    flock -n "$lock"
    mp_run upgrade -y
    assert_status 1
    assert_contains "$RUN_STDERR" "another mp run is in progress"
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo

    mock_reply id 0 --stdout $'0\n'
    mp_run upgrade -y
    assert_status 1
    assert_contains "$RUN_STDERR" "do not run mp as root"
}

# shellcheck disable=SC2016 # expanded by the hook
test_ctrl_c_ends_the_run() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("hook runs" $'\x03')

    __setup
    __record htop htop
    __record vscode code
    __remember
    __hook htop post-install.sh 'echo "hook runs"; sleep 5; echo late >> "$MOCK_LOG"'

    __dialog steps -y

    assert_status 130
    assert_contains "$RUN_STDOUT" "[htop] interrupted"
    assert_not_contains "$RUN_STDOUT" "RESULT"
    assert_not_contains "$(cat -- "$MOCK_LOG")" "late"
    assert_eq "$BEFORE" "$(cat -- "$REGISTRY"/*)"
    assert_eq "" "$(find "$TMPDIR" -name 'mp-*')" "work directories are deleted"

    # The next mp upgrade may find the new version and would not run the hook again.
    assert_contains "$RUN_STDOUT" "'mp install --force htop' does"
}

# The next mp upgrade does all of it again, so there is no hint.
test_ctrl_c_before_the_packages_are_upgraded() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("hook runs" $'\x03')

    __setup
    __record htop htop
    __hook htop pre-install.sh 'echo "hook runs"; sleep 5'
    __hook htop post-install.sh 'exit 0'

    __dialog steps -y

    assert_status 130
    assert_contains "$RUN_STDOUT" "[htop] interrupted"
    assert_not_contains "$RUN_STDOUT" "--force"
    assert_not_contains "$(cat -- "$MOCK_LOG")" "$__UPGRADE"
}

test_ctrl_c_during_the_version_check() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("checking versions: 0/1" $'\x03')

    __setup
    cp -r -- "$HARNESS_TESTS_DIR/fixtures/catalogs/basic/modules/apache-maven" "$MP_MODULES/"
    printf '#!/usr/bin/env bash\nset -euo pipefail\nexit 0\n' > "$MP_MODULES/apache-maven/installed.sh"
    printf '%s\n' VERSION=3.9 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=github STRATEGY=archive \
        > "$REGISTRY/apache-maven.conf"
    rm -- "$SANDBOX/bin/curl"
    printf '#!/usr/bin/env bash\nexec sleep 5\n' > "$SANDBOX/bin/curl"
    chmod +x -- "$SANDBOX/bin/curl"

    __dialog steps

    assert_status 130
    assert_not_contains "$RUN_STDOUT" "interrupted"
    assert_eq "" "$(find "$TMPDIR" -name 'mp-*')" "work directories are deleted"
}

test_usage_errors_exit_2() {
    __setup
    __record htop htop
    __remember

    mp_run upgrade --force
    assert_status 2
    assert_contains "$RUN_STDERR" "Unknown option: --force. Run 'mp help upgrade' for usage."

    mp_run upgrade htop nope -y
    assert_status 2
    assert_contains "$RUN_STDERR" "module not found: nope"
    __assert_untouched "unknown module"
}

# shellcheck disable=SC2016 # expanded by the hook
test_a_hold_set_during_the_confirmation() {
    __setup
    __record htop htop
    __record vscode code
    __hook htop pre-install.sh 'echo pre >> "$MOCK_LOG"'
    mock_hold_at_sudo htop

    mp_run upgrade -y

    assert_status 1
    assert_contains "$RUN_STDOUT" "htop    FAILED  registry"
    assert_contains "$RUN_STDOUT" "vscode  OK      2"
    assert_contains "$RUN_STDERR" "end the hold with: mp unhold htop"
    assert_not_contains "$(cat -- "$MOCK_LOG")" "pre"
    assert_contains "$(cat -- "$REGISTRY/htop.conf")" VERSION=1
}

# Adds the module tool: a .deb from GitHub whose names depend on an answer, and whose release 2.0 is published. The
# hooks log the version and the files they find.
# shellcheck disable=SC2016 # expanded by the hooks
__use_release() {
    local dir="$MP_MODULES/tool"

    mkdir -- "$dir"
    printf '%s\n' NAME=Tool DESCRIPTION=x CATEGORY=dev SOURCE=github STRATEGY=deb REPOSITORY=o/tool \
        'ASSET="{CHANNEL}_{VERSION}.deb"' 'DEB_PACKAGE="{CHANNEL}"' > "$dir/module.conf"
    printf '%s\n' '{"questions": [{"name": "CHANNEL", "type": "text", "prompt": "Channel?", "default": "tool"}]}' \
        > "$dir/questions.json"
    __hook tool pre-install.sh 'echo "pre $MP_VERSION $(ls "$MP_DOWNLOAD_DIR")" >> "$MOCK_LOG"'
    __hook tool post-install.sh 'echo "post $MP_VERSION $(ls "$MP_DOWNLOAD_DIR")" >> "$MOCK_LOG"'

    build_deb tool "$SANDBOX/tool.deb"
    mock_download https://example.com/tool_2.0.deb "$SANDBOX/tool.deb"
    mock_reply dpkg 0 --args "--print-architecture" --stdout $'amd64\n'
    __publish tool_2.0.deb "$(sha256sum "$SANDBOX/tool.deb" | cut -d' ' -f1)"
}

# Publishes the release v2.0 of the module tool with one asset: __publish <name> <checksum>.
__publish() {
    mock_redirect https://github.com/o/tool/releases/latest https://github.com/o/tool/releases/tag/v2.0
    mock_reply curl 0 --args "*-- https://api.github.com/repos/o/tool/releases/latest" \
        --stdout $'HTTP/2 200 \r\n\r\n'"{\"tag_name\": \"v2.0\", \"assets\": [{\"name\": \"$1\",
            \"digest\": \"sha256:$2\", \"browser_download_url\": \"https://example.com/$1\"}]}"
}

# Records the module tool with version 1.0.
__record_tool() {
    printf '%s\n' VERSION=1.0 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=github STRATEGY=deb PACKAGE=tool \
        > "$REGISTRY/tool.conf"
    __answers tool '{"CHANNEL": "tool"}'
    __installed $'tool\tinstall\tinstalled\t1' $'htop\tinstall\tinstalled\t1'
}

test_a_release_is_upgraded() {
    __setup
    __use_release
    __record_tool
    # The answer is the recorded one, in every key.
    sed -i 's/"default": "tool"/"default": "other"/' "$MP_MODULES/tool/questions.json"

    mp_run upgrade tool -y

    assert_status 0
    assert_eq "ID    INSTALLED  LATEST
tool  1.0        2.0
ID    RESULT  DETAIL
tool  OK      2.0" "$RUN_STDOUT"
    assert_eq "aria2c
pre 2.0 tool_2.0.deb
sudo
post 2.0 tool_2.0.deb" "$(grep -E '^(aria2c|pre|sudo apt|post)' "$MOCK_LOG" | sed -E 's/^(aria2c|sudo) .*/\1/')"
    assert_contains "$(cat -- "$REGISTRY/tool.conf")" 'VERSION="2.0"'
    assert_no_file "$MP_CACHE_DIR/tool"

    # Up to date now, so nothing is resolved.
    : > "$MOCK_LOG"
    mp_run upgrade tool -y
    assert_status 0
    assert_not_contains "$(cat -- "$MOCK_LOG")" api.github.com
}

test_a_release_that_apt_upgraded_is_only_recorded() {
    local version

    for version in 2.0 2.0-1 1:2.0-1~ubuntu; do
        __reset_tool
        __installed $'tool\tinstall\tinstalled\t'"$version"

        mp_run upgrade tool -y

        assert_status 0
        assert_contains "$RUN_STDERR" "[tool] the recorded version is corrected from 1.0 to 2.0"
        assert_contains "$(cat -- "$REGISTRY/tool.conf")" 'VERSION="2.0"'
        assert_not_contains "$(cat -- "$MOCK_LOG")" aria2c
        assert_not_contains "$(cat -- "$MOCK_LOG")" apt-get
    done

    # Any other version is upgraded.
    for version in 1.9 2.0.1 2.0~rc1-1 12.0; do
        __reset_tool
        __installed $'tool\tinstall\tinstalled\t'"$version"
        mp_run outdated
        assert_contains "$RUN_STDOUT" "1.0        2.0" "$version"
    done
}

# Another run upgrades the module after the lookup has read its entry.
# shellcheck disable=SC2016 # expanded by the mock
test_a_record_that_another_run_changed_stays() {
    __reset_tool
    __installed $'tool\tinstall\tinstalled\t2.0'
    printf '#!/usr/bin/env bash\nsed -i "s/^VERSION=.*/VERSION=3.0/" %q\nexec %q "$@"\n' \
        "$REGISTRY/tool.conf" "$(command -v flock)" > "$SANDBOX/bin/flock"
    chmod +x -- "$SANDBOX/bin/flock"

    mp_run upgrade tool -y

    assert_status 0
    assert_contains "$(cat -- "$REGISTRY/tool.conf")" "VERSION=3.0"
    assert_not_contains "$RUN_STDERR" "corrected"
}

# Starts again with the module tool recorded as 1.0.
__reset_tool() {
    if [[ ! -d "$MP_MODULES/tool" ]]; then
        __setup
        __use_release
    fi

    rm -f -- "$MP_MODULES/tool/post-install.sh"
    __record_tool
    : > "$MOCK_LOG"
}

# shellcheck disable=SC2016 # expanded by the hook
test_a_release_with_a_failed_hook_is_tried_again() {
    __setup
    __use_release
    __record_tool
    __hook tool post-install.sh 'exit 1'

    mp_run upgrade tool -y
    assert_status 1
    assert_contains "$RUN_STDERR" "[tool] the next 'mp upgrade' runs post-install.sh again"
    assert_not_contains "$RUN_STDERR" "--force"
    assert_file "$MP_CACHE_DIR/tool/2.0/tool_2.0.deb"

    # dpkg has the new version by now, but the hook is still due.
    __installed $'tool\tinstall\tinstalled\t2.0'
    __hook tool post-install.sh 'echo again >> "$MOCK_LOG"'
    mp_run upgrade tool -y
    assert_status 0
    assert_contains "$(cat -- "$MOCK_LOG")" again
}

test_ctrl_c_in_the_hook_of_a_release() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("hook runs" $'\x03')

    __setup
    __use_release
    __record_tool
    __hook tool post-install.sh 'echo "hook runs"; sleep 5'

    __dialog steps -y

    assert_status 130
    assert_contains "$RUN_STDOUT" "[tool] interrupted"
    assert_not_contains "$RUN_STDOUT" "--force"
}

test_release_problems_before_the_confirmation() {
    __setup
    __use_release
    __record_tool
    __record htop htop
    __publish other.deb ""
    __remember

    mp_run upgrade tool htop -y
    assert_status 1
    assert_contains "$RUN_STDERR" "[tool] ASSET=tool_{VERSION}.deb matches no asset"
    __assert_untouched "no asset"

    mp_run upgrade -y
    assert_status 1
    assert_contains "$RUN_STDOUT" "tool  FAILED  release"
    assert_contains "$RUN_STDOUT" "htop  OK      2"
}

# Adds the module yq: a program from GitHub whose release 2.0 is published.
__use_binary() {
    mkdir -- "$MP_MODULES/yq"
    printf '%s\n' NAME=yq DESCRIPTION=x CATEGORY=dev SOURCE=github STRATEGY=binary REPOSITORY=o/yq ASSET=yq_amd64 \
        BIN=yq > "$MP_MODULES/yq/module.conf"
    printf '#!/bin/sh\necho new\n' > "$SANDBOX/yq_amd64"
    mock_download https://example.com/yq_amd64 "$SANDBOX/yq_amd64"
    mock_reply dpkg 0 --args "--print-architecture" --stdout $'amd64\n'
    mock_redirect https://github.com/o/yq/releases/latest https://github.com/o/yq/releases/tag/v2.0
    mock_reply curl 0 --args "*-- https://api.github.com/repos/o/yq/releases/latest" \
        --stdout $'HTTP/2 200 \r\n\r\n'"{\"tag_name\": \"v2.0\", \"assets\": [{\"name\": \"yq_amd64\",
            \"digest\": \"sha256:$(sha256sum "$SANDBOX/yq_amd64" | cut -d' ' -f1)\",
            \"browser_download_url\": \"https://example.com/yq_amd64\"}]}"
}

# Installs and records version 1.0 of yq: __record_binary [line]...
__record_binary() {
    mkdir -p -- "$REGISTRY" "$MP_INSTALL_DIR/yq" "$MP_BIN_DIR"
    printf '#!/bin/sh\necho old\n' > "$MP_INSTALL_DIR/yq/yq"
    chmod +x -- "$MP_INSTALL_DIR/yq/yq"
    ln -s -- "$MP_INSTALL_DIR/yq/yq" "$MP_BIN_DIR/yq"
    printf '%s\n' VERSION=1.0 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=github STRATEGY=binary \
        "INSTALL_PATH=$MP_INSTALL_DIR/yq" "LINK=$MP_BIN_DIR/yq" "$@" > "$REGISTRY/yq.conf"
}

# Checks what the command yq prints, and that nothing else is in the two folders: __assert_binary <text> [message]
__assert_binary() {
    assert_eq "$1" "$("$MP_BIN_DIR/yq")" "${2:-}"
    assert_eq yq "$(ls -A -- "$MP_INSTALL_DIR")" "install folder ${2:-}"
    assert_eq yq "$(ls -A -- "$MP_BIN_DIR")" "bin folder ${2:-}"
}

# Presses Ctrl-C while mp waits for a command: __ctrl_c_in <command> <glob>. The first call whose arguments match the glob
# waits before it does its work.
# shellcheck disable=SC2016 # expanded by the script
__ctrl_c_in() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("waiting" $'\x03')

    printf '#!/usr/bin/env bash\nglob=%q\nflag=%q\nreal=%q\n%s\n' "$2" "$SANDBOX/waited" "$(type -P "$1")" \
        'if [[ "$*" == $glob && ! -e "$flag" ]]; then
            : > "$flag"
            echo waiting >&2
            sleep 0.7
        fi
        exec "$real" "$@"' > "$SANDBOX/bin/$1"
    chmod +x -- "$SANDBOX/bin/$1"

    __dialog steps yq -y

    rm -- "$SANDBOX/bin/$1"
    hash -r
    assert_file "$SANDBOX/waited"
}

# Puts yq on hold at the first call of sudo, which a hook causes, as another run would during the confirmation:
# __hold_binary_at_sudo <hook>.
# shellcheck disable=SC2016 # expanded by the hook
__hold_binary_at_sudo() {
    __hook yq "$1" 'echo hook >> "$MOCK_LOG"'
    rm -- "$SANDBOX/bin/sudo"
    printf '#!/usr/bin/env bash\necho HOLD=1 >> %q\n' "$REGISTRY/yq.conf" > "$SANDBOX/bin/sudo"
    chmod +x -- "$SANDBOX/bin/sudo"
}

test_a_binary_is_upgraded_as_the_user() {
    __setup
    __use_binary
    __record_binary

    # The name changes, and so does the folder for new modules.
    sed -i 's/^BIN=.*/BIN=yq4/' "$MP_MODULES/yq/module.conf"
    MP_INSTALL_DIR="$SANDBOX/other" mp_run upgrade yq -y --non-interactive

    assert_status 0
    assert_contains "$RUN_STDERR" "[WARN] [yq] stays in $MP_INSTALL_DIR"
    assert_no_file "$SANDBOX/other"
    assert_eq new "$("$MP_BIN_DIR/yq4")"
    assert_eq yq4 "$(ls -A -- "$MP_BIN_DIR")" "the old link is gone"
    assert_eq yq "$(ls -A -- "$MP_INSTALL_DIR")"
    assert_eq "VERSION=\"2.0\"
INSTALL_PATH=\"$MP_INSTALL_DIR/yq\"
LINK=\"$MP_BIN_DIR/yq4\"" "$(grep -E '^(VERSION|INSTALL_PATH|LINK)' "$REGISTRY/yq.conf")"
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo
    assert_not_contains "$RUN_STDERR" "APT"
}

test_sudo_for_a_hook_or_a_package_beside_a_binary() {
    __setup
    __use_binary
    __record_binary
    __hook yq post-install.sh true

    mp_run upgrade yq -y
    assert_status 0
    assert_contains "$(cat -- "$MOCK_LOG")" "sudo -n true"

    : > "$MOCK_LOG"
    rm -r -- "$MP_MODULES/yq/post-install.sh" "$MP_INSTALL_DIR" "$MP_BIN_DIR"
    __record_binary
    __record htop htop
    mp_run upgrade -y
    assert_status 0
    assert_contains "$(cat -- "$MOCK_LOG")" "sudo -n true"
    __assert_binary new
}

test_a_failed_hook_puts_the_old_binary_back() {
    __setup
    __use_binary
    __record_binary
    __hook yq post-install.sh 'exit 1'

    mp_run upgrade yq -y
    assert_status 1
    assert_contains "$RUN_STDOUT" "yq  FAILED  post-install.sh"
    assert_contains "$RUN_STDERR" "[yq] the next 'mp upgrade' runs post-install.sh again"
    __assert_binary old
    assert_contains "$(cat -- "$REGISTRY/yq.conf")" VERSION=1.0

    __hook yq post-install.sh true
    mp_run upgrade yq -y
    assert_status 0
    __assert_binary new
}

test_a_conflict_is_a_problem_before_the_confirmation() {
    __setup
    __use_binary
    __record_binary
    __record htop htop
    ln -sfn -- /usr/bin/true "$MP_BIN_DIR/yq"
    __remember

    mp_run upgrade yq htop -y
    assert_status 1
    assert_contains "$RUN_STDERR" "[yq] $MP_BIN_DIR/yq exists already"
    assert_contains "$RUN_STDERR" "nothing was upgraded"
    __assert_untouched "conflict"

    mp_run upgrade -y
    assert_status 1
    assert_contains "$RUN_STDOUT" "yq    FAILED  check"
    assert_contains "$RUN_STDOUT" "htop  OK      2"
    assert_not_contains "$(cat -- "$MOCK_LOG")" aria2c
}

test_ctrl_c_before_and_during_the_registry() {
    __setup
    __use_binary
    __record_binary

    # While the new folder is renamed.
    __ctrl_c_in mv '*.yq.new */yq'
    assert_status 130
    assert_contains "$RUN_STDOUT" "[yq] interrupted"
    __assert_binary old
    assert_contains "$(cat -- "$REGISTRY/yq.conf")" VERSION=1.0

    # While the entry is written, where Ctrl-C is ignored (D132).
    rm -- "$SANDBOX/waited"
    __ctrl_c_in mv '*/yq.conf'
    assert_status 0
    assert_not_contains "$RUN_STDOUT" interrupted
    __assert_binary new
    assert_contains "$(cat -- "$REGISTRY/yq.conf")" 'VERSION="2.0"'
}

test_ctrl_c_during_an_undo() {
    __setup
    __use_binary
    __record_binary
    __hook yq post-install.sh 'exit 1'

    __ctrl_c_in mv '*.yq.old */yq'

    assert_status 130
    assert_contains "$RUN_STDOUT" "[yq] interrupted"
    __assert_binary old
    assert_contains "$(cat -- "$REGISTRY/yq.conf")" VERSION=1.0
}

test_a_binary_on_hold() {
    __setup
    __use_binary
    __record_binary HOLD=1

    mp_run upgrade yq -y

    assert_status 0
    assert_contains "$RUN_STDERR" "[yq] is on hold, so it is not upgraded"
    __assert_binary old
}

test_a_hold_of_a_binary_during_the_confirmation() {
    __setup
    __use_binary
    __record_binary
    __hold_binary_at_sudo pre-install.sh

    mp_run upgrade yq -y

    assert_status 1
    assert_contains "$RUN_STDOUT" "yq  FAILED  registry"
    assert_contains "$RUN_STDERR" "end the hold with: mp unhold yq"
    assert_not_contains "$(cat -- "$MOCK_LOG")" hook
    __assert_binary old
}

# Adds the module app: an archive from GitHub whose release 2.0 is published.
__use_archive() {
    mkdir -p -- "$MP_MODULES/app" "$SANDBOX/source/app-2.0"
    printf '%s\n' NAME=App DESCRIPTION=x CATEGORY=dev SOURCE=github STRATEGY=archive REPOSITORY=o/app \
        'ASSET=app-{VERSION}.tgz' 'ARCHIVE_ROOT="*"' BIN=app DESKTOP_EXEC=app KEEP_PATH=settings \
        > "$MP_MODULES/app/module.conf"
    printf '#!/bin/sh\necho new\n' > "$SANDBOX/source/app-2.0/app"
    printf 'new\n' > "$SANDBOX/source/app-2.0/settings"
    tar -C "$SANDBOX/source" -czf "$SANDBOX/app-2.0.tgz" app-2.0
    mock_download https://example.com/app-2.0.tgz "$SANDBOX/app-2.0.tgz"
    mock_reply dpkg 0 --args "--print-architecture" --stdout $'amd64\n'
    mock_redirect https://github.com/o/app/releases/latest https://github.com/o/app/releases/tag/v2.0
    mock_reply curl 0 --args "*-- https://api.github.com/repos/o/app/releases/latest" \
        --stdout $'HTTP/2 200 \r\n\r\n'"{\"tag_name\": \"v2.0\", \"assets\": [{\"name\": \"app-2.0.tgz\",
            \"digest\": \"sha256:$(sha256sum "$SANDBOX/app-2.0.tgz" | cut -d' ' -f1)\",
            \"browser_download_url\": \"https://example.com/app-2.0.tgz\"}]}"
}

# Installs and records version 1.0 of app, with a menu entry.
__record_archive() {
    MENU="$HOME/.local/share/applications"
    mkdir -p -- "$REGISTRY" "$MP_INSTALL_DIR/app" "$MP_BIN_DIR" "$MENU"
    printf '#!/bin/sh\necho old\n' > "$MP_INSTALL_DIR/app/app"
    chmod +x -- "$MP_INSTALL_DIR/app/app"
    printf 'mine\n' > "$MP_INSTALL_DIR/app/settings"
    ln -s -- "$MP_INSTALL_DIR/app/app" "$MP_BIN_DIR/app"
    printf 'old\n' > "$MENU/mp-app.desktop"
    printf '%s\n' VERSION=1.0 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=github STRATEGY=archive \
        "INSTALL_PATH=$MP_INSTALL_DIR/app" "LINK=$MP_BIN_DIR/app" "DESKTOP=$MENU/mp-app.desktop" \
        > "$REGISTRY/app.conf"
}

# The new version has no menu entry any more.
test_an_archive_is_upgraded_as_the_user() {
    __setup
    __use_archive
    __record_archive
    sed -i '/^DESKTOP_EXEC/d' "$MP_MODULES/app/module.conf"

    mp_run upgrade app -y --non-interactive

    assert_status 0
    assert_eq new "$("$MP_BIN_DIR/app")"
    assert_eq mine "$(cat -- "$MP_INSTALL_DIR/app/settings")"
    assert_eq "app" "$(ls -A -- "$MP_INSTALL_DIR")"
    assert_eq "" "$(ls -A -- "$MENU")"
    assert_not_contains "$(cat -- "$REGISTRY/app.conf")" DESKTOP
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo
}

# shellcheck disable=SC2016 # expanded by the hook
test_a_running_archive() {
    local program_pid

    __setup
    __use_archive
    __record_archive
    __record htop htop
    start_program "$MP_INSTALL_DIR/app/daemon" program_pid

    # Without arguments, only this module fails (D99).
    mp_run upgrade -y
    assert_status 1
    assert_contains "$RUN_STDERR" "[app] is running, so its files cannot be replaced; close it, then try again: daemon ($program_pid)"
    assert_contains "$RUN_STDOUT" "app   FAILED  check"
    assert_contains "$RUN_STDOUT" "htop  OK"
    assert_not_contains "$(cat -- "$MOCK_LOG")" aria2c
    kill "$program_pid"

    # Started after the confirmation.
    rm -- "$MP_INSTALL_DIR/app/daemon"
    __hook app pre-install.sh 'cp -- "$(command -v bash)" "$MP_INSTALL_DIR/app/late"
mkfifo -- "$HOME/late.fifo"
"$MP_INSTALL_DIR/app/late" -c "read -r -t 60 <> \"\$HOME/late.fifo\"" </dev/null >/dev/null 2>&1 3>&- &
echo "$!" > "$HOME/late"
until [[ "$(readlink "/proc/$!/exe")" == */late ]]; do sleep 0.01; done'
    mp_run upgrade app -y
    assert_status 1
    assert_contains "$RUN_STDOUT" "app  FAILED  archive upgrade"
    assert_contains "$RUN_STDERR" "try again: late ($(cat -- "$HOME/late"))"
    assert_eq old "$("$MP_BIN_DIR/app")"
    assert_eq "app" "$(ls -A -- "$MP_INSTALL_DIR")"
    kill "$(cat -- "$HOME/late")"
}

# Adds the module ext: an archive that its resolve.sh finds, with version 2.0 and a SHA512 checksum.
__use_external() {
    mkdir -p -- "$MP_MODULES/ext" "$SANDBOX/source/ext-2.0"
    printf '%s\n' NAME=Ext DESCRIPTION=x CATEGORY=dev SOURCE=external STRATEGY=archive 'ARCHIVE_ROOT="*"' BIN=ext \
        > "$MP_MODULES/ext/module.conf"
    printf '#!/bin/sh\necho new\n' > "$SANDBOX/source/ext-2.0/ext"
    tar -C "$SANDBOX/source" -czf "$SANDBOX/ext.tgz" ext-2.0
    mock_download https://example.com/2.0/linux64 "$SANDBOX/ext.tgz"
    __hook ext resolve.sh "printf '%s\n' VERSION=2.0 URL=https://example.com/2.0/linux64 \\
    SHA512=$(sha512sum "$SANDBOX/ext.tgz" | cut -d' ' -f1)"
}

test_an_external_module_is_upgraded_as_the_user() {
    __setup
    __use_external
    mkdir -p -- "$MP_INSTALL_DIR/ext" "$MP_BIN_DIR"
    printf '#!/bin/sh\necho old\n' > "$MP_INSTALL_DIR/ext/ext"
    ln -s -- "$MP_INSTALL_DIR/ext/ext" "$MP_BIN_DIR/ext"
    printf '%s\n' VERSION=1.0 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=external STRATEGY=archive \
        "INSTALL_PATH=$MP_INSTALL_DIR/ext" "LINK=$MP_BIN_DIR/ext" > "$REGISTRY/ext.conf"

    mp_run upgrade ext -y

    assert_status 0
    assert_eq "ID   INSTALLED  LATEST
ext  1.0        2.0
ID   RESULT  DETAIL
ext  OK      2.0" "$RUN_STDOUT"
    assert_eq new "$("$MP_BIN_DIR/ext")"
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo
    assert_eq "" "$(find "$TMPDIR" -mindepth 1)" "work directories are deleted"
}

# shellcheck disable=SC2016 # expanded by the hook
test_the_file_of_a_hook_is_written_again() {
    local pin=/etc/apt/preferences.d/app.pref
    local real="$SANDBOX/root$pin"

    __setup
    __use_binary
    __record_binary "FILE=$pin" "FILE=$HOME/kept"
    mkdir -p -- "${real%/*}"
    printf 'old\n' | tee "$HOME/kept" > "$real"
    __hook yq post-install.sh "mp_record_file $pin; mp_record_file \"\$HOME/new\"; echo new | tee pin > \"\$HOME/new\"
        sudo install -m 644 -- pin \"\$MP_SYSTEM_ROOT$pin\"; [[ ! -e \$HOME/fail ]]"

    # A failure deletes only the new one.
    printf 'x\n' > "$HOME/fail"
    mp_run upgrade yq -y
    assert_status 1
    assert_no_file "$HOME/new"
    assert_file "$HOME/kept"
    assert_file "$real" --content new
    __assert_binary old

    rm -- "$HOME/fail"
    mp_run upgrade yq -y
    assert_status 0
    __assert_binary new
    assert_eq "FILE=\"$pin\"
FILE=\"$HOME/kept\"
FILE=\"$HOME/new\"" "$(grep FILE "$REGISTRY/yq.conf")"
}

test_a_file_that_the_hook_does_not_create() {
    __setup
    __use_binary
    __record_binary
    printf 'BIN=wrapper\n' >> "$MP_MODULES/yq/module.conf"
    __hook yq post-install.sh true

    mp_run upgrade yq -y

    assert_status 1
    assert_contains "$RUN_STDOUT" "yq  FAILED  installed files"
    assert_contains "$RUN_STDERR" "[yq] the new version has no file BIN=wrapper"
    __assert_binary old
}

# Adds the module app: a Python application whose version 2.0 is on PyPI.
__use_venv() {
    mkdir -- "$MP_MODULES/app"
    printf '%s\n' NAME=app DESCRIPTION=x CATEGORY=dev SOURCE=pypi STRATEGY=venv PIP_PACKAGE=app BIN=bin/app \
        > "$MP_MODULES/app/module.conf"
    mock_python app
    mock_reply curl 0 --args "*-- https://pypi.org/pypi/app/json" \
        --stdout $'HTTP/2 200 \r\n\r\n{ "info": { "version": "2.0" } }'
}

# Installs and records version 1.0 of app: __record_venv
__record_venv() {
    mkdir -p -- "$REGISTRY" "$MP_INSTALL_DIR/app/bin" "$MP_INSTALL_DIR/app/lib/python3.12" "$MP_BIN_DIR"
    printf '#!/bin/sh\necho old\n' > "$MP_INSTALL_DIR/app/bin/app"
    chmod +x -- "$MP_INSTALL_DIR/app/bin/app"
    ln -s -- "$MP_INSTALL_DIR/app/bin/app" "$MP_BIN_DIR/app"
    printf '%s\n' VERSION=1.0 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=pypi STRATEGY=venv \
        "INSTALL_PATH=$MP_INSTALL_DIR/app" "LINK=$MP_BIN_DIR/app" > "$REGISTRY/app.conf"
}

# Checks what the command app prints, and that nothing else is in the two folders: __assert_venv <text>
__assert_venv() {
    assert_eq "$1" "$("$MP_BIN_DIR/app")"
    assert_eq "app app" "$(ls -A -- "$MP_INSTALL_DIR") $(ls -A -- "$MP_BIN_DIR")"
}

test_a_python_application_is_upgraded_as_the_user() {
    __setup
    __use_venv
    __record_venv

    # pip fails first, so the old version stays.
    printf 'exit 1\n' > "$SANDBOX/pip.hook"
    mp_run upgrade app -y
    assert_status 1
    assert_contains "$RUN_STDOUT" "app  FAILED  venv upgrade"
    assert_contains "$RUN_STDERR" "[app] pip cannot install app==2.0"
    __assert_venv old
    assert_contains "$(< "$REGISTRY/app.conf")" VERSION=1.0

    rm -- "$SANDBOX/pip.hook"
    mp_run upgrade app -y --non-interactive
    assert_status 0
    assert_contains "$RUN_STDOUT" "app  1.0        2.0"
    __assert_venv app==2.0
    assert_contains "$(< "$REGISTRY/app.conf")" 'VERSION="2.0"'
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo

    mp_run upgrade app -y
    assert_status 0
    assert_contains "$RUN_STDERR" "nothing to upgrade"
}

test_a_package_that_a_new_version_needs() {
    __setup
    __use_venv
    __record_venv
    printf 'REQUIRES_PACKAGE=libpq5\n' >> "$MP_MODULES/app/module.conf"
    mock_reply dpkg-query 1 --args "* libpq5"
    __remember

    mp_run upgrade app -y

    assert_status 1
    assert_contains "$RUN_STDERR" "[app] needs more packages; install them with: sudo apt-get install libpq5"
    __assert_venv old
    __assert_untouched "missing package"
}

# Adds the module app, which follows the branch main, and publishes its first commit: __use_git
__use_git() {
    use_repository
    publish_program one
    mkdir -- "$MP_MODULES/app"
    printf '%s\n' NAME=app DESCRIPTION=x CATEGORY=dev SOURCE=git STRATEGY=git \
        REPOSITORY_URL=https://example.com/o/app.git BIN=app > "$MP_MODULES/app/module.conf"
}

# Prints the latest commit that was published.
__commit() {
    git -C "$SANDBOX/source" rev-parse HEAD
}

# shellcheck disable=SC2016 # expanded by the hook
test_a_checkout_is_upgraded_as_the_user() {
    local old

    __setup
    __use_git
    mp_run install app -y
    assert_status 0
    old="$(__commit)"
    : > "$MOCK_LOG"
    mp_run upgrade app -y
    assert_contains "$RUN_STDERR" "nothing to upgrade"

    # A history that does not continue the old one.
    git -C "$SANDBOX/source" commit --quiet --amend -m other
    publish_program two
    printf 'mine\n' > "$MP_INSTALL_DIR/app/app.local"
    mp_run upgrade app -y --non-interactive
    assert_status 0
    assert_contains "$RUN_STDOUT" "app  OK      $(__commit)"
    assert_eq two "$("$MP_BIN_DIR/app")"
    assert_eq app "$(ls -A -- "$MP_INSTALL_DIR")"
    assert_no_file "$MP_INSTALL_DIR/app/app.local"
    assert_not_contains "$(< "$REGISTRY/app.conf")" "$old"
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo

    # A build that fails brings the old version back, with what was built for it.
    printf 'built\n' > "$MP_INSTALL_DIR/app/built"
    old="$(__commit)"
    publish_program three
    __hook app post-install.sh 'echo "$MP_ACTION" > "$MP_INSTALL_DIR/app/app"; exit 3'
    mp_run upgrade app -y
    assert_status 1
    assert_contains "$RUN_STDOUT" "app  FAILED  post-install.sh"
    assert_eq two "$("$MP_BIN_DIR/app")"
    assert_file "$MP_INSTALL_DIR/app/built" --content built
    assert_eq app "$(ls -A -- "$MP_INSTALL_DIR")"
    assert_contains "$(< "$REGISTRY/app.conf")" "VERSION=\"$old\""
}

run_tests
