#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __OPTIONS='-y -o DPkg::Lock::Timeout=120 --'
readonly __SOURCE=/etc/apt/sources.list.d/mp-vscode.sources
readonly __KEY=/etc/apt/keyrings/mp-vscode.gpg

# Copies the questions catalog, whose modules are all native packages, and makes every command succeed. Every package
# counts as installed.
__setup() {
    cp -r -- "$HARNESS_TESTS_DIR/fixtures/catalogs/questions" "$SANDBOX/catalog"
    export MP_MODULES="$SANDBOX/catalog/modules"
    export MP_CATEGORIES="$SANDBOX/catalog/categories"
    ROOT="$SANDBOX/root"
    REGISTRY="$MP_STATE_DIR/registry"

    mkdir -p -- "$REGISTRY"
    mock_reply sudo 0
    mock_reply apt-get 0
    mock_reply dpkg-query 0 --stdout $'installed\t1.0\n'
}

# Records a module, with the package named after it: __record <id> [line]...
__record() {
    printf '%s\n' VERSION=1.0 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=native STRATEGY=package "PACKAGE=$1" "${@:2}" \
        > "$REGISTRY/$1.conf"
}

# Records vscode with its answer and a repository, whose files exist.
__record_vscode() {
    __record vscode "APT_SOURCE=$__SOURCE" "APT_KEY=$__KEY" "$@"
    printf '{"CHANNEL": "code"}\n' > "$REGISTRY/vscode.answers.json"
    mkdir -p -- "$ROOT${__SOURCE%/*}" "$ROOT${__KEY%/*}"
    printf 'Signed-By: %s\n' "$__KEY" > "$ROOT$__SOURCE"
    printf 'key\n' > "$ROOT$__KEY"
}

# Writes a hook with strict mode: __hook <id> <hook> <body>.
# shellcheck disable=SC2016 # expanded by the hook
__hook() {
    printf '#!/usr/bin/env bash\nset -euo pipefail\nsource "$MP_LIB/core/hook-api.sh"\n%s\n' "$3" > "$MP_MODULES/$1/$2"
}

# Prints the recorded modules, comma-separated.
__recorded() {
    find "$REGISTRY" -name '*.conf' -printf '%f\n' | sort | paste -sd,
}

# Checks that nothing ran with sudo and htop is still recorded: __assert_untouched <message>.
__assert_untouched() {
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo "$1"
    assert_file "$REGISTRY/htop.conf"
    assert_no_file "$MP_STATE_DIR/mp.lock"
    assert_eq "" "$(find "$TMPDIR" -name 'mp-*')" "work directories: $1"
}

# Runs mp remove on a pseudo-terminal: __dialog <steps_name> [arg...].
__dialog() {
    local dialog_name="$1"
    shift

    run_dialog "$dialog_name" "$HARNESS_REPO_DIR/mp" remove "$@"
}

# shellcheck disable=SC2016 # expanded by the hooks
test_the_steps_run_in_order_and_the_module_is_forgotten() {
    __setup
    __record_vscode
    mkdir -p -- "$HOME/.config/Code"
    printf 'PURGE_PATH=.config/Code\n' >> "$MP_MODULES/vscode/module.conf"
    __hook vscode pre-remove.sh \
        'echo "pre $MP_ACTION $MP_PURGE $ANSWER_CHANNEL" >> "$MOCK_LOG"; mp_set PORT 80; echo file > f'
    __hook vscode post-remove.sh 'echo "post $HOOK_PORT $(cat f)" >> "$MOCK_LOG"'

    mp_run remove code -y

    assert_status 0
    assert_eq "ID      ITEM     DETAIL
vscode  package  vscode
vscode  source   $__SOURCE
vscode  key      $__KEY
vscode  hooks    pre-remove.sh, post-remove.sh
ID      RESULT  DETAIL
vscode  OK      removed" "$RUN_STDOUT"
    assert_eq "sudo -n true
pre remove 0 code
sudo apt-get remove $__OPTIONS vscode
sudo rm -f -- $ROOT$__SOURCE
sudo rm -f -- $ROOT$__KEY
post 80 file" "$(grep -E '^(sudo|pre|post)' "$MOCK_LOG")"
    assert_eq "" "$(find "$REGISTRY" -type f)"
    assert_no_file "$ROOT$__SOURCE"
    assert_eq Code "$(ls -- "$HOME/.config")" "nothing is purged without --purge"
    assert_eq "" "$(find "$TMPDIR" -name 'mp-*')" "work directories are deleted"
}

