#!/usr/bin/env bash
#
# Test harness, sourced by every test file. run_tests runs each test_* function in its own subshell and process
# group, inside a fresh sandbox (temporary HOME, every MP_* unset or inside the sandbox, mocks first on PATH), with a
# timeout, and reports ok/FAIL. See tests/README.md.
#
# Unlike lib/, the harness owns the test process: it sets the INT/TERM trap so a test file stops at once when
# interrupted, and it sources nothing from lib/, so a broken library cannot break the harness.

if [[ -n "${__MP_TEST_HARNESS_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_TEST_HARNESS_LOADED=1

HARNESS_TESTS_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
HARNESS_REPO_DIR="$(cd -- "$HARNESS_TESTS_DIR/.." && pwd -P)"
readonly HARNESS_TESTS_DIR HARNESS_REPO_DIR

# Executables replaced by tests/mocks/mock in every sandbox. Calling one without a mock_reply fails the test.
readonly -a HARNESS_MOCKS=(
    sudo apt-get apt-cache apt-mark dpkg dpkg-query add-apt-repository curl aria2c wget git gpg xdg-desktop-menu
)

# Results of the last run_cmd, mp_run or run_tty call.
RUN_STDOUT=""
RUN_STDERR=""
RUN_STATUS=0

# Sandbox of the current test, set inside the test's subshell.
SANDBOX=""

__harness_tmp=""
__harness_own_tmp=0
__harness_test_pid=""
__harness_watchdog_pid=""
__harness_reason=""

trap '__harness_stop; exit 130' INT TERM

##
# run_tests
#
# Runs every test_* function of the sourcing file, each in a subshell with `set -e`, its own process group and a fresh
# sandbox, killed after HARNESS_TIMEOUT seconds (default 10). A test also fails when it called a mock that had no
# reply, or sudo with something it refuses.
#
# Output:
#   Prints "ok   <file>::<test>" or "FAIL <file>::<test> (<reason>)" followed by the test's output.
#
# Returns:
#   1 when a test failed or the file defines no tests.
#
run_tests() {
    local -a harness_tests=()
    local harness_file="${0##*/}"
    local harness_timeout="${HARNESS_TIMEOUT:-10}"
    local harness_name
    local harness_sandbox
    local harness_failed=0

    __harness_init_tmp

    while read -r _ _ harness_name; do
        if [[ "$harness_name" == test_* ]]; then
            harness_tests+=("$harness_name")
        fi
    done < <(declare -F)

    if (( ${#harness_tests[@]} == 0 )); then
        printf 'FAIL %s: no test_* functions\n' "$harness_file"
        __harness_record fail "$harness_file: no test_* functions"

        return 1
    fi

    for harness_name in "${harness_tests[@]}"; do
        harness_sandbox="$(mktemp -d "$__harness_tmp/$harness_name.XXXXXX")"
        __harness_run_one "$harness_name" "$harness_sandbox" "$harness_timeout"

        if [[ -z "$__harness_reason" ]]; then
            printf 'ok   %s::%s\n' "$harness_file" "$harness_name"
            __harness_record pass "$harness_file::$harness_name"
            continue
        fi

        harness_failed=1
        printf 'FAIL %s::%s (%s)\n' "$harness_file" "$harness_name" "$__harness_reason"
        sed 's/^/     | /' "$harness_sandbox.out"
        __harness_record fail "$harness_file::$harness_name"
    done

    if (( harness_failed )); then
        return 1
    fi
}

##
# use_lib <path>...
#
# Exports MP_ROOT, MP_CMD and MP_LIB for the checkout under test and sources lib/<path>, so a test can call library
# functions directly.
#
# Parameters:
#   path    Library path under lib/, such as core/log.sh.
#
use_lib() {
    local lib_path

    export MP_ROOT="$HARNESS_REPO_DIR"
    export MP_CMD="$HARNESS_REPO_DIR/cmd"
    export MP_LIB="$HARNESS_REPO_DIR/lib"

    for lib_path in "$@"; do
        # shellcheck source=/dev/null
        source "$MP_LIB/$lib_path"
    done
}

##
# use_catalog <name>
#
# Points MP_MODULES and MP_CATEGORIES at the fixture catalog tests/fixtures/catalogs/<name>.
#
# Parameters:
#   name    Fixture catalog, such as basic.
#
use_catalog() {
    local catalog="$HARNESS_TESTS_DIR/fixtures/catalogs/$1"

    export MP_MODULES="$catalog/modules"
    export MP_CATEGORIES="$catalog/categories"
}

##
# mock_reply <name> <status> [--stdout <text>] [--args <glob>]
#
# Gives a mock a canned reply, also for calls made by child processes. The newest matching reply wins. A command that is
# not in HARNESS_MOCKS becomes a mock too.
#
# Parameters:
#   name        Command name.
#   status      Exit status of the call.
#   --stdout    Text to print, exactly as given; nothing by default.
#   --args      Only answer calls whose arguments, joined with spaces, match this glob; every call by default.
#
# Returns:
#   2 when an option is unknown or has no value.
#
mock_reply() {
    local reply_name="$1"
    local reply_status="$2"
    shift 2

    local reply_stdout=""
    local reply_args="*"
    local reply_dir="$MOCK_REPLIES/$reply_name"
    local -a reply_earlier=()

    while (( $# > 0 )); do
        if (( $# < 2 )); then
            __harness_fail "mock_reply: $1 needs a value"

            return 2
        fi

        case "$1" in
            --stdout) reply_stdout="$2" ;;
            --args) reply_args="$2" ;;
            *)
                __harness_fail "mock_reply: unknown option $1"

                return 2
                ;;
        esac

        shift 2
    done

    mkdir -p -- "$reply_dir"
    mapfile -t reply_earlier < <(ls -- "$reply_dir")
    printf -v reply_dir '%s/%04d' "$reply_dir" "${#reply_earlier[@]}"
    mkdir -- "$reply_dir"
    printf '%s' "$reply_status" > "$reply_dir/status"
    printf '%s' "$reply_stdout" > "$reply_dir/stdout"
    printf '%s' "$reply_args" > "$reply_dir/args"
    __harness_link_mock "$reply_name"
}

##
# mock_http <url> <status> [<fixture>]
#
# Gives curl a reply for one URL, whatever its options are.
#
# Parameters:
#   url        URL, the last argument of curl.
#   status     Exit status of curl: 22 when the server refuses the request.
#   fixture    File in tests/fixtures/http/ with the output of `curl -i`: the headers of each reply, then the body.
#
mock_http() {
    local http_fixture=""

    if [[ -n "${3:-}" ]]; then
        http_fixture="$(cat -- "$HARNESS_TESTS_DIR/fixtures/http/$3")"
    fi

    mock_reply curl "$2" --args "*-- $1" --stdout "$http_fixture"
}

##
# mock_redirect <url> <target>
#
# Makes http_redirect find a target for a URL.
#
# Parameters:
#   url       URL, the last argument of curl.
#   target    URL that it redirects to, or empty.
#
mock_redirect() {
    mock_reply curl 0 --args "*-- $1" --stdout "$2"
}

##
# mock_download <url> <file>
#
# Makes aria2c download a file.
#
# Parameters:
#   url     URL, the last argument of aria2c.
#   file    File to copy to where aria2c is told to write.
#
mock_download() {
    local download_replies="$MOCK_REPLIES/aria2c"

    mock_reply aria2c 0 --args "*-- $1"
    cp -- "$2" "$(printf '%s\n' "$download_replies"/*/ | tail -n 1)file"
}

##
# mock_python <command>...
#
# Installs a Python 3.12 into MP_SYSTEM_ROOT that builds virtual environments without the real one. The pip in them
# downloads nothing and creates these commands, which print what pip was told to install first. Every call is logged to
# $SANDBOX/python.log: the program and its arguments, then PYTHONPATH, PYTHONHOME, PIP_USER, GIT_TERMINAL_PROMPT and
# stdin. When $SANDBOX/venv.hook or $SANDBOX/pip.hook exists, that program sources it before it creates anything.
#
# Parameters:
#   command    Name of a command that the application has.
#
mock_python() {
    local python_dir="$MP_SYSTEM_ROOT/usr/bin"

    mkdir -p -- "$python_dir"
    ln -sfn -- python3.12 "$python_dir/python3"
    cp -- "$HARNESS_TESTS_DIR/mocks/python" "$python_dir/python3.12"
    printf '%s\n' "$@" > "$SANDBOX/python.commands"
}

##
# use_repository
#
# Puts the real git in place of the mock, and creates an empty repository that git finds at
# https://example.com/o/app.git. $SANDBOX/source is a clone of it, on the branch main and without a commit.
#
use_repository() {
    local repository="$SANDBOX/remote/o/app.git"

    rm -f -- "$SANDBOX/bin/git"
    hash -r
    export GIT_CONFIG_NOSYSTEM=1
    git config --global user.name test
    git config --global user.email test@example.com
    git config --global "url.$SANDBOX/remote/.insteadOf" https://example.com/

    git init --quiet --bare --initial-branch=main "$repository"
    git init --quiet --initial-branch=main "$SANDBOX/source"
    git -C "$SANDBOX/source" remote add origin "$repository"
}

##
# publish_program <text>
#
# Commits the program "app", which prints a text, in the clone of use_repository, and pushes the commit to the branch
# main. Replaces what is there when that does not precede it.
#
# Parameters:
#   text    What the program prints.
#
publish_program() {
    printf '#!/bin/sh\necho "%s"\n' "$1" > "$SANDBOX/source/app"
    chmod +x -- "$SANDBOX/source/app"
    git -C "$SANDBOX/source" add app
    git -C "$SANDBOX/source" commit --quiet -m "$1"
    git -C "$SANDBOX/source" push --quiet --force origin HEAD:main
}

##
# build_deb <package> <file>
#
# Builds a small package with the real dpkg-deb.
#
# Parameters:
#   package    Package name.
#   file       File to write.
#
build_deb() {
    local deb_dir

    deb_dir="$(mktemp -d -- "$SANDBOX/deb.XXXXXX")"
    chmod 755 -- "$deb_dir"
    mkdir -- "$deb_dir/DEBIAN"
    printf '%s\n' "Package: $1" "Version: 1" "Architecture: all" "Maintainer: x <x@example.com>" "Description: x" \
        > "$deb_dir/DEBIAN/control"
    dpkg-deb --root-owner-group -b "$deb_dir" "$2" >/dev/null
}

##
# start_program <file> <pid_name>
#
# Starts a program that runs until the test ends it, at most 60 seconds. It is a copy of bash: on newer systems sleep
# is one program with all other coreutils, which does not run under another name.
#
# Parameters:
#   file        File to write and run.
#   pid_name    Variable that gets the process ID.
#
start_program() {
    local -n harness_pid_ref="$2"

    local harness_fifo="$SANDBOX/program.fifo"

    if [[ ! -p "$harness_fifo" ]]; then
        mkfifo -- "$harness_fifo"
    fi

    cp -- "$(command -v bash)" "$1"
    # shellcheck disable=SC2016 # the started program expands it
    "$1" -c 'read -r -t 60 <> "$1"' _ "$harness_fifo" &
    harness_pid_ref=$!

    # Bash has forked, but maybe not started the program yet.
    until [[ "$(readlink "/proc/$harness_pid_ref/exe")" == "$(realpath -- "$1")" ]]; do
        sleep 0.01
    done
}

##
# mock_hold <package>...
#
# Makes dpkg_held find packages on hold. Lookups of many packages at once (dpkg_load) keep their own reply.
#
# Parameters:
#   package    Package name.
#
mock_hold() {
    local hold_package

    for hold_package in "$@"; do
        mock_reply dpkg-query 0 --args "-W -f=?{db:Status-Want}* -- $hold_package" --stdout $'hold\n'
    done
}

##
# mock_hold_at_sudo <package>
#
# Like mock_hold, but only from the first call of sudo on: somebody else puts the package on hold while the confirmation
# waits. The calls of sudo get the replies of mock_reply as before.
#
# Parameters:
#   package    Package name.
#
mock_hold_at_sudo() {
    local hold_replies="$MOCK_REPLIES/dpkg-query"

    mock_hold "$1"
    mkdir -- "$SANDBOX/sudo-mock"
    mv -- "$SANDBOX/bin/sudo" "$SANDBOX/sudo-mock/sudo"
    mv -- "$(printf '%s\n' "$hold_replies"/*/ | tail -n 1)" "$SANDBOX/sudo-mock/hold"

    # The name sorts after the numbers of mock_reply, so this reply is the newest.
    cat > "$SANDBOX/bin/sudo" <<EOF
#!/usr/bin/env bash
if [[ -d "$SANDBOX/sudo-mock/hold" ]]; then
    mv -- "$SANDBOX/sudo-mock/hold" "$hold_replies/hold"
fi
exec "$SANDBOX/sudo-mock/sudo" "\$@"
EOF
    chmod +x -- "$SANDBOX/bin/sudo"
}

##
# mock_missing <name>
#
# Makes a command not found. Removing its mock is not enough, because the system may have the real command further down
# PATH: the rest of PATH is replaced with a sandbox folder of links to every command except this one.
#
# Parameters:
#   name    Command name.
#
mock_missing() {
    local missing_name="$1"

    local missing_dir="$SANDBOX/path"
    local missing_from
    local -a missing_path=()

    if [[ ! -d "$missing_dir" ]]; then
        mkdir -- "$missing_dir"
        IFS=: read -r -a missing_path <<< "$PATH"

        for missing_from in "${missing_path[@]}"; do
            if [[ "$missing_from" != /* || "$missing_from" == "$SANDBOX/bin" || ! -d "$missing_from" ]]; then
                continue
            fi

            # ln keeps an existing link, so the first folder on PATH that has a command wins, as in a real lookup.
            find "$missing_from" -maxdepth 1 ! -type d -print0 \
                | xargs -0 -r ln -s -t "$missing_dir" -- 2>/dev/null || true
        done

        export PATH="$SANDBOX/bin:$missing_dir"
    fi

    rm -f -- "${SANDBOX:?}/bin/${missing_name:?}" "${SANDBOX:?}/path/${missing_name:?}"
    hash -r
}

##
# run_cmd <command> [arg...]
#
# Runs a command or function with stdin from /dev/null and stores its stdout, stderr and exit status in RUN_STDOUT,
# RUN_STDERR and RUN_STATUS. Never fails itself.
#
# Parameters:
#   command    Command or function to run, followed by its arguments.
#
run_cmd() {
    local run_out="$SANDBOX/.run.out"
    local run_err="$SANDBOX/.run.err"

    RUN_STATUS=0
    "$@" </dev/null >"$run_out" 2>"$run_err" || RUN_STATUS=$?
    RUN_STDOUT="$(cat -- "$run_out")"
    RUN_STDERR="$(cat -- "$run_err")"
}

##
# mp_run [arg...]
#
# Runs the checkout's mp entrypoint through run_cmd.
#
mp_run() {
    run_cmd "$HARNESS_REPO_DIR/mp" "$@"
}

##
# run_tty <input> <command> [arg...]
#
# Runs a command on a pseudo-terminal through `script`, typing input into it. The terminal merges stdout and stderr,
# so everything shown ends up in RUN_STDOUT (carriage returns removed); RUN_STDERR is empty. RUN_STATUS is the
# command's exit status. Never fails itself.
#
# Parameters:
#   input      Keystrokes to type, such as $'y\n', or empty.
#   command    Command to run, followed by its arguments.
#
run_tty() {
    local input="$1"
    shift

    local tty_command

    printf -v tty_command '%q ' "$@"

    RUN_STATUS=0
    RUN_STDERR=""
    RUN_STDOUT="$(printf '%s' "$input" | SHELL=/bin/bash script -qec "$tty_command" /dev/null 2>&1)" || RUN_STATUS=$?
    RUN_STDOUT="${RUN_STDOUT//$'\r'/}"
}

##
# run_dialog <steps_name> <command> [arg...]
#
# Runs a command on a pseudo-terminal like run_tty, with the same results, but types each reply only after its prompt
# was shown. run_tty types ahead, before a prompt can turn the echo off, so it would show a secret.
#
# Parameters:
#   steps_name    Indexed array of pairs: a text to wait for in the output since the last pair, and the keys to type.
#   command       Command to run, followed by its arguments.
#
# Returns:
#   1 when a text is not shown within 2 seconds. The command is then stopped.
#
run_dialog() {
    local dialog_steps_name="$1"
    shift

    local dialog_out="$SANDBOX/.dialog.out"
    local dialog_pid="$SANDBOX/.dialog.pid"
    local dialog_missing="$SANDBOX/.dialog.missing"
    local dialog_command
    local -a dialog_status=(0 0)

    printf -v dialog_command '%q ' "$@"
    : > "$dialog_out"
    rm -f -- "$dialog_missing" "$dialog_pid"

    # script must not be a background job: it would pass an ignored SIGINT on, and Ctrl-C would do nothing.
    __harness_type "$dialog_steps_name" | {
        printf '%s' "$BASHPID" > "$dialog_pid"
        SHELL=/bin/bash exec script -qefc "$dialog_command" /dev/null
    } > "$dialog_out" 2>&1 || dialog_status=("${PIPESTATUS[@]}")

    RUN_STATUS="${dialog_status[1]}"
    RUN_STDERR=""
    RUN_STDOUT="$(cat -- "$dialog_out")"
    RUN_STDOUT="${RUN_STDOUT//$'\r'/}"

    if [[ -e "$dialog_missing" ]]; then
        __harness_fail "text not shown" "missing: $(cat -- "$dialog_missing")" "shown:   $(printf '%q' "$RUN_STDOUT")"

        return 1
    fi
}

##
# assert_eq <expected> <actual> [message]
#
# Returns:
#   1 when the values differ; prints both to stderr.
#
assert_eq() {
    local expected="$1"
    local actual="$2"
    local message="${3:-values differ}"

    if [[ "$expected" == "$actual" ]]; then
        return 0
    fi

    __harness_fail "$message" "expected: $(printf '%q' "$expected")" "actual:   $(printf '%q' "$actual")"

    return 1
}

##
# assert_status <expected>
#
# Checks RUN_STATUS of the last run.
#
# Returns:
#   1 when the status differs; prints the captured output to stderr.
#
assert_status() {
    local expected="$1"

    if [[ "$RUN_STATUS" == "$expected" ]]; then
        return 0
    fi

    __harness_fail "exit status differs" "expected: $expected" "actual:   $RUN_STATUS" \
        "stdout: $RUN_STDOUT" "stderr: $RUN_STDERR"

    return 1
}

##
# assert_contains <text> <needle> [message]
#
# Returns:
#   1 when needle is not a substring of text.
#
assert_contains() {
    local text="$1"
    local needle="$2"
    local message="${3:-text not found}"

    if [[ "$text" == *"$needle"* ]]; then
        return 0
    fi

    __harness_fail "$message" "missing: $(printf '%q' "$needle")" "in:      $(printf '%q' "$text")"

    return 1
}

##
# assert_not_contains <text> <needle> [message]
#
# Returns:
#   1 when needle is a substring of text.
#
assert_not_contains() {
    local text="$1"
    local needle="$2"
    local message="${3:-unexpected text found}"

    if [[ "$text" != *"$needle"* ]]; then
        return 0
    fi

    __harness_fail "$message" "found: $(printf '%q' "$needle")" "in:    $(printf '%q' "$text")"

    return 1
}

##
# assert_mock_log <expected>
#
# Compares every mock call logged so far, with or without a reply, and clears the log when it matches. A call without a
# reply still fails the test.
#
# Parameters:
#   expected    One line per call: the name and its arguments, quoted as printf %q does. Empty for no calls.
#
# Returns:
#   1 when the calls differ.
#
assert_mock_log() {
    local expected="$1"

    local actual

    actual="$(cat -- "$MOCK_LOG")"

    if [[ "$expected" != "$actual" ]]; then
        __harness_fail "mock calls differ" "expected: $(printf '%q' "$expected")" "actual:   $(printf '%q' "$actual")"

        return 1
    fi

    : > "$MOCK_LOG"
}

##
# assert_file <path> [--content <text>]
#
# Checks that a regular file exists and, with --content, holds exactly this text; trailing newlines are ignored.
#
# Returns:
#   1 when it does not, 2 when an option is unknown or has no value.
#
assert_file() {
    local file_path="$1"
    shift

    local file_content

    if (( $# > 0 )) && [[ "$1" != "--content" || $# -ne 2 ]]; then
        __harness_fail "assert_file: expected --content <text>"

        return 2
    fi

    if [[ ! -f "$file_path" ]]; then
        __harness_fail "file not found" "path: $file_path"

        return 1
    fi

    if (( $# == 0 )); then
        return 0
    fi

    file_content="$(cat -- "$file_path")"

    if [[ "$file_content" != "$2" ]]; then
        __harness_fail "file content differs" "path:     $file_path" "expected: $(printf '%q' "$2")" \
            "actual:   $(printf '%q' "$file_content")"

        return 1
    fi
}

##
# assert_no_file <path>
#
# Returns:
#   1 when anything exists at the path, a broken symlink included.
#
assert_no_file() {
    local file_path="$1"

    if [[ -e "$file_path" || -L "$file_path" ]]; then
        __harness_fail "unexpected file" "path: $file_path"

        return 1
    fi
}

##
# __harness_run_one <test> <sandbox> <timeout>
#
# Runs one test as a job-control background job, so it has its own process group, and a watchdog that kills that
# group after the timeout. The test never runs inside `if` or `||`, which would turn `set -e` off within it. Its
# output goes to <sandbox>.out. Runs in the harness's own shell, never in `$(...)`, so the INT/TERM trap knows
# the running test.
#
# Sets __harness_reason to the failure reason, or empty when the test passed.
#
__harness_run_one() {
    local test_name="$1"
    local sandbox="$2"
    local timeout="$3"
    local status

    set +e
    set -m
    (
        __harness_enter_sandbox "$sandbox"
        set -e
        "$test_name"
    ) </dev/null >"$sandbox.out" 2>&1 &
    __harness_test_pid=$!
    (
        sleep "$timeout"
        : > "$sandbox.timeout"
        kill -TERM -- "-$__harness_test_pid" 2>/dev/null
        sleep 1
        kill -KILL -- "-$__harness_test_pid" 2>/dev/null
    ) </dev/null >/dev/null 2>&1 &
    __harness_watchdog_pid=$!
    set +m

    { wait "$__harness_test_pid"; } 2>/dev/null
    status=$?
    kill -TERM -- "-$__harness_watchdog_pid" 2>/dev/null
    { wait "$__harness_watchdog_pid"; } 2>/dev/null
    __harness_test_pid=""
    __harness_watchdog_pid=""
    set -e

    __harness_reason=""

    if [[ -e "$sandbox.timeout" ]]; then
        __harness_reason="timed out after ${timeout}s"

        return 0
    fi

    if [[ -s "$sandbox/mock.stray" ]]; then
        {
            printf 'unexpected mock calls:\n'
            sed 's/^/  /' "$sandbox/mock.stray"
        } >> "$sandbox.out"
        __harness_reason="called a guard mock"

        return 0
    fi

    if (( status != 0 )); then
        __harness_reason="status $status"
    fi
}

# Runs inside the test's subshell, so every change stays local to the test. After every MP_* variable is unset,
# the catalog variables point to empty sandbox folders, and every directory override and MP_SYSTEM_ROOT into the
# sandbox, so no test touches the real catalog, the user's files or the system by accident.
__harness_enter_sandbox() {
    local sandbox="$1"
    local mp_var
    local mock_name

    set +m

    for mp_var in "${!MP_@}"; do
        unset "$mp_var"
    done

    unset HARNESS_TMP HARNESS_RESULTS HARNESS_TIMEOUT
    unset XDG_CONFIG_HOME XDG_STATE_HOME XDG_CACHE_HOME XDG_DATA_HOME XDG_RUNTIME_DIR
    unset NO_COLOR FORCE_COLOR
    unset GITHUB_TOKEN GITLAB_TOKEN

    export SANDBOX="$sandbox"
    export HOME="$SANDBOX/home"
    export TMPDIR="$SANDBOX/tmp"
    export LC_ALL=C
    export MOCK_LOG="$SANDBOX/mock.log"
    export MOCK_STRAY="$SANDBOX/mock.stray"
    export MOCK_HEADERS="$SANDBOX/mock.headers"
    export MOCK_REPLIES="$SANDBOX/replies"
    export MP_CATEGORIES="$SANDBOX/categories"
    export MP_MODULES="$SANDBOX/modules"
    export MP_CONFIG_DIR="$SANDBOX/config"
    export MP_STATE_DIR="$SANDBOX/state"
    export MP_CACHE_DIR="$SANDBOX/cache"
    export MP_INSTALL_DIR="$SANDBOX/opt"
    export MP_BIN_DIR="$SANDBOX/user-bin"
    export MP_SYSTEM_ROOT="$SANDBOX/root"

    mkdir -p -- "$HOME" "$TMPDIR" "$SANDBOX/bin" "$MOCK_REPLIES" "$MP_CATEGORIES" "$MP_MODULES"
    : > "$MOCK_LOG"
    : > "$MOCK_STRAY"
    : > "$MOCK_HEADERS"

    for mock_name in "${HARNESS_MOCKS[@]}"; do
        __harness_link_mock "$mock_name"
    done

    # Every hook gets the architecture (MP_ARCH), so almost every test would need this reply. A later one wins.
    mock_reply dpkg 0 --args "--print-architecture" --stdout $'amd64\n'

    export PATH="$SANDBOX/bin:$PATH"
    cd -- "$SANDBOX"
}

__harness_link_mock() {
    ln -sfn -- "$HARNESS_TESTS_DIR/mocks/mock" "$SANDBOX/bin/$1"
    hash -r
}

# Prints the keys of each run_dialog step once its text is shown. When one is not, stops the command.
__harness_type() {
    local -n type_steps_ref="$1"

    local type_index
    local type_polls
    local type_shown
    local type_new
    local type_seen=0

    for (( type_index = 0; type_index < ${#type_steps_ref[@]}; type_index += 2 )); do
        type_polls=0

        while true; do
            type_shown="$(< "$SANDBOX/.dialog.out")"
            type_new="${type_shown:type_seen}"

            if [[ "$type_new" == *"${type_steps_ref[type_index]}"* ]]; then
                break
            fi

            if (( type_polls >= 100 )); then
                printf '%q' "${type_steps_ref[type_index]}" > "$SANDBOX/.dialog.missing"
                kill -TERM "$(< "$SANDBOX/.dialog.pid")" 2>/dev/null || true

                return 0
            fi

            type_polls=$(( type_polls + 1 ))
            sleep 0.02
        done

        type_new="${type_new#*"${type_steps_ref[type_index]}"}"
        type_seen=$(( ${#type_shown} - ${#type_new} ))
        printf '%s' "${type_steps_ref[type_index + 1]}"
    done
}

# Uses the runner's temporary root when present, otherwise creates one that is removed when the test file exits
# (running a test file directly).
__harness_init_tmp() {
    if [[ -n "${HARNESS_TMP:-}" && -d "$HARNESS_TMP" ]]; then
        __harness_tmp="$(mktemp -d "$HARNESS_TMP/${0##*/}.XXXXXX")"

        return 0
    fi

    __harness_tmp="$(mktemp -d "${TMPDIR:-/tmp}/mp-tests.XXXXXX")"
    __harness_own_tmp=1
    trap '__harness_cleanup' EXIT
}

__harness_cleanup() {
    if (( __harness_own_tmp )) && [[ -d "$__harness_tmp" ]]; then
        rm -rf -- "$__harness_tmp"
    fi
}

# Kills the running test and its watchdog, each with its whole process group. Called from the INT/TERM trap.
__harness_stop() {
    trap - INT TERM

    if [[ -n "$__harness_test_pid" ]]; then
        kill -TERM -- "-$__harness_test_pid" 2>/dev/null || true
        { wait "$__harness_test_pid"; } 2>/dev/null || true
    fi

    if [[ -n "$__harness_watchdog_pid" ]]; then
        kill -TERM -- "-$__harness_watchdog_pid" 2>/dev/null || true
        { wait "$__harness_watchdog_pid"; } 2>/dev/null || true
    fi
}

__harness_record() {
    local kind="$1"
    local name="$2"

    if [[ -n "${HARNESS_RESULTS:-}" ]]; then
        printf '%s %s\n' "$kind" "$name" >> "$HARNESS_RESULTS"
    fi
}

__harness_fail() {
    local line

    printf 'assertion failed at %s:%s: %s\n' "${BASH_SOURCE[2]##*/}" "${BASH_LINENO[1]}" "$1" >&2
    shift

    for line in "$@"; do
        printf '  %s\n' "$line" >&2
    done
}
