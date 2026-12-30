#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __UPDATE=$'sudo apt-get update\napt-get update'
readonly __OPTIONS='-y -o DPkg::Lock::Timeout=120 --'
readonly __UPGRADE_OPTIONS='-y -o DPkg::Lock::Timeout=120 --only-upgrade --'

# Makes the package lists as old as `touch -d` understands: __lists_from "8 days ago".
__lists_from() {
    mkdir -p -- "$SANDBOX/root/var/lib/apt/lists/partial"
    touch -d "$1" -- "$SANDBOX/root/var/lib/apt/lists/partial"
}

test_fresh_lists_are_not_updated() {
    use_lib pkg/apt.sh
    __lists_from "6 days ago"
    # Only the folder that every update changes counts.
    touch -d "30 days ago" -- "$SANDBOX/root/var/lib/apt/lists"

    apt_update_if_needed

    assert_mock_log ""
}

test_old_lists_are_updated_once() {
    use_lib pkg/apt.sh
    mock_reply apt-get 0
    __lists_from "8 days ago"

    apt_update_if_needed
    assert_mock_log "$__UPDATE"

    apt_update_if_needed
    assert_mock_log ""
}

test_lists_that_were_never_updated_are_old() {
    use_lib pkg/apt.sh
    mock_reply apt-get 0

    apt_update_if_needed

    assert_mock_log "$__UPDATE"
}

test_every_source_change_gets_its_update() {
    use_lib pkg/apt.sh
    mock_reply apt-get 0
    __lists_from "now"

    apt_mark_stale
    apt_mark_stale
    apt_update_if_needed
    apt_update_if_needed
    assert_mock_log "$__UPDATE"

    apt_mark_stale
    apt_update_if_needed
    assert_mock_log "$__UPDATE"
}

test_failed_update_is_a_warning() {
    use_lib pkg/apt.sh
    mock_reply apt-get 100

    apt_mark_stale
    run_cmd apt_update_if_needed

    assert_status 0
    assert_contains "$RUN_STDERR" "[WARN] apt-get update failed"

    # Not tried again until the sources change.
    : > "$MOCK_LOG"
    apt_update_if_needed
    assert_mock_log ""
}

test_install_remove_and_purge() {
    use_lib pkg/apt.sh
    mock_missing apt-fast
    mock_reply apt-get 0

    apt_install vscode code code-extra
    assert_mock_log "sudo apt-get install $__OPTIONS code code-extra
apt-get install $__OPTIONS code code-extra"

    apt_remove vscode code
    assert_mock_log "sudo apt-get remove $__OPTIONS code
apt-get remove $__OPTIONS code"

    apt_remove vscode --purge code
    assert_mock_log "sudo apt-get purge $__OPTIONS code
apt-get purge $__OPTIONS code"
}

test_upgrade_never_installs() {
    use_lib pkg/apt.sh
    mock_missing apt-fast
    mock_reply apt-get 0

    apt_upgrade vscode code code-extra
    assert_mock_log "sudo apt-get install $__UPGRADE_OPTIONS code code-extra
apt-get install $__UPGRADE_OPTIONS code code-extra"

    mock_reply apt-get 100
    run_cmd apt_upgrade vscode code
    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [vscode] apt-get install failed: code"
}

test_a_file_is_installed_without_apt_fast() {
    use_lib pkg/apt.sh
    mock_reply apt-fast 0
    mock_reply apt-get 0

    apt_install_file app /cache/app.deb
    assert_mock_log "sudo apt-get install -y -o DPkg::Lock::Timeout=120 --allow-downgrades -- /cache/app.deb
apt-get install -y -o DPkg::Lock::Timeout=120 --allow-downgrades -- /cache/app.deb"
}

test_apt_fast_installs_when_the_user_has_it() {
    use_lib pkg/apt.sh
    mock_reply apt-fast 0
    mock_reply apt-get 0

    apt_install vscode code
    assert_mock_log "sudo env _APTMGR=apt-get apt-fast install $__OPTIONS code
apt-fast install $__OPTIONS code"

    apt_upgrade vscode code
    assert_mock_log "sudo env _APTMGR=apt-get apt-fast install $__UPGRADE_OPTIONS code
apt-fast install $__UPGRADE_OPTIONS code"

    apt_remove vscode code
    apt_mark_stale
    apt_update_if_needed
    assert_mock_log "sudo apt-get remove $__OPTIONS code
apt-get remove $__OPTIONS code
$__UPDATE"
}

test_failed_apt_fast_is_not_tried_again() {
    use_lib pkg/apt.sh
    mock_reply apt-fast 1

    run_cmd apt_install vscode code

    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [vscode] apt-fast install failed: code"
    assert_mock_log "sudo env _APTMGR=apt-get apt-fast install $__OPTIONS code
apt-fast install $__OPTIONS code"
}

test_nothing_runs_without_packages() {
    use_lib pkg/apt.sh

    apt_install vscode
    apt_upgrade vscode
    apt_remove vscode
    apt_remove vscode --purge

    assert_mock_log ""
}

test_unknown_option_is_refused() {
    use_lib pkg/apt.sh

    run_cmd apt_remove vscode --force code

    assert_status 2
    assert_eq "[ERR ] apt_remove: unknown option --force" "$RUN_STDERR"
}