test_purge_deletes_the_paths_after_the_packages() {
    __setup
    __record_vscode 'PURGE_PATH=.config/recorded'
    mkdir -p -- "$HOME/.config/code 1" "$HOME/.config/code 2" "$HOME/.config/recorded" "$HOME/.config/other"
    printf 'PURGE_PATH=".config/{CHANNEL}*"\nPURGE_PATH=.absent\n' >> "$MP_MODULES/vscode/module.conf"
    # shellcheck disable=SC2016 # expanded by the hook
    __hook vscode post-remove.sh 'echo "post $MP_PURGE $(ls "$HOME/.config" | paste -sd,)" >> "$MOCK_LOG"'

    mp_run remove vscode -y --purge

    assert_status 0
    assert_contains "$RUN_STDOUT" "vscode  purge    ~/.config/code 1
vscode  purge    ~/.config/code 2"
    assert_contains "$RUN_STDOUT" "post-remove.sh (may delete data outside the home folder)"
    assert_contains "$RUN_STDOUT" "vscode  OK      purged"
    assert_contains "$(cat -- "$MOCK_LOG")" "sudo apt-get purge $__OPTIONS vscode"

    # The path of the catalog wins over the recorded one (D65).
    assert_contains "$(cat -- "$MOCK_LOG")" "post 1 other,recorded"
}

test_a_question_added_after_the_install_does_not_matter() {
    __setup
    __record_vscode
    mkdir -p -- "$HOME/.config/code"
    printf 'PURGE_PATH=".config/{CHANNEL}"\n' >> "$MP_MODULES/vscode/module.conf"
    printf '{"questions": [%s, %s]}\n' \
        '{"name": "CHANNEL", "type": "choice", "prompt": "x", "choices": [{"value": "code", "label": "x"}]}' \
        '{"name": "EDITION", "type": "text", "prompt": "x"}' > "$MP_MODULES/vscode/questions.json"
    sed -i 's/^PACKAGE=.*/PACKAGE="{EDITION}"/' "$MP_MODULES/vscode/module.conf"

    mp_run remove vscode -y --purge

    assert_status 0
    assert_no_file "$HOME/.config/code"
}

test_modules_that_mp_did_not_install_are_skipped() {
    __setup
    printf 'BOGUS=1\n' >> "$MP_MODULES/nerd-font/module.conf"

    # Without -y, because there is nothing to confirm.
    mp_run remove nerd-font vscode
    assert_status 0
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "[WARN] [vscode] was not installed by mp"
    assert_mock_log ""

    __record htop
    mp_run remove vscode htop -y
    assert_status 0
    assert_eq "ID      RESULT   DETAIL
vscode  SKIPPED  not installed by mp
htop    OK       removed" "$(sed -n '/RESULT/,$p' <<< "$RUN_STDOUT")"
}

test_the_plan_lists_what_else_apt_removes() {
    __setup
    __record htop
    __record nerd-font
    __record vscode
    mock_reply apt-get 0 --args "-s remove *" --stdout $'Remv vscode [1]\nRemv extra [1]\nRemv htop [1]\nRemv nerd-font [1]\n'

    mp_run remove htop nerd-font -y

    assert_status 0
    assert_contains "$RUN_STDOUT" "-          also removed  vscode (depends on the packages above; used by vscode)
-          also removed  extra (depends on the packages above)"
}

