#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __OPTIONS='-y -o DPkg::Lock::Timeout=120 --'
readonly __SOURCE=/etc/apt/sources.list.d/mp-vscode.sources
readonly __KEY=/etc/apt/keyrings/mp-vscode.gpg

# Copies the questions catalog, whose modules are all native packages, and makes every command succeed. The packages
# count as installed with version 1.0, but only a recorded module is asked for.
__setup() {
    cp -r -- "$HARNESS_TESTS_DIR/fixtures/catalogs/questions" "$SANDBOX/catalog"
    export MP_MODULES="$SANDBOX/catalog/modules"
    export MP_CATEGORIES="$SANDBOX/catalog/categories"
    ROOT="$SANDBOX/root"
    REGISTRY="$MP_STATE_DIR/registry"

    mock_missing apt-fast
    mkdir -p -- "$ROOT/var/lib/apt/lists/partial"
    mock_reply sudo 0
    mock_reply apt-get 0
    mock_reply dpkg-query 0 --stdout $'installed\t1.0\n'
}

# Turns vscode into a module with its own repository, which APT downloads: __use_repository.
__use_repository() {
    sed -i 's/^SOURCE=.*/SOURCE=apt/' "$MP_MODULES/vscode/module.conf"
    printf '%s\n' REPO_KEY_URL=https://example.com/key REPO_URL=https://example.com/code REPO_SUITE=stable \
        REPO_COMPONENT=main >> "$MP_MODULES/vscode/module.conf"
    mock_reply curl 0 --stdout "armored key"
    mock_reply dpkg 0 --stdout $'amd64\n'
    mock_reply gpg 0 --args "*--dearmor*" --stdout "binary key"
    mock_reply gpg 0 --args "*--show-keys*" --stdout $'pub:-:\nfpr:::::::::ABCD:\n'
    mock_reply apt-get 0 --args "indextargets --format *" \
        --stdout "https://example.com/code/|stable|main|$__SOURCE:1"$'\n'
}

