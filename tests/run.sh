#!/usr/bin/env bash
set -euo pipefail

# Test runner: tests/run.sh [file...]
#
# Runs every tests/test_*.sh (or only the given files), one after another, each as a job-control background job so it
# has its own process group and does not start with SIGINT ignored. Sources nothing from lib/ (see tests/README.md).
#
# Exit status: 0 all passed, 1 any failure, 2 usage error, 130 interrupted.

__tests_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
__tmp_root=""
__child_pid=""

# Stops the running test file (its whole process group) and removes the temporary root. Called from the INT/TERM
# trap, which then exits 130.
__stop_all() {
    trap - INT TERM

    if [[ -n "$__child_pid" ]]; then
        kill -TERM -- "-$__child_pid" 2>/dev/null || kill -TERM "$__child_pid" 2>/dev/null || true
        { wait "$__child_pid"; } 2>/dev/null || true
        __child_pid=""
    fi

    __cleanup
    printf '\nInterrupted\n' >&2
}

__cleanup() {
    if [[ -n "$__tmp_root" && -d "$__tmp_root" ]]; then
        rm -rf -- "$__tmp_root"
    fi

    __tmp_root=""
}

##
# __collect_files <files_name> [file...]
#
# Fills files with the given test files, or with every tests/test_*.sh when none is given.
#
# Returns:
#   2 when a given file does not exist or is not named test_*.sh.
#
__collect_files() {
    local -n files_ref="$1"
    shift

    local _file

    files_ref=()

    if (( $# > 0 )); then
        for _file in "$@"; do
            if [[ ! -f "$_file" || "${_file##*/}" != test_*.sh ]]; then
                printf 'Not a test file (tests/test_*.sh): %s\n' "$_file" >&2

                return 2
            fi

            files_ref+=("$_file")
        done

        return 0
    fi

    for _file in "$__tests_dir"/test_*.sh; do
        if [[ -f "$_file" ]]; then
            files_ref+=("$_file")
        fi
    done
}

##
# __count_results <results_file> <kind>
#
# Output:
#   Prints how many results of a kind (pass or fail) the file holds.
#
__count_results() {
    local results_file="$1"
    local kind="$2"
    local count=0
    local line

    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" == "$kind "* ]]; then
            count=$(( count + 1 ))
        fi
    done < "$results_file"

    printf '%s' "$count"
}

##
# __file_failures <results_file> <file_name>
#
# Output:
#   Prints how many failures the results file holds for one test file.
#
__file_failures() {
    local results_file="$1"
    local file_name="$2"
    local count=0
    local line

    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" == "fail $file_name"* ]]; then
            count=$(( count + 1 ))
        fi
    done < "$results_file"

    printf '%s' "$count"
}

main() {
    local -a files=()
    local file
    local file_name
    local status
    local passed
    local failed
    local broken_files=0
    local line

    __collect_files files "$@" || return $?

    if (( ${#files[@]} == 0 )); then
        printf 'No test files found\n' >&2

        return 2
    fi

    __tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/mp-tests.XXXXXX")"
    export HARNESS_TMP="$__tmp_root"
    export HARNESS_RESULTS="$__tmp_root/results"
    : > "$HARNESS_RESULTS"

    for file in "${files[@]}"; do
        file_name="${file##*/}"

        set -m
        bash "$file" </dev/null &
        __child_pid=$!
        set +m

        status=0
        wait "$__child_pid" || status=$?
        __child_pid=""

        if (( status > 128 )); then
            printf '%s stopped by a signal (status %s)\n' "$file_name" "$status" >&2
            __cleanup

            return 130
        fi

        if (( status == 0 )); then
            continue
        fi

        broken_files=$(( broken_files + 1 ))

        if (( $(__file_failures "$HARNESS_RESULTS" "$file_name") == 0 )); then
            printf 'FAIL %s exited with status %s without a failed test\n' "$file_name" "$status"
            printf 'fail %s (exit %s)\n' "$file_name" "$status" >> "$HARNESS_RESULTS"
        fi
    done

    passed="$(__count_results "$HARNESS_RESULTS" pass)"
    failed="$(__count_results "$HARNESS_RESULTS" fail)"

    printf '\n%s passed, %s failed\n' "$passed" "$failed"

    if (( failed > 0 )); then
        printf '\nFailed tests:\n'

        while IFS= read -r line || [[ -n "$line" ]]; do
            if [[ "$line" == "fail "* ]]; then
                printf '  %s\n' "${line#fail }"
            fi
        done < "$HARNESS_RESULTS"
    fi

    __cleanup

    if (( failed > 0 || broken_files > 0 )); then
        return 1
    fi
}

trap '__cleanup' EXIT
trap '__stop_all; exit 130' INT TERM

main "$@"