test_a_failed_module_does_not_stop_the_others_and_can_be_finished() {
    __setup
    __record htop
    __record nerd-font
    __record_vscode
    mock_reply apt-get 100 --args "remove * htop"
    __hook nerd-font pre-remove.sh 'exit 3'

    mp_run remove htop nerd-font vscode -y
    assert_status 1
    assert_eq "ID         RESULT  DETAIL
htop       FAILED  package removal
nerd-font  FAILED  pre-remove.sh
vscode     OK      removed" "$(sed -n '/RESULT/,$p' <<< "$RUN_STDOUT")"
    assert_contains "$RUN_STDERR" "[nerd-font] pre-remove.sh failed with status 3"
    assert_eq htop.conf,nerd-font.conf "$(__recorded)"
    assert_not_contains "$(cat -- "$MOCK_LOG")" "$__OPTIONS nerd-font"

    # The packages are gone in the second run, and only the last hook had failed.
    __hook nerd-font pre-remove.sh true
    __hook nerd-font post-remove.sh 'exit 1'
    mp_run remove nerd-font -y
    assert_status 1
    assert_contains "$RUN_STDOUT" "nerd-font  FAILED  post-remove.sh"
    assert_contains "$(__recorded)" nerd-font.conf

    mock_reply dpkg-query 1
    __hook nerd-font post-remove.sh true
    mp_run remove htop nerd-font -y
    assert_status 0
    assert_contains "$RUN_STDOUT" "htop       package  htop (not installed any more)"
    assert_eq "" "$(__recorded)"
}

test_a_purge_path_that_cannot_be_deleted_fails_the_module() {
    __setup
    __record htop
    mkdir -p -- "$HOME/.config/htop/sub"
    chmod 500 -- "$HOME/.config/htop"
    printf 'PURGE_PATH=.config/htop\n' >> "$MP_MODULES/htop/module.conf"

    mp_run remove htop -y --purge
    chmod 700 -- "$HOME/.config/htop"

    assert_status 1
    assert_contains "$RUN_STDOUT" "htop  FAILED  purge paths"
    assert_eq htop.conf "$(__recorded)"
}

test_problems_before_the_confirmation_remove_nothing() {
    __setup
    __record htop
    __record vscode

    printf 'BOGUS=1\n' >> "$MP_MODULES/vscode/module.conf"
    mp_run remove htop vscode -y
    assert_status 1
    assert_contains "$RUN_STDERR" "nothing was removed"
    assert_eq "" "$RUN_STDOUT"
    __assert_untouched "broken module.conf"

    # A broken module that is no target does not matter.
    printf '{\n' > "$MP_MODULES/mysql-server/questions.json"
    __record mysql-server
    mp_run remove htop mysql-server -y
    assert_status 1
    __assert_untouched "broken questions.json"

    rm -- "$REGISTRY/mysql-server.conf"
    __record nerd-font
    printf '{\n' > "$REGISTRY/nerd-font.answers.json"
    mp_run remove htop nerd-font -y
    assert_status 1
    __assert_untouched "broken answers"

    printf 'BOGUS=1\n' >> "$REGISTRY/nerd-font.conf"
    mp_run remove htop nerd-font -y
    assert_status 1
    __assert_untouched "broken registry entry"

    mp_run remove htop -y
    assert_status 1
    assert_contains "$RUN_STDERR" "[nerd-font] its registry entry is broken, so mp cannot tell"
    __assert_untouched "broken registry entry of another module"

    rm -- "$REGISTRY/nerd-font.conf"
    mock_reply apt-get 100 --args "-s remove *"
    mp_run remove htop -y
    assert_status 1
    assert_contains "$RUN_STDERR" "APT cannot remove: htop"
    __assert_untouched "APT refuses"

    mock_reply apt-get 0
    printf 'PURGE_PATH=../outside\n' >> "$MP_MODULES/htop/module.conf"
    mp_run remove htop -y --purge
    assert_status 1
    assert_contains "$RUN_STDERR" '[htop] refusing to purge "../outside"'
    __assert_untouched "unsafe purge path"

    # A plain removal does not read the purge paths.
    mp_run remove htop -y
    assert_status 0
}