test_modules_that_share_a_source_need_one_update() {
    local module_id

    __setup
    __use_repository
    sed -i 's/^SOURCE=.*/SOURCE=apt/' "$MP_MODULES/htop/module.conf"
    grep '^REPO_' "$MP_MODULES/vscode/module.conf" >> "$MP_MODULES/htop/module.conf"
    echo APT_SOURCE_NAME=vscode >> "$MP_MODULES/htop/module.conf"

    mp_run install htop vscode -y

    assert_status 0
    assert_eq 1 "$(grep -c '^sudo apt-get update' "$MOCK_LOG")"
    assert_eq mp-vscode.sources "$(ls -- "$SANDBOX/root${__SOURCE%/*}")"

    for module_id in htop vscode; do
        assert_contains "$(cat -- "$REGISTRY/$module_id.conf")" "APT_SOURCE=\"$__SOURCE\"
APT_KEY=\"$__KEY\""
    done

    mp_run remove htop -y

    assert_status 0
    assert_contains "$RUN_STDOUT" "keep source  $__SOURCE (used by vscode)"
    assert_file "$SANDBOX/root$__SOURCE"

    mp_run remove vscode -y

    assert_status 0
    assert_no_file "$SANDBOX/root$__SOURCE"
    assert_no_file "$SANDBOX/root$__KEY"
}

# Writes a hook with strict mode: __hook <id> <hook> <body>.
# shellcheck disable=SC2016 # expanded by the hook
__hook() {
    printf '#!/usr/bin/env bash\nset -euo pipefail\nsource "$MP_LIB/core/hook-api.sh"\n%s\n' "$3" > "$MP_MODULES/$1/$2"
}

# Records a module as installed, with the package named after it: __record <id>.
__record() {
    mkdir -p -- "$REGISTRY"
    printf '%s\n' VERSION=0.9 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=native STRATEGY=package "PACKAGE=$1" \
        > "$REGISTRY/$1.conf"
}

# Checks that nothing ran with sudo and nothing was recorded, and that no work directory is left.
__assert_untouched() {
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo "$1"
    assert_no_file "$REGISTRY"
    assert_no_file "$MP_STATE_DIR/mp.lock"
    assert_eq "" "$(find "$TMPDIR" -name 'mp-*')" "work directories: $1"
}

# Runs mp install on a pseudo-terminal: __dialog <steps_name> [arg...].
__dialog() {
    local dialog_name="$1"
    shift

    run_dialog "$dialog_name" "$HARNESS_REPO_DIR/mp" install "$@"
}

# shellcheck disable=SC2016 # expanded by the hooks
test_the_steps_run_in_order_and_the_module_is_recorded() {
    __setup
    __use_repository
    printf 'PURGE_PATH=".config/{CHANNEL}*"\nPURGE_PATH=.vscode\n' >> "$MP_MODULES/vscode/module.conf"
    __hook vscode pre-install.sh 'echo "pre $MP_ACTION $ANSWER_CHANNEL" >> "$MOCK_LOG"; mp_set PORT 80; echo file > f'
    __hook vscode post-install.sh 'echo "post $HOOK_PORT $(cat f)" >> "$MOCK_LOG"'

    mp_run install code -y --set vscode.channel=code-insiders

    assert_status 0
    assert_eq "ID      ACTION   SOURCE  STRATEGY  ANSWERS
vscode  install  apt     package   CHANNEL=code-insiders
ID      RESULT  DETAIL
vscode  OK      1.0" "$RUN_STDOUT"
    assert_eq "sudo -n true
pre install code-insiders
sudo apt-get update
sudo apt-get install $__OPTIONS code-insiders
post 80 file" "$(grep -E '^(sudo (-|apt)|pre|post)' "$MOCK_LOG")"
    assert_eq "VERSION=\"1.0\"
SOURCE=\"apt\"
STRATEGY=\"package\"
PACKAGE=\"code-insiders\"
APT_SOURCE=\"$__SOURCE\"
APT_KEY=\"$__KEY\"
PURGE_PATH=\".config/code-insiders*\"
PURGE_PATH=\".vscode\"" "$(grep -v INSTALLED_AT "$REGISTRY/vscode.conf")"
    assert_eq 1 "$(grep -cE '^INSTALLED_AT="[0-9-]{10}T[0-9:]{8}[+-][0-9:]{5}"$' "$REGISTRY/vscode.conf")"
    assert_eq '{"CHANNEL":"code-insiders"}' "$(jq -c . "$REGISTRY/vscode.answers.json")"
    assert_file "$ROOT$__SOURCE"
    assert_eq "" "$(find "$TMPDIR" -name 'mp-*')" "work directories are deleted"
}

test_installed_modules_are_skipped_without_force() {
    __setup
    __record htop

    # Without -y, because there is nothing to confirm.
    mp_run install htop
    assert_status 0
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "every module is already installed"
    assert_mock_log $'dpkg-query -W -f=\\$\\{db:Status-Status\\}\\\\t\\$\\{Version\\}\\\\n -- htop'
    assert_no_file "$MP_STATE_DIR/mp.lock"

    mp_run install htop vscode -y
    assert_status 0
    assert_contains "$RUN_STDOUT" "htop    SKIPPED  already installed"
    assert_contains "$RUN_STDOUT" "vscode  OK       1.0"
    assert_not_contains "$(cat -- "$MOCK_LOG")" "$__OPTIONS htop"

    mp_run install htop -y --force
    assert_status 0
    assert_contains "$RUN_STDOUT" "htop  reinstall"
    assert_contains "$(cat -- "$MOCK_LOG")" "$__OPTIONS htop"
    assert_contains "$(cat -- "$REGISTRY/htop.conf")" 'VERSION="1.0"'
}

test_a_failed_module_does_not_stop_the_others() {
    __setup
    mock_reply apt-get 100 --args "* htop"
    __hook nerd-font pre-install.sh 'exit 3'

    mp_run install htop nerd-font vscode -y --set nerd-font.family=Hack

    assert_status 1
    assert_eq "ID         RESULT  DETAIL
htop       FAILED  package installation
nerd-font  FAILED  pre-install.sh
vscode     OK      1.0" "$(sed -n '/RESULT/,$p' <<< "$RUN_STDOUT")"
    assert_contains "$RUN_STDERR" "[nerd-font] pre-install.sh failed with status 3"
    assert_eq vscode.answers.json,vscode.conf "$(find "$REGISTRY" -type f -printf '%f\n' | sort | paste -sd,)"
}

test_a_failure_after_the_strategy_puts_the_repository_back() {
    __setup
    __use_repository
    __hook vscode post-install.sh 'exit 1'

    mp_run install vscode -y
    assert_status 1
    assert_contains "$RUN_STDOUT" "vscode  FAILED  post-install.sh"
    assert_no_file "$ROOT$__SOURCE"
    assert_no_file "$ROOT$__KEY"
    assert_no_file "$REGISTRY/vscode.conf"

    # The registry cannot be written either.
    rm -- "$MP_MODULES/vscode/post-install.sh"
    printf 'file\n' > "$REGISTRY"
    mp_run install vscode -y
    assert_status 1
    assert_contains "$RUN_STDOUT" "vscode  FAILED  registry"
    assert_no_file "$ROOT$__SOURCE"
}

test_a_failed_reinstall_keeps_the_old_entry_and_repository() {
    local before

    __setup
    __use_repository
    mp_run install vscode -y
    assert_status 0
    before="$(cat -- "$REGISTRY/vscode.conf" "$ROOT$__SOURCE" "$ROOT$__KEY")"

    __hook vscode post-install.sh 'exit 1'
    mock_reply gpg 0 --args "*--dearmor*" --stdout "renewed key"
    mp_run install vscode -y --force --set vscode.channel=code-insiders

    assert_status 1
    assert_eq "$before" "$(cat -- "$REGISTRY/vscode.conf" "$ROOT$__SOURCE" "$ROOT$__KEY")"
}

test_problems_before_the_confirmation_install_nothing() {
    __setup
    printf 'BOGUS=1\n' >> "$MP_MODULES/vscode/module.conf"
    mp_run install htop vscode -y
    assert_status 1
    assert_contains "$RUN_STDERR" "nothing was installed"
    assert_eq "" "$RUN_STDOUT"
    __assert_untouched "broken module.conf"

    __hook nerd-font installed.sh 'exit 7'
    mp_run install htop vscode nerd-font -y
    assert_status 1
    assert_contains "$RUN_STDERR" "BOGUS"
    assert_contains "$RUN_STDERR" "[nerd-font] installed.sh failed with status 7"
    __assert_untouched "failed detection"

    printf '{\n' > "$MP_MODULES/mysql-server/questions.json"
    mp_run install htop mysql-server -y
    assert_status 1
    __assert_untouched "broken questions.json"

    rm -- "$MP_MODULES/nerd-font/installed.sh"
    __hook nerd-font choices.sh 'exit 3'
    mp_run install htop nerd-font -y --set nerd-font.family=Hack
    assert_status 1
    __assert_untouched "choices.sh"

    printf '%s\n' '{"questions": [{"name": "MORE", "type": "confirm", "prompt": "More?", "default": false},
        {"name": "NAME", "type": "text", "prompt": "Name", "when": {"MORE": true}}]}' \
        > "$MP_MODULES/htop/questions.json"
    sed -i 's/^PACKAGE=.*/PACKAGE="{NAME}"/' "$MP_MODULES/htop/module.conf"
    mp_run install htop -y
    assert_status 1
    assert_contains "$RUN_STDERR" "[htop] module.conf: no PACKAGE is left"
    __assert_untouched "required key without a value"
}

test_a_changed_strategy_is_not_installed_over() {
    local before

    __setup
    __record htop
    sed -i 's/package/archive/' "$REGISTRY/htop.conf"
    __hook htop installed.sh 'exit 1'
    before="$(cat -- "$REGISTRY/htop.conf")"

    mp_run install htop -y

    assert_status 1
    assert_contains "$RUN_STDERR" "'mp remove htop', then 'mp install htop'"
    assert_contains "$RUN_STDERR" "nothing was installed"
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo
    assert_eq "$before" "$(cat -- "$REGISTRY/htop.conf")"
}

test_missing_answers_are_named() {
    __setup

    mp_run install htop mysql-server -y

    assert_status 2
    assert_contains "$RUN_STDERR" "[mysql-server] DATA_DIR has no answer; use --set mysql-server.DATA_DIR=<value>"
    assert_contains "$RUN_STDERR" \
        "[mysql-server] ROOT_PASSWORD has no answer; use --set-file mysql-server.ROOT_PASSWORD=<path>"
    __assert_untouched "missing answers"
}

test_usage_errors_exit_2() {
    local line
    local -a form

    __setup

    for line in "" "-y" "nope htop -y" "htop --bogus" "htop --set" "htop --set-file --force" \
        "htop --answers a --answers b" "htop -y --answers missing.json" "vscode -y --set vscode.channel=beta" \
        "vscode -y --set-file vscode.channel=x"; do
        read -ra form <<< "$line"
        mp_run install "${form[@]}"

        assert_status 2
        assert_eq "" "$RUN_STDOUT" "mp install $line"
        assert_contains "$RUN_STDERR" "[ERR ]" "mp install $line"
        __assert_untouched "mp install $line"
    done
}

test_the_confirmation_needs_a_terminal_or_yes() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=()

    __setup

    mp_run install htop
    assert_status 2
    assert_contains "$RUN_STDOUT" "htop  install"
    assert_contains "$RUN_STDERR" "cannot ask for the confirmation; use -y"
    __assert_untouched "no terminal"

    __dialog steps htop --non-interactive
    assert_status 2
    __assert_untouched "--non-interactive"
}