test_failure_without_a_terminal_explains_how_to_repair() {
    use_lib pkg/apt.sh
    mock_missing apt-fast
    mock_reply apt-get 100

    run_cmd apt_install vscode code

    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [vscode] apt-get install failed: code"
    assert_contains "$RUN_STDERR" "sudo dpkg --configure -a"
}

# shellcheck disable=SC2016 # expanded by the inner bash
test_failure_on_a_terminal_needs_no_hint() {
    use_lib pkg/apt.sh
    mock_reply apt-get 100

    run_tty "" bash -c 'source "$MP_LIB/pkg/apt.sh"; apt_remove vscode code'

    assert_status 1
    assert_contains "$RUN_STDOUT" "apt-get remove failed: code"
    assert_not_contains "$RUN_STDOUT" "dpkg --configure"
}

# debconf and dpkg ask on the terminal of mp (D82).
# shellcheck disable=SC2016 # expanded by the inner bash
test_apt_can_ask_on_the_terminal() {
    use_lib pkg/apt.sh
    mock_missing apt-fast
    # shellcheck disable=SC2034 # read through a nameref
    local -a steps=("keep the file?" $'n\n')

    # A link, because the sudo mock runs only links.
    printf '#!/usr/bin/env bash\nread -r -p "keep the file? " reply\necho "got $reply"\n' > "$SANDBOX/ask"
    chmod +x -- "$SANDBOX/ask"
    ln -sfn -- "$SANDBOX/ask" "$SANDBOX/bin/apt-get"

    run_dialog steps bash -c 'source "$MP_LIB/pkg/apt.sh"; apt_install vscode code'

    assert_status 0
    assert_contains "$RUN_STDOUT" "got n"
}

test_preview_lists_only_the_other_packages() {
    use_lib pkg/apt.sh
    local -a others=(old)

    mock_reply apt-get 0 --args "-s remove -- libfoo foo" --stdout 'Reading package lists...
The following packages will be REMOVED:
  bar foo libfoo libfoo:i386
Remv bar [1.0]
Remv foo [2.0] [libfoo:amd64 ]
Remv libfoo [2.0]
Purg libfoo:i386 [2.0]
'

    apt_remove_preview foo others libfoo foo
    assert_eq "bar libfoo:i386" "${others[*]}"
    assert_mock_log "apt-get -s remove -- libfoo foo"

    mock_reply apt-get 0 --stdout $'Remv foo [2.0]\n'
    apt_remove_preview foo others foo
    assert_eq 0 "${#others[@]}"
}

test_failed_preview_is_an_error() {
    use_lib pkg/apt.sh
    # shellcheck disable=SC2034 # filled through a nameref
    local -a others

    mock_reply apt-get 100
    run_cmd apt_remove_preview foo others foo

    assert_status 1
    assert_eq "[ERR ] [foo] APT cannot remove: foo" "$RUN_STDERR"
}

test_missing_command_names_its_package() {
    use_lib pkg/apt.sh
    mock_missing gpg

    run_cmd apt_require vscode curl gpg

    assert_status 1
    assert_eq "[ERR ] [vscode] gpg is not installed; install it with: sudo apt-get install gpg" "$RUN_STDERR"
}

test_age_of_the_lists() {
    use_lib pkg/apt.sh

    run_cmd apt_lists_old
    assert_status 0

    __lists_from "8 days ago"
    run_cmd apt_lists_old
    assert_status 0

    __lists_from "6 days ago"
    run_cmd apt_lists_old
    assert_status 1
}

test_candidates_come_from_one_call() {
    local -A found=([old]=1)
    local output

    use_lib pkg/apt.sh
    printf -v output '%s\n' "htop:" "  Installed: 3.3" "  Candidate: 3.4" "  Version table:" \
        "     3.4 500" "        500 http://archive.ubuntu.com/ubuntu noble/main amd64 Packages" \
        "blocked:" "  Installed: 1" "  Candidate: (none)" "  Version table:" \
        "wine:i386:" "  Installed: (none)" "  Candidate: 9.0~repack-4build3" "  Version table:"
    mock_reply apt-cache 0 --stdout "$output"

    apt_candidates found htop unknown blocked wine:i386

    assert_mock_log "apt-cache policy -- htop unknown blocked wine:i386"
    assert_eq 2 "${#found[@]}"
    assert_eq 3.4 "${found[htop]}"
    assert_eq "9.0~repack-4build3" "${found[wine:i386]}"
}

# shellcheck disable=SC2034 # filled through a nameref
test_candidates_of_nothing_and_a_failure() {
    local -A found

    use_lib pkg/apt.sh
    apt_candidates found
    assert_mock_log ""

    mock_reply apt-cache 100
    run_cmd apt_candidates found htop
    assert_status 1
    assert_eq "[ERR ] apt-cache policy failed" "$RUN_STDERR"
}

test_hold_and_unhold() {
    use_lib pkg/apt.sh
    mock_reply apt-mark 0

    apt_hold vscode code code-extra
    apt_unhold vscode code
    apt_hold vscode
    assert_mock_log "sudo apt-mark hold -- code code-extra
apt-mark hold -- code code-extra
sudo apt-mark unhold -- code
apt-mark unhold -- code"

    mock_reply apt-mark 100
    run_cmd apt_hold vscode code
    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [vscode] apt-mark hold failed: code"
}

run_tests