test_a_module_that_left_the_catalog() {
    __setup
    mkdir -p -- "$HOME/.config/gone" "$MP_MODULES/gone"
    __record gone PURGE_PATH=.config/gone
    # Left behind by Git, without module.conf.
    # shellcheck disable=SC2016 # expanded by the hook
    __hook gone pre-remove.sh 'echo hook >> "$MOCK_LOG"'
    # An alias of vscode, which is recorded as well.
    __record code
    __record vscode

    mp_run remove gone code -y --purge

    assert_status 0
    assert_contains "$RUN_STDOUT" "gone  hooks    not available: the module is not in the catalog any more
gone  purge    ~/.config/gone"
    assert_contains "$RUN_STDOUT" "code  package  code"
    assert_not_contains "$(cat -- "$MOCK_LOG")" hook
    assert_no_file "$HOME/.config/gone"
    assert_eq vscode.conf "$(__recorded)"
}

# The way out that mp install and mp upgrade name (D98).
test_a_module_whose_strategy_changed_is_removed() {
    __setup
    __record htop
    cp -- "$HARNESS_TESTS_DIR/fixtures/catalogs/basic/modules/apache-maven/module.conf" "$MP_MODULES/htop/module.conf"

    mp_run remove htop -y

    assert_status 0
    assert_contains "$RUN_STDOUT" "htop  OK"
    assert_no_file "$REGISTRY/htop.conf"
}

test_unsafe_recorded_path_and_unknown_strategy_are_refused() {
    __setup
    __record htop
    __record gone PURGE_PATH=/etc
    mp_run remove htop gone -y --purge
    assert_status 1
    assert_contains "$RUN_STDERR" '[gone] refusing to purge "/etc"'
    __assert_untouched "unsafe recorded path"

    sed -i 's/^STRATEGY=.*/STRATEGY=pipx/' "$REGISTRY/gone.conf"
    mp_run remove htop gone -y
    assert_status 1
    assert_contains "$RUN_STDERR" "gone.conf: unknown STRATEGY pipx"
    __assert_untouched "unknown strategy"
    assert_eq gone.conf,htop.conf "$(__recorded)"
}

test_usage_errors_exit_2() {
    local line
    local -a form

    __setup
    __record htop

    for line in "" "-y" "nope htop -y" "htop --bogus" "htop --force" "../htop -y"; do
        read -ra form <<< "$line"
        mp_run remove "${form[@]}"

        assert_status 2
        assert_eq "" "$RUN_STDOUT" "mp remove $line"
        assert_contains "$RUN_STDERR" "[ERR ]" "mp remove $line"
        __assert_untouched "mp remove $line"
    done
}

test_the_confirmation_needs_a_terminal_or_yes() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=()

    __setup
    __record htop

    mp_run remove htop
    assert_status 2
    assert_contains "$RUN_STDOUT" "htop  package  htop"
    assert_contains "$RUN_STDERR" "cannot ask for the confirmation; use -y"
    __assert_untouched "no terminal"

    __dialog steps htop --non-interactive --purge
    assert_status 2
    __assert_untouched "--non-interactive"
}

# shellcheck disable=SC2034 # steps is read through a nameref
test_only_a_yes_removes() {
    local -a steps

    __setup
    __record htop

    steps=("Remove? [y/N] " $'\n')
    __dialog steps htop
    assert_status 1
    assert_contains "$RUN_STDOUT" "nothing was removed"
    __assert_untouched "no"

    steps=("Remove? [y/N] " $'\x04')
    __dialog steps htop
    assert_status 1
    __assert_untouched "Ctrl-D"

    steps=("Remove? [y/N] " $'\x03')
    __dialog steps htop
    assert_status 130
    __assert_untouched "Ctrl-C"

    steps=("Remove? [y/N] " $'y\n')
    __dialog steps htop
    assert_status 0
    assert_eq "" "$(__recorded)"
}