test_no_and_cancel_install_nothing() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("Install? [y/N] " $'\n')

    __setup

    __dialog steps htop
    assert_status 1
    assert_contains "$RUN_STDOUT" "nothing was installed"
    __assert_untouched "no"

    # shellcheck disable=SC2034 # read through a nameref
    steps=("Install? [y/N] " $'\x04')
    __dialog steps htop
    assert_status 1
    __assert_untouched "Ctrl-D"

    # shellcheck disable=SC2034 # read through a nameref
    steps=("Install? [y/N] " $'\x03')
    __dialog steps htop
    assert_status 130
    __assert_untouched "Ctrl-C"
}

test_questions_come_before_the_plan() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("[vscode] " "" "Number [1]: " $'2\n' "CHANNEL=code-insiders" "" "Install? [y/N] " $'y\n')

    __setup
    __dialog steps vscode htop

    assert_status 0
    assert_contains "$(cat -- "$MOCK_LOG")" "$__OPTIONS code-insiders"

    # A reinstall starts from the last answer (D63).
    # shellcheck disable=SC2034 # read through a nameref
    steps=("Number [2]: " $'\n' "Install? [y/N] " $'y\n')
    __dialog steps vscode --force
    assert_status 0
}

# shellcheck disable=SC2016 # expanded by the inner bash
test_the_plan_is_shown_when_stdout_is_a_file() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("htop  install  native" "" "Install? [y/N] " $'y\n')

    __setup
    run_dialog steps bash -c '"$1" install htop > out 2> err' _ "$HARNESS_REPO_DIR/mp"

    assert_status 0
    assert_contains "$(cat out)" "htop  install  native"
    assert_contains "$(cat out)" "htop  OK"
}

test_non_interactive_warns_once_about_apt() {
    __setup

    mp_run install htop vscode -y --non-interactive
    assert_status 0
    assert_eq 1 "$(grep -c 'covers only the questions of mp' <<< "$RUN_STDERR")"

    mp_run install htop vscode -y --force
    assert_not_contains "$RUN_STDERR" "covers only"
}

test_root_is_refused() {
    __setup
    mock_reply id 0 --stdout $'0\n'

    mp_run install htop -y

    assert_status 1
    assert_contains "$RUN_STDERR" "do not run mp as root"
    __assert_untouched root
}

test_a_second_run_is_refused() {
    __setup
    mkdir -p -- "$MP_STATE_DIR"
    exec {lock}<> "$MP_STATE_DIR/mp.lock"
    flock -n "$lock"

    mp_run install htop -y

    assert_status 1
    assert_contains "$RUN_STDERR" "another mp run is in progress"
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo
}

test_refused_sudo_installs_nothing() {
    __setup
    mock_reply sudo 1

    mp_run install htop vscode -y

    assert_status 1
    assert_eq $'sudo -n true\nsudo -v' "$(grep -v '^dpkg-query' "$MOCK_LOG")"
    assert_no_file "$REGISTRY"
}

# Checks Ctrl-C while packages are installed. apt-fast exits with status 1 then, instead of being ended by the signal.
# shellcheck disable=SC2016 # expanded by the script
__assert_ctrl_c_ends_the_install() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("downloading" $'\x03')

    printf '#!/usr/bin/env bash\n%s\n' 'case "$*" in
        *--no-release-info*) ;;
        indextargets*) echo "https://example.com/code|stable|main|x:1" ;;
        install*)
            echo "$*" >> "$MOCK_LOG"
            trap "exit 1" INT
            echo downloading
            sleep 5 &
            wait
            ;;
    esac' > "$SANDBOX/apt"
    chmod +x -- "$SANDBOX/apt"
    # A link, because the sudo mock runs only links.
    ln -sfn -- "$SANDBOX/apt" "$SANDBOX/bin/apt-get"

    __dialog steps vscode htop -y --set vscode.channel=code

    assert_status 130
    assert_contains "$RUN_STDOUT" "[vscode] interrupted"
    assert_not_contains "$RUN_STDOUT" "RESULT"
    assert_eq "install $__OPTIONS code" "$(grep '^install' "$MOCK_LOG")"
    assert_no_file "$ROOT$__SOURCE"
    assert_no_file "$ROOT$__KEY"
    assert_no_file "$REGISTRY"
    assert_eq "" "$(find "$TMPDIR" -name 'mp-*')" "work directories are deleted"
}

test_ctrl_c_ends_the_run_and_puts_the_repository_back() {
    __setup
    __use_repository
    __assert_ctrl_c_ends_the_install
}