# shellcheck disable=SC2034 # steps is read through a nameref
test_purge_asks_for_the_word() {
    local -a steps

    __setup
    __record htop

    steps=("Type PURGE to delete all of this: " $'y\n')
    __dialog steps htop --purge
    assert_status 1
    assert_contains "$RUN_STDOUT" "nothing was removed"
    __assert_untouched "another word"

    steps=("Type PURGE to delete all of this: " $'PURGE\n')
    __dialog steps htop --purge
    assert_status 0
    assert_eq "" "$(__recorded)"
}

# shellcheck disable=SC2016 # expanded by the inner bash
test_the_plan_is_shown_when_stdout_is_a_file() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("htop  package  htop" "" "Remove? [y/N] " $'y\n')

    __setup
    __record htop
    run_dialog steps bash -c '"$1" remove htop > out 2> err' _ "$HARNESS_REPO_DIR/mp"

    assert_status 0
    assert_contains "$(cat out)" "htop  package  htop"
    assert_contains "$(cat out)" "htop  OK"
}

test_non_interactive_warns_about_apt() {
    __setup
    __record htop

    mp_run remove htop -y --non-interactive

    assert_status 0
    assert_eq 1 "$(grep -c 'covers only the questions of mp' <<< "$RUN_STDERR")"
}

test_root_a_second_run_and_refused_sudo_remove_nothing() {
    __setup
    __record htop
    mock_reply id 0 --stdout $'0\n'
    mp_run remove htop -y
    assert_status 1
    assert_contains "$RUN_STDERR" "do not run mp as root"
    __assert_untouched root

    mock_reply id 0 --stdout $'1000\n'
    exec {lock}<> "$MP_STATE_DIR/mp.lock"
    flock -n "$lock"
    mp_run remove htop -y
    assert_status 1
    assert_contains "$RUN_STDERR" "another mp run is in progress"
    exec {lock}>&-

    mock_reply sudo 1
    mp_run remove htop -y
    assert_status 1
    assert_eq htop.conf "$(__recorded)"
}

# shellcheck disable=SC2016 # expanded by the script
test_ctrl_c_ends_the_run_and_keeps_the_module_recorded() {
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("removing packages" $'\x03')

    __setup
    __record htop
    __record vscode
    printf '#!/usr/bin/env bash\n%s\n' 'if [[ "$1" == remove ]]; then
        echo "$*" >> "$MOCK_LOG"
        trap "exit 1" INT
        echo "removing packages"
        sleep 5 &
        wait
    fi' > "$SANDBOX/apt"
    chmod +x -- "$SANDBOX/apt"
    # A link, because the sudo mock runs only links.
    ln -sfn -- "$SANDBOX/apt" "$SANDBOX/bin/apt-get"

    __dialog steps htop vscode -y

    assert_status 130
    assert_contains "$RUN_STDOUT" "[htop] interrupted; run the same command again to finish"
    assert_not_contains "$RUN_STDOUT" "RESULT"
    assert_eq "remove $__OPTIONS htop" "$(grep '^remove' "$MOCK_LOG")"
    assert_eq htop.conf,vscode.conf "$(__recorded)"
    assert_eq "" "$(find "$TMPDIR" -name 'mp-*')" "work directories are deleted"
}

test_a_hook_that_ends_with_130_ends_the_run() {
    __setup
    __record htop
    __record vscode
    __hook htop pre-remove.sh 'exit 130'

    mp_run remove htop vscode -y

    assert_status 130
    assert_not_contains "$RUN_STDOUT" "RESULT"
    assert_eq htop.conf,vscode.conf "$(__recorded)"
}

test_a_module_on_hold_is_not_removed() {
    __setup
    __record htop
    __record nerd-font
    mock_hold htop

    mp_run remove nerd-font htop -y

    assert_status 1
    assert_eq "" "$RUN_STDOUT"
    assert_contains "$RUN_STDERR" "[htop] is on hold, so it is not changed; end the hold with: mp unhold htop"
    assert_contains "$RUN_STDERR" "nothing was removed"
    __assert_untouched "on hold"
    assert_file "$REGISTRY/nerd-font.conf"
}

# shellcheck disable=SC2016 # expanded by the hook
test_a_hold_set_during_the_confirmation() {
    __setup
    __record htop
    __record nerd-font
    __hook htop pre-remove.sh 'echo hook >> "$MOCK_LOG"'
    mock_hold_at_sudo htop

    mp_run remove htop nerd-font -y

    assert_status 1
    assert_contains "$RUN_STDOUT" "htop       FAILED  registry"
    assert_contains "$RUN_STDOUT" "nerd-font  OK      removed"
    assert_not_contains "$(cat -- "$MOCK_LOG")" hook
    assert_eq htop.conf "$(__recorded)"
}

# Installs and records version 1.0 of yq: __record_binary [line]...
__record_binary() {
    mkdir -p -- "$MP_INSTALL_DIR/yq" "$MP_BIN_DIR"
    printf '#!/bin/sh\necho old\n' > "$MP_INSTALL_DIR/yq/yq"
    chmod +x -- "$MP_INSTALL_DIR/yq/yq"
    ln -s -- "$MP_INSTALL_DIR/yq/yq" "$MP_BIN_DIR/yq"
    printf '%s\n' VERSION=1.0 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=github STRATEGY=binary \
        "INSTALL_PATH=$MP_INSTALL_DIR/yq" "LINK=$MP_BIN_DIR/yq" "$@" > "$REGISTRY/yq.conf"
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

# Adds the module yq to the catalog.
__use_binary() {
    mkdir -- "$MP_MODULES/yq"
    printf '%s\n' NAME=yq DESCRIPTION=x CATEGORY=dev SOURCE=github STRATEGY=binary REPOSITORY=o/yq ASSET=yq_amd64 \
        BIN=yq > "$MP_MODULES/yq/module.conf"
}

test_a_binary_is_removed_as_the_user() {
    __setup
    __use_binary
    __record_binary
    mkdir -- "$MP_INSTALL_DIR/.yq.old"

    mp_run remove yq -y --non-interactive

    assert_status 0
    assert_eq "ID  ITEM    DETAIL
yq  link    $MP_BIN_DIR/yq
yq  folder  $MP_INSTALL_DIR/yq
ID  RESULT  DETAIL
yq  OK      removed" "$RUN_STDOUT"
    assert_eq "" "$(ls -A -- "$MP_INSTALL_DIR")$(ls -A -- "$MP_BIN_DIR")"
    assert_eq "" "$(__recorded)"
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo
    assert_not_contains "$RUN_STDERR" APT
}

test_sudo_for_a_hook_or_a_package_beside_a_binary() {
    __setup
    __use_binary
    __record_binary

    # This hook does not run now.
    __hook yq post-install.sh true
    mp_run remove yq -y
    assert_status 0
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo

    __record_binary
    __hook yq post-remove.sh true
    mp_run remove yq -y
    assert_status 0
    assert_contains "$(cat -- "$MOCK_LOG")" "sudo -n true"

    : > "$MOCK_LOG"
    rm -- "$MP_MODULES/yq/post-remove.sh"
    __record_binary
    __record htop
    mp_run remove yq htop -y
    assert_status 0
    assert_contains "$(cat -- "$MOCK_LOG")" "sudo -n true"

    # A hook that does not run, because the module left the catalog.
    : > "$MOCK_LOG"
    __hook yq post-remove.sh true
    rm -- "$MP_MODULES/yq/module.conf"
    __record_binary
    mp_run remove yq -y
    assert_status 0
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo
    assert_eq "" "$(ls -A -- "$MP_INSTALL_DIR")$(ls -A -- "$MP_BIN_DIR")"
}

test_a_damaged_install_path_removes_nothing() {
    __setup
    __use_binary
    __record_binary
    __record htop
    sed -i "s|^INSTALL_PATH=.*|INSTALL_PATH=$MP_INSTALL_DIR|" "$REGISTRY/yq.conf"

    mp_run remove yq htop -y

    assert_status 1
    assert_contains "$RUN_STDERR" "[yq] the recorded INSTALL_PATH is not a folder of this module: $MP_INSTALL_DIR"
    assert_eq old "$("$MP_BIN_DIR/yq")"
    __assert_untouched "damaged path"
}

test_a_binary_on_hold() {
    __setup
    __use_binary
    __record_binary HOLD=1

    mp_run remove yq -y
    assert_status 1
    assert_contains "$RUN_STDERR" "end the hold with: mp unhold yq"
    assert_contains "$RUN_STDERR" "nothing was removed"

    # The entry is enough for both commands (D124).
    rm -r -- "$MP_INSTALL_DIR/yq"
    mp_run unhold yq
    assert_status 0
    mp_run remove yq -y
    assert_status 0
    assert_eq "" "$(ls -A -- "$MP_BIN_DIR")"
    assert_eq "" "$(__recorded)"
}

test_a_hold_of_a_binary_during_the_confirmation() {
    __setup
    __use_binary
    __record_binary
    __hold_binary_at_sudo pre-remove.sh

    mp_run remove yq -y

    assert_status 1
    assert_contains "$RUN_STDOUT" "yq  FAILED  registry"
    assert_contains "$RUN_STDERR" "end the hold with: mp unhold yq"
    assert_not_contains "$(cat -- "$MOCK_LOG")" hook
    assert_eq old "$("$MP_BIN_DIR/yq")"
}

# Adds the module app to the catalog, an archive.
__use_archive() {
    mkdir -- "$MP_MODULES/app"
    printf '%s\n' NAME=App DESCRIPTION=x CATEGORY=dev SOURCE=github STRATEGY=archive REPOSITORY=o/app ASSET=app.tgz \
        BIN=app DESKTOP_EXEC=app KEEP_PATH=settings KEEP_PATH=gone > "$MP_MODULES/app/module.conf"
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

test_an_archive_is_removed_as_the_user() {
    __setup
    __use_archive
    __record_archive
    printf 'changed by a hook\n' >> "$MENU/mp-app.desktop"

    mp_run remove app -y

    assert_status 0
    assert_eq "ID   ITEM        DETAIL
app  link        $MP_BIN_DIR/app
app  menu entry  $MENU/mp-app.desktop
app  folder      $MP_INSTALL_DIR/app
app  your files  $MP_INSTALL_DIR/app/settings (deleted with the folder)
ID   RESULT  DETAIL
app  OK      removed" "$RUN_STDOUT"
    assert_eq "" "$(ls -A -- "$MP_INSTALL_DIR")$(ls -A -- "$MP_BIN_DIR")$(ls -A -- "$MENU")"
    assert_eq "" "$(__recorded)"
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo

    # Without the module, nobody knows which files are the user's.
    rm -r -- "$MP_MODULES/app"
    __record_archive
    mp_run remove app -y
    assert_status 0
    assert_not_contains "$RUN_STDOUT" "your files"
}

# shellcheck disable=SC2034 # steps is read through a nameref
test_a_running_program_is_removed_only_with_a_yes() {
    local program_pid
    local -a steps

    __setup
    __use_binary
    __record_binary
    __record htop
    start_program "$MP_INSTALL_DIR/yq/daemon" program_pid

    mp_run remove yq
    assert_status 2
    assert_contains "$RUN_STDERR" "use -y to remove without it"

    steps=("Programs are running. Remove anyway? [y/N] " $'n\n')
    __dialog steps yq htop
    assert_status 1
    assert_contains "$RUN_STDOUT" "yq    running  daemon ($program_pid)"
    assert_contains "$RUN_STDOUT" "nothing was removed"
    assert_eq old "$("$MP_BIN_DIR/yq")"

    steps=("Programs are running. Type PURGE to delete all of this: " $'no\n')
    __dialog steps yq --purge
    assert_status 1
    assert_eq old "$("$MP_BIN_DIR/yq")"

    # The question is the usual one for the other modules.
    steps=("Remove? [y/N] " $'n\n')
    __dialog steps htop
    assert_not_contains "$RUN_STDOUT" running

    steps=("Programs are running. Remove anyway? [y/N] " $'y\n')
    __dialog steps yq
    assert_status 0
    assert_no_file "$MP_INSTALL_DIR/yq"
    kill "$program_pid"

    __record_binary
    start_program "$MP_INSTALL_DIR/yq/daemon" program_pid
    mp_run remove yq htop -y
    assert_status 0
    assert_eq "[WARN] [yq] is running and is removed anyway" "$(grep running <<< "$RUN_STDERR")"
    assert_no_file "$MP_INSTALL_DIR/yq"
    kill "$program_pid"
}

test_the_files_of_hooks_are_removed() {
    local pin=/etc/apt/preferences.d/app.pref

    __setup
    __use_binary
    __record_binary
    mkdir -p -- "$ROOT${pin%/*}"
    printf 'FILE=%s\n' "$HOME/entry" >> "$REGISTRY/yq.conf"
    printf 'x\n' | tee "$HOME/entry" > "$ROOT$pin"

    # No password for a file in the home folder.
    mp_run remove yq -y
    assert_status 0
    assert_eq "ID  ITEM    DETAIL
yq  link    $MP_BIN_DIR/yq
yq  file    $HOME/entry
yq  folder  $MP_INSTALL_DIR/yq
ID  RESULT  DETAIL
yq  OK      removed" "$RUN_STDOUT"
    assert_no_file "$HOME/entry"
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo

    # But for a system file, also of a module that left the catalog.
    __record_binary
    printf 'FILE=%s\n' "$pin" >> "$REGISTRY/yq.conf"
    rm -r -- "$MP_MODULES/yq"
    mp_run remove yq -y --non-interactive
    assert_status 0
    assert_eq $'sudo -n true\nsudo rm -f -- '"$ROOT$pin" "$(grep ^sudo "$MOCK_LOG")"
    assert_no_file "$ROOT$pin"
    assert_not_contains "$RUN_STDERR" APT
    assert_eq "" "$(__recorded)"
}

test_a_damaged_file_path_removes_nothing() {
    __setup
    __record htop FILE=/etc/../passwd

    mp_run remove htop -y

    assert_status 1
    assert_contains "$RUN_STDERR" "[htop] not a valid path of a file: /etc/../passwd"
    __assert_untouched "damaged FILE"
}

test_a_python_application_is_removed_as_the_user() {
    __setup
    mkdir -p -- "$MP_INSTALL_DIR/app/bin" "$MP_BIN_DIR"
    ln -s -- "$MP_INSTALL_DIR/app/bin/app" "$MP_BIN_DIR/app"
    printf '%s\n' VERSION=1.0 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=pypi STRATEGY=venv \
        "INSTALL_PATH=$MP_INSTALL_DIR/app" "LINK=$MP_BIN_DIR/app" > "$REGISTRY/app.conf"

    # Neither the module nor the Python that it was built for is needed.
    mp_run remove app -y --non-interactive

    assert_status 0
    assert_contains "$RUN_STDOUT" "app  OK      removed"
    assert_eq "" "$(ls -A -- "$MP_INSTALL_DIR")$(ls -A -- "$MP_BIN_DIR")"
    assert_eq "" "$(__recorded)"
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo
}

test_a_checkout_is_removed_as_the_user() {
    __setup
    mock_missing git
    mkdir -p -- "$MP_INSTALL_DIR/app/.git" "$MP_BIN_DIR"
    printf 'mine\n' > "$MP_INSTALL_DIR/app/edited"
    ln -s -- "$MP_INSTALL_DIR/app/app" "$MP_BIN_DIR/app"
    printf '%s\n' VERSION=1.0 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=git STRATEGY=git \
        "INSTALL_PATH=$MP_INSTALL_DIR/app" "LINK=$MP_BIN_DIR/app" > "$REGISTRY/app.conf"

    mp_run remove app -y --non-interactive

    assert_status 0
    assert_contains "$RUN_STDOUT" "app  OK      removed"
    assert_eq "" "$(ls -A -- "$MP_INSTALL_DIR")$(ls -A -- "$MP_BIN_DIR")"
    assert_eq "" "$(__recorded)"
    assert_not_contains "$(cat -- "$MOCK_LOG")" sudo
}

run_tests