# Since 1.9.14, sudo runs a command on a terminal of its own, as script does: Ctrl-C reaches the command, but not mp.
# shellcheck disable=SC2016 # expanded by the script
test_ctrl_c_behind_sudo_with_its_own_terminal() {
    __setup
    __use_repository
    mv -- "$SANDBOX/bin/sudo" "$SANDBOX/bin/plain-sudo"
    printf '#!/usr/bin/env bash\n%s\n' 'if [[ "$1" == -* || ! -t 0 ]]; then
        exit 0
    fi
    printf -v line "%q " "$@"
    SHELL=/bin/bash exec script -qefc "$line" /dev/null' > "$SANDBOX/bin/sudo"
    chmod +x -- "$SANDBOX/bin/sudo"
    __assert_ctrl_c_ends_the_install
}

# What is left of Ctrl-C when only the command behind sudo in a hook got it.
test_a_hook_that_ends_with_130_ends_the_run() {
    __setup
    __hook htop pre-install.sh 'exit 130'

    mp_run install htop vscode -y

    assert_status 130
    assert_not_contains "$RUN_STDOUT" "RESULT"
    assert_no_file "$REGISTRY"
}

# shellcheck disable=SC2016 # expanded by the hook
test_ctrl_c_ends_a_hook() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("hook runs" $'\x03')

    __setup
    __hook htop post-install.sh 'echo "hook runs"; sleep 5; echo late >> "$MOCK_LOG"'

    __dialog steps htop vscode -y --set vscode.channel=code

    assert_status 130
    assert_not_contains "$RUN_STDOUT" "RESULT"
    assert_not_contains "$(cat -- "$MOCK_LOG")" "late"
    assert_no_file "$REGISTRY"
}

test_a_module_on_hold_is_not_installed_again() {
    local before

    __setup
    __record htop
    before="$(cat -- "$REGISTRY/htop.conf")"
    mock_hold htop

    mp_run install htop vscode --force -y
    assert_status 1
    assert_contains "$RUN_STDERR" "end the hold with: mp unhold htop"
    assert_contains "$RUN_STDERR" "nothing was installed"
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo
    assert_eq "$before" "$(cat -- "$REGISTRY/htop.conf")"

    mp_run install htop -y
    assert_status 0
    assert_contains "$RUN_STDERR" "every module is already installed"
}

test_a_package_on_hold_without_mp_is_only_adopted() {
    __setup
    mock_hold htop
    mock_reply dpkg 0 --args "--compare-versions 2.0 gt 1.0"

    mock_reply apt-cache 0 --stdout $'htop:\n  Candidate: 2.0\n'
    mp_run install htop -y
    assert_status 1
    assert_contains "$RUN_STDERR" "end the hold with: sudo apt-mark unhold htop"
    __assert_untouched "newer version"

    mock_reply apt-cache 0 --stdout $'htop:\n  Candidate: 1.0\n'
    mp_run install htop -y
    assert_status 0
    assert_contains "$RUN_STDOUT" "htop  OK      1.0"
    assert_file "$REGISTRY/htop.conf"
}

# shellcheck disable=SC2016 # expanded by the hook
test_a_hold_set_during_the_confirmation() {
    __setup
    __record htop
    __hook htop pre-install.sh 'echo pre >> "$MOCK_LOG"'
    mock_hold_at_sudo htop

    mp_run install htop vscode --force -y

    assert_status 1
    assert_contains "$RUN_STDOUT" "htop    FAILED  registry"
    assert_contains "$RUN_STDOUT" "vscode  OK      1.0"
    assert_contains "$RUN_STDERR" "mp unhold htop"
    assert_not_contains "$(cat -- "$MOCK_LOG")" pre
    assert_contains "$(cat -- "$REGISTRY/htop.conf")" VERSION=0.9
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

test_notes_follow_the_summary() {
    __setup
    printf 'Log in first.\n' | tee "$MP_MODULES/htop/NOTES.txt" > "$MP_MODULES/vscode/NOTES.txt"
    __hook vscode post-install.sh 'exit 1'

    # Only those of a module that was installed.
    mp_run install htop vscode -y
    assert_status 1
    assert_contains "$RUN_STDOUT" $'post-install.sh\n\nNotes for htop:\n  Log in first.'
    assert_not_contains "$RUN_STDOUT" "Notes for vscode"

    mp_run install htop -y
    assert_status 0
    assert_not_contains "$RUN_STDOUT" "Notes for"

    mp_run install htop --force -y
    assert_contains "$RUN_STDOUT" "Notes for htop:"
}

test_a_release_with_a_deb_in_a_zip() {
    __setup
    __use_release
    sed -i 's/^ASSET=.*/ASSET="tool-{UBUNTU_CODENAME}.zip"/' "$MP_MODULES/tool/module.conf"
    mkdir -p -- "$SANDBOX/root/etc"
    printf 'UBUNTU_CODENAME=noble\n' > "$SANDBOX/root/etc/os-release"
    (cd -- "$SANDBOX" && zip -q tool.zip tool.deb)
    mock_download https://example.com/tool-noble.zip "$SANDBOX/tool.zip"
    __publish tool-noble.zip "$(sha256sum "$SANDBOX/tool.zip" | cut -d' ' -f1)"

    mp_run install tool -y

    assert_status 0
    assert_contains "$(grep '^sudo apt-get install' "$MOCK_LOG")" "/.deb/tool.deb"
    assert_contains "$(cat -- "$MP_STATE_DIR/registry/tool.conf")" 'VERSION="2.0"'

    # Found before the confirmation.
    : > "$MOCK_LOG"
    mock_missing unzip
    mp_run install tool --force -y
    assert_status 1
    assert_contains "$RUN_STDERR" "[tool] unzip is not installed"
    assert_not_contains "$(cat -- "$MOCK_LOG")" aria2c
}

test_a_release_is_downloaded_installed_and_recorded() {
    local file="$MP_CACHE_DIR/tool/2.0/tool_2.0.deb"

    __setup
    __use_release

    mp_run install tool -y

    assert_status 0
    assert_contains "$RUN_STDOUT" "tool  OK      2.0"
    assert_eq "curl
sudo -n
aria2c --no-conf
pre 2.0
sudo apt-get
post 2.0" "$(grep -E '^(curl|sudo|aria2c|pre|post)' "$MOCK_LOG" | sed 's/^curl.*/curl/' | cut -d' ' -f1-2)"
    assert_contains "$(cat -- "$MOCK_LOG")" "sudo apt-get install -y -o DPkg::Lock::Timeout=120 --allow-downgrades -- $file"
    assert_contains "$(cat -- "$MOCK_LOG")" "post 2.0 tool_2.0.deb"
    assert_eq 'VERSION="2.0"
SOURCE="github"
STRATEGY="deb"
PACKAGE="tool"' "$(grep -v INSTALLED_AT "$REGISTRY/tool.conf")"
    assert_no_file "$MP_CACHE_DIR/tool"
}

test_a_download_stays_after_a_failure() {
    __setup
    __use_release
    __hook tool post-install.sh 'exit 1'

    mp_run install tool -y
    assert_status 1
    assert_contains "$RUN_STDOUT" "tool  FAILED  post-install.sh"
    assert_file "$MP_CACHE_DIR/tool/2.0/tool_2.0.deb"
    assert_no_file "$REGISTRY/tool.conf"

    mock_reply aria2c 3
    : > "$MOCK_LOG"
    mp_run install tool htop -y
    assert_status 1
    assert_contains "$RUN_STDOUT" "tool  FAILED  download"
    assert_contains "$RUN_STDOUT" "htop  OK      1.0"
    assert_not_contains "$(cat -- "$MOCK_LOG")" "pre 2.0"
}

test_release_problems_install_nothing() {
    __setup
    __use_release

    # Every module is looked up, and a missing asset stops all of them (D101).
    cp -r -- "$MP_MODULES/tool" "$MP_MODULES/tool-two"
    __publish other.deb ""
    mp_run install tool htop tool-two -y
    assert_status 1
    assert_contains "$RUN_STDERR" "[tool] ASSET=tool_{VERSION}.deb matches no asset"
    assert_contains "$RUN_STDERR" "[tool-two] ASSET=tool_{VERSION}.deb matches no asset"
    __assert_untouched "no asset"

    # Not looked up without an answer.
    : > "$MOCK_LOG"
    sed -i 's/, "default": "tool"//' "$MP_MODULES/tool/questions.json"
    mp_run install tool -y
    assert_status 2
    assert_not_contains "$(cat -- "$MOCK_LOG")" curl
    __assert_untouched "missing answer"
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

    __dialog steps yq --force -y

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

test_a_binary_is_installed_as_the_user() {
    __setup
    __use_binary

    mp_run install yq -y --non-interactive

    assert_status 0
    assert_contains "$RUN_STDOUT" "yq  OK      2.0"
    __assert_binary new
    assert_eq "VERSION=\"2.0\"
SOURCE=\"github\"
STRATEGY=\"binary\"
INSTALL_PATH=\"$MP_INSTALL_DIR/yq\"
LINK=\"$MP_BIN_DIR/yq\"" "$(grep -v INSTALLED_AT "$REGISTRY/yq.conf")"
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo
    assert_not_contains "$RUN_STDERR" APT
    assert_no_file "$MP_CACHE_DIR/yq"
}

test_when_the_password_is_needed() {
    __setup
    __use_binary

    # Not for a package that is skipped, but for one that is installed.
    __record htop
    mp_run install yq htop -y
    assert_status 0
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo
    mp_run install yq htop --force -y --non-interactive
    assert_status 0
    assert_contains "$(cat -- "$MOCK_LOG")" "sudo -n true"
    assert_contains "$RUN_STDERR" "APT, debconf and dpkg may still ask"

    # Only for a hook that runs.
    : > "$MOCK_LOG"
    __hook yq pre-remove.sh true
    mp_run install yq --force -y
    assert_status 0
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo
    __hook yq post-install.sh true
    mp_run install yq --force -y --non-interactive
    assert_status 0
    assert_contains "$(cat -- "$MOCK_LOG")" "sudo -n true"
    assert_not_contains "$RUN_STDERR" APT
}

test_a_conflict_stops_before_the_confirmation() {
    __setup
    __use_binary
    mkdir -p -- "$MP_INSTALL_DIR/yq" "$MP_BIN_DIR"
    printf 'mine\n' > "$MP_BIN_DIR/yq"

    mp_run install yq htop -y

    assert_status 1
    assert_contains "$RUN_STDERR" "[yq] $MP_INSTALL_DIR/yq exists already"
    assert_contains "$RUN_STDERR" "[yq] $MP_BIN_DIR/yq exists already"
    assert_not_contains "$(cat -- "$MOCK_LOG")" aria2c
    assert_eq mine "$(cat -- "$MP_BIN_DIR/yq")"
    __assert_untouched "conflict"
}

# shellcheck disable=SC2016 # expanded by the hook
test_a_failed_binary_is_undone() {
    __setup
    __use_binary
    __hook yq post-install.sh '"$MP_BIN_DIR/yq" >> "$MOCK_LOG"; exit 1'

    mp_run install yq -y
    assert_status 1
    assert_contains "$RUN_STDOUT" "yq  FAILED  post-install.sh"
    assert_contains "$(cat -- "$MOCK_LOG")" new
    assert_eq "" "$(ls -A -- "$MP_INSTALL_DIR")$(ls -A -- "$MP_BIN_DIR")"
    assert_no_file "$REGISTRY/yq.conf"

    # A reinstall puts the old version back.
    __record_binary
    mp_run install yq --force -y
    assert_status 1
    __assert_binary old
    assert_contains "$(cat -- "$REGISTRY/yq.conf")" VERSION=1.0
}

test_a_registry_that_cannot_be_written_undoes_the_binary() {
    __setup
    __use_binary
    __record_binary
    mkdir -- "$REGISTRY/yq.answers.json"

    mp_run install yq --force -y

    assert_status 1
    assert_contains "$RUN_STDOUT" "yq  FAILED  registry"
    __assert_binary old
}

# A user who presses Ctrl-C twice, or timeout, which passes it on: the first one must not lose its cleanup to the next.
# More signals would find a lost cleanup sooner, but Bash before 5.3 can hang when one arrives just as it starts to wait
# for a command: its handler then sends the signal to itself forever. 1500 signals did that in about 1 of 100 runs.
# shellcheck disable=SC2016 # expanded by the hook
test_many_interrupts_do_not_skip_the_cleanup() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("installing")
    local _

    __setup
    __hook htop post-install.sh 'source "$MP_LIB/core/hook-api.sh"
mp_record_file "$HOME/hook-file"
: > "$HOME/hook-file"
(
    trap "" INT
    for (( i = 0; i < 100; i++ )); do kill -INT 0; done
) >/dev/null 2>&1 3>&- &
sleep 5'

    # Without the fix, several of these leave the file.
    for _ in {1..12}; do
        __dialog steps htop --force -y
        assert_status 130
        assert_contains "$RUN_STDOUT" "[htop] interrupted"
        assert_no_file "$HOME/hook-file"
    done
}

test_ctrl_c_before_the_registry_is_written() {
    __setup
    __use_binary
    __record_binary

    # While the new folder is renamed.
    __ctrl_c_in mv '*.yq.new */yq'

    assert_status 130
    assert_contains "$RUN_STDOUT" "[yq] interrupted"
    __assert_binary old
    assert_contains "$(cat -- "$REGISTRY/yq.conf")" VERSION=1.0
}

# Ctrl-C is ignored then, so the entry always belongs to the files (D132).
test_ctrl_c_while_the_registry_is_written() {
    __setup
    __use_binary
    __record_binary

    __ctrl_c_in mv '*/yq.conf'

    assert_status 0
    assert_not_contains "$RUN_STDOUT" interrupted
    __assert_binary new
    assert_contains "$(cat -- "$REGISTRY/yq.conf")" 'VERSION="2.0"'
}

test_ctrl_c_after_the_registry_is_written() {
    __setup
    __use_binary
    __record_binary "LINK=$MP_BIN_DIR/dropped"
    ln -s -- "$MP_INSTALL_DIR/yq/yq" "$MP_BIN_DIR/dropped"

    # While a link that the new version does not have is deleted. Nothing records it any more.
    __ctrl_c_in readlink '*/dropped'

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

    # While the old folder is put back.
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

    mp_run install yq --force -y
    assert_status 1
    assert_contains "$RUN_STDERR" "end the hold with: mp unhold yq"

    mp_run install yq -y
    assert_status 0
    assert_contains "$RUN_STDERR" "every module is already installed"

    # Not detected any more, so it would be installed.
    rm -r -- "$MP_INSTALL_DIR/yq"
    mp_run install yq -y
    assert_status 1
    assert_contains "$RUN_STDERR" "end the hold with: mp unhold yq"
    assert_contains "$(cat -- "$REGISTRY/yq.conf")" HOLD=1
    assert_not_contains "$(cat -- "$MOCK_LOG")" aria2c
}

test_a_hold_of_a_binary_during_the_confirmation() {
    __setup
    __use_binary
    __record_binary
    __hold_binary_at_sudo pre-install.sh

    mp_run install yq --force -y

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

test_an_archive_is_installed_as_the_user() {
    __setup
    __use_archive

    mp_run install app -y --non-interactive

    assert_status 0
    assert_contains "$RUN_STDOUT" "app  OK      2.0"
    assert_eq new "$("$MP_BIN_DIR/app")"
    assert_eq "VERSION=\"2.0\"
SOURCE=\"github\"
STRATEGY=\"archive\"
INSTALL_PATH=\"$MP_INSTALL_DIR/app\"
LINK=\"$MP_BIN_DIR/app\"
DESKTOP=\"$HOME/.local/share/applications/mp-app.desktop\"" "$(grep -v INSTALLED_AT "$REGISTRY/app.conf")"
    assert_contains "$(cat -- "$HOME/.local/share/applications/mp-app.desktop")" "Exec=$MP_INSTALL_DIR/app/app"
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo
    assert_no_file "$MP_CACHE_DIR/app"
}

# The hook extends the menu entry, as docs/hooks.md allows.
# shellcheck disable=SC2016 # expanded by the hook
test_a_failed_archive_is_undone() {
    __setup
    __use_archive
    __hook app post-install.sh 'echo MimeType=audio/mpeg >> "$HOME/.local/share/applications/mp-app.desktop"; exit 1'

    mp_run install app -y
    assert_status 1
    assert_contains "$RUN_STDOUT" "app  FAILED  post-install.sh"
    assert_eq "" "$(ls -A -- "$MP_INSTALL_DIR")$(ls -A -- "$MP_BIN_DIR")$(ls -A -- "$HOME/.local/share/applications")"
    assert_no_file "$REGISTRY/app.conf"

    __record_archive
    mp_run install app --force -y
    assert_status 1
    assert_eq old "$("$MP_BIN_DIR/app")"
    assert_eq old "$(cat -- "$MENU/mp-app.desktop")"
    assert_eq mine "$(cat -- "$MP_INSTALL_DIR/app/settings")"
}

test_a_reinstall_of_a_running_archive() {
    local program_pid

    __setup
    __use_archive
    __record_archive
    start_program "$MP_INSTALL_DIR/app/daemon" program_pid

    mp_run install app --force -y
    assert_status 1
    assert_contains "$RUN_STDERR" "[app] is running, so its files cannot be replaced; close it, then try again: daemon ($program_pid)"
    assert_contains "$RUN_STDERR" "nothing was installed"
    assert_not_contains "$(cat -- "$MOCK_LOG")" aria2c

    printf 'UPGRADE_WHILE_RUNNING=1\n' >> "$MP_MODULES/app/module.conf"
    mp_run install app --force -y
    assert_status 0
    assert_eq new "$("$MP_BIN_DIR/app")"
    assert_eq mine "$(cat -- "$MP_INSTALL_DIR/app/settings")"
    kill "$program_pid"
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

test_an_external_module_is_installed_as_the_user() {
    __setup
    __use_external

    mp_run install ext -y

    assert_status 0
    assert_contains "$RUN_STDOUT" "ext  OK      2.0"
    assert_eq new "$("$MP_BIN_DIR/ext")"
    assert_contains "$(cat -- "$REGISTRY/ext.conf")" 'SOURCE="external"'
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo
    assert_eq "" "$(find "$TMPDIR" -mindepth 1)" "work directories are deleted"
}

test_a_failed_resolve_sh_installs_nothing() {
    __setup
    __use_external
    __hook ext resolve.sh 'echo "no file for this system" >&2; exit 1'

    mp_run install ext htop -y

    assert_status 1
    assert_contains "$RUN_STDERR" "no file for this system"
    assert_contains "$RUN_STDERR" "[ext] resolve.sh failed with status 1"
    __assert_untouched "failed resolve.sh"
}

readonly __PIN=/etc/apt/preferences.d/app.pref

# Writes the pre-install.sh of htop, which creates a system file and the rest of the script: __use_pin <body>.
# shellcheck disable=SC2016 # expanded by the hook
__use_pin() {
    __hook htop pre-install.sh 'mp_record_file '"$__PIN"'
echo "new $MP_ACTION" > pin
sudo install -D -m 644 -- pin "$MP_SYSTEM_ROOT'"$__PIN"'"
'"$1"
}

# shellcheck disable=SC2016 # expanded by the hook
test_the_file_of_a_hook_is_recorded() {
    __setup
    __use_pin 'echo "pre $(cat "$MP_SYSTEM_ROOT'"$__PIN"'")" >> "$MOCK_LOG"'
    mp_run install htop -y
    assert_status 0
    assert_file "$ROOT$__PIN" --content "new install"
    assert_eq "FILE=\"$__PIN\"" "$(grep FILE "$REGISTRY/htop.conf")"

    # A reinstall starts without the old entry, and the hook writes its own file again.
    printf 'changed\n' > "$ROOT$__PIN"
    mp_run install htop -y --force
    assert_status 0
    assert_file "$ROOT$__PIN" --content "new install"
    assert_eq "FILE=\"$__PIN\"" "$(grep FILE "$REGISTRY/htop.conf")"

    # One that the hook does not name any more has to be found by mp remove.
    rm -- "$MP_MODULES/htop/pre-install.sh"
    mp_run install htop -y --force
    assert_status 0
    assert_eq "FILE=\"$__PIN\"" "$(grep FILE "$REGISTRY/htop.conf")"
}

test_the_file_of_a_failed_hook_is_deleted() {
    __setup
    __use_pin 'exit 1'
    mp_run install htop -y
    assert_status 1
    assert_contains "$RUN_STDOUT" "htop  FAILED  pre-install.sh"
    assert_no_file "$ROOT$__PIN"

    # Also when a later step fails.
    __use_pin ''
    __hook htop post-install.sh 'exit 1'
    mp_run install htop -y
    assert_status 1
    assert_no_file "$ROOT$__PIN"
    assert_no_file "$REGISTRY/htop.conf"

    # That of an installed module stays.
    __record htop
    printf 'FILE=%s\n' "$__PIN" >> "$REGISTRY/htop.conf"
    printf 'old\n' > "$ROOT$__PIN"
    mp_run install htop -y --force
    assert_status 1
    assert_file "$ROOT$__PIN" --content "new install"
}

test_the_file_of_a_user_is_not_touched() {
    __setup
    __use_pin ''
    mkdir -p -- "$ROOT${__PIN%/*}"
    printf 'mine\n' > "$ROOT$__PIN"

    mp_run install htop -y

    assert_status 1
    assert_contains "$RUN_STDERR" "[WARN] [htop] $__PIN exists already"
    assert_contains "$RUN_STDOUT" "htop  FAILED  pre-install.sh"
    assert_file "$ROOT$__PIN" --content mine
}

# mp gets the variables of a hook only after it, so the undo needs the note in the work folder (D151).
# shellcheck disable=SC2016 # expanded by the hook
test_ctrl_c_in_a_hook_deletes_its_file() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("hook runs" $'\x03')

    __setup
    __use_pin 'cp pin "$HOME/seen"; echo "hook runs"; sleep 5'

    __dialog steps htop -y

    assert_status 130
    assert_file "$HOME/seen"
    assert_no_file "$ROOT$__PIN"
    assert_no_file "$REGISTRY"
}

# shellcheck disable=SC2016 # expanded by the hook
test_an_archive_whose_hook_writes_the_command() {
    __setup
    __use_archive
    sed -i 's/^BIN=app/BIN=wrapper:app/; s/^DESKTOP_EXEC=.*/DESKTOP_EXEC=wrapper\nDESKTOP_TERMINAL=1/' \
        "$MP_MODULES/app/module.conf"

    # No hook could create it.
    mp_run install app -y
    assert_status 1
    assert_contains "$RUN_STDERR" "[app] the new version has no file BIN=wrapper"
    assert_contains "$RUN_STDOUT" "app  FAILED  archive installation"

    # The hook does not.
    __record_archive
    __hook app post-install.sh true
    mp_run install app -y --force
    assert_status 1
    assert_contains "$RUN_STDERR" "[app] the new version has no file DESKTOP_EXEC=wrapper"
    assert_contains "$RUN_STDOUT" "app  FAILED  installed files"
    assert_eq old "$("$MP_BIN_DIR/app")"
    assert_eq old "$(cat -- "$MENU/mp-app.desktop")"

    __hook app post-install.sh 'printf "#!/bin/sh\necho wrapped\n" > "$MP_INSTALL_DIR/app/wrapper"'
    mp_run install app -y --force
    assert_status 0
    assert_eq wrapped "$("$MP_BIN_DIR/app")"
    assert_contains "$(cat -- "$MENU/mp-app.desktop")" "Terminal=true"
}

# shellcheck disable=SC2016 # expanded by the hook
test_a_binary_with_an_extra_file() {
    __setup
    __use_binary
    printf 'ASSET_EXTRA=themes.zip\n' >> "$MP_MODULES/yq/module.conf"
    printf 'themes\n' > "$SANDBOX/themes.zip"
    mock_download https://example.com/themes.zip "$SANDBOX/themes.zip"
    mock_reply curl 0 --args "*-- https://api.github.com/repos/o/yq/releases/latest" \
        --stdout $'HTTP/2 200 \r\n\r\n''{"tag_name": "v2.0", "assets": [
            {"name": "yq_amd64", "browser_download_url": "https://example.com/yq_amd64"},
            {"name": "themes.zip", "browser_download_url": "https://example.com/themes.zip"}]}'
    __hook yq post-install.sh 'cp -- "$MP_DOWNLOAD_DIR/themes.zip" "$MP_INSTALL_DIR/yq/themes"'

    mp_run install yq -y

    assert_status 0
    __assert_binary new
    assert_file "$MP_INSTALL_DIR/yq/themes" --content themes
}

# As kafdrop, whose download is a .jar that needs a wrapper (D155).
# shellcheck disable=SC2016 # expanded by the hook
test_a_hook_replaces_the_program_with_a_wrapper() {
    __setup
    __use_binary
    __hook yq post-install.sh 'cd -- "$MP_INSTALL_DIR/yq"
mv -- yq yq.jar
printf "#!/bin/sh\necho wrapped\nexec %q\n" "$PWD/yq.jar" > yq'

    mp_run install yq -y
    assert_status 0
    __assert_binary $'wrapped\nnew'

    # A reinstall starts with a new folder, so the hook finds the download again.
    mp_run install yq -y --force
    assert_status 0
    __assert_binary $'wrapped\nnew'
    assert_eq $'yq\nyq.jar' "$(ls -A -- "$MP_INSTALL_DIR/yq")"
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

test_a_python_application_is_installed_as_the_user() {
    __setup
    __use_venv
    mock_missing aria2c

    mp_run install app -y --non-interactive

    assert_status 0
    assert_contains "$RUN_STDOUT" "app  OK      2.0"
    __assert_venv app==2.0
    assert_eq "VERSION=\"2.0\"
SOURCE=\"pypi\"
STRATEGY=\"venv\"
INSTALL_PATH=\"$MP_INSTALL_DIR/app\"
LINK=\"$MP_BIN_DIR/app\"" "$(grep -v INSTALLED_AT "$REGISTRY/app.conf")"
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo

    # The packages of an older Python are not found, so the module is not installed any more.
    mv -- "$MP_INSTALL_DIR/app/lib/python3.12" "$MP_INSTALL_DIR/app/lib/python3.10"
    mp_run install app -y
    assert_status 0
    assert_contains "$RUN_STDOUT" "app  install"
    assert_no_file "$MP_INSTALL_DIR/app/lib/python3.10"
}

test_a_missing_package_stops_before_the_confirmation() {
    __setup
    __use_venv
    printf 'REQUIRES_PACKAGE=libxcb-cursor0\n' >> "$MP_MODULES/app/module.conf"
    mock_reply dpkg-query 1 --args "* libxcb-cursor0"

    mp_run install app htop -y

    assert_status 1
    assert_contains "$RUN_STDERR" "[app] needs more packages; install them with: sudo apt-get install libxcb-cursor0"
    assert_no_file "$SANDBOX/python.log"
    __assert_untouched "missing package"
}

test_ctrl_c_while_pip_runs() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("pip runs" $'\x03')

    __setup
    __use_venv
    __record_venv
    printf 'echo "pip runs"; sleep 5\n' > "$SANDBOX/pip.hook"

    __dialog steps app --force -y

    assert_status 130
    __assert_venv old
    assert_contains "$(< "$REGISTRY/app.conf")" VERSION=1.0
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

test_a_checkout_is_installed_as_the_user() {
    __setup
    __use_git
    mock_missing aria2c

    mp_run install app -y --non-interactive

    assert_status 0
    assert_contains "$RUN_STDOUT" "app  OK      $(__commit)"
    assert_eq one "$("$MP_BIN_DIR/app")"
    assert_eq app "$(ls -A -- "$MP_INSTALL_DIR")"
    assert_eq "VERSION=\"$(__commit)\"
SOURCE=\"git\"
STRATEGY=\"git\"
INSTALL_PATH=\"$MP_INSTALL_DIR/app\"
LINK=\"$MP_BIN_DIR/app\"" "$(grep -v INSTALLED_AT "$REGISTRY/app.conf")"
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo

    mp_run install app -y
    assert_status 0
    assert_contains "$RUN_STDERR" "already installed"
}

# The hooks get the version that is installed, also when the branch moves on after the lookup.
# shellcheck disable=SC2016 # expanded by the hooks
test_a_commit_that_is_pushed_after_the_lookup() {
    local commit

    __setup
    __use_git
    commit="$(__commit)"
    __hook app pre-install.sh 'cd -- "$SANDBOX/source"; git commit -q --allow-empty -m two; git push -q origin HEAD:main'
    __hook app post-install.sh 'printf "%s %s\n" "$MP_VERSION" "$(git rev-parse HEAD)" > "$SANDBOX/versions"'
    sed -i 's|git rev-parse|git -C "$MP_INSTALL_DIR/app" rev-parse|' "$MP_MODULES/app/post-install.sh"

    mp_run install app -y

    assert_status 0
    assert_file "$SANDBOX/versions" --content "$commit $commit"
    assert_contains "$(< "$REGISTRY/app.conf")" "VERSION=\"$commit\""
    assert_not_contains "$(__commit)" "$commit"
}

test_ctrl_c_while_git_fetches() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("git fetches" $'\x03')

    __setup
    __use_git
    mp_run install app -y
    assert_status 0
    publish_program two

    # shellcheck disable=SC2016 # expanded by the script
    printf '#!/usr/bin/env bash\nreal=%q\n%s\n' "$(type -P git)" \
        'if [[ " $* " == *" fetch "* ]]; then echo "git fetches" >&2; sleep 5; fi; exec "$real" "$@"' \
        > "$SANDBOX/bin/git"
    chmod +x -- "$SANDBOX/bin/git"

    __dialog steps app --force -y

    assert_status 130
    assert_eq one "$("$MP_BIN_DIR/app")"
    assert_eq "app app" "$(ls -A -- "$MP_INSTALL_DIR") $(ls -A -- "$MP_BIN_DIR")"
}

run_tests
