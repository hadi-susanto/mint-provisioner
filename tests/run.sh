#!/usr/bin/env bash
set -euo pipefail

# Test runner: tests/run.sh [--jobs <n>] [file...]
#
# Runs every tests/test_*.sh (or only the given files), up to <n> at a time: by default one per CPU, at most 6. The
# output and the results are in the order of the files, whatever <n> is. Each file is a job-control background job, so
# it has its own process group and does not start with SIGINT ignored. Sources nothing from lib/ (see tests/README.md).
#
# Exit status: 0 all passed, 1 any failure, 2 usage error, 130 interrupted.

# More files at a time make tests run into their time limit.
readonly __MAX_JOBS=6

__tests_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
__tmp_root=""

# Running test files: the process ID of each, keyed by its index in the list of files.
declare -A __running=()

# Stops the running test files, each with its whole process group, and removes the temporary root.
__stop_all() {
    local index
    local pid

    trap - INT TERM

    for index in "${!__running[@]}"; do
        pid="${__running[$index]}"
        kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
    done

    for index in "${!__running[@]}"; do
        { wait "${__running[$index]}"; } 2>/dev/null || true
    done

    __running=()
    __cleanup
}

__cleanup() {
    if [[ -n "$__tmp_root" && -d "$__tmp_root" ]]; then
        rm -rf -- "$__tmp_root"
    fi

    __tmp_root=""
}

##
# __parse_args <options_name> <args_name> [arg...]
#
# Stores the number of files at a time in options[JOBS], and the files in args.
#
# Returns:
#   2 on an unknown option, or when --jobs is not a number from 1 to 999.
#
# shellcheck disable=SC2034 # the namerefs fill the caller's arrays
__parse_args() {
    local -n options_ref="$1"
    local -n args_ref="$2"
    shift 2

    options_ref=(
        [JOBS]="$(nproc)"
    )

    args_ref=()

    if (( options_ref[JOBS] > __MAX_JOBS )); then
        options_ref[JOBS]="$__MAX_JOBS"
    fi

    while (( $# > 0 )); do
        case "$1" in
            --jobs)
                if [[ ! "${2:-}" =~ ^[1-9][0-9]{0,2}$ ]]; then
                    printf '%s needs a number from 1 to 999\n' "$1" >&2

                    return 2
                fi

                options_ref[JOBS]="$2"
                shift
                ;;
            -*)
                printf 'Unknown option: %s\nUsage: tests/run.sh [--jobs <n>] [file...]\n' "$1" >&2

                return 2
                ;;
            *)
                args_ref+=("$1")
                ;;
        esac

        shift
    done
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
# __start_file <file> <index> <live>
#
# Starts a test file in the background and adds it to __running. Its folder <index> in the temporary root gets
# "results", "status" once it has ended, and "log" with its output, which goes to the terminal instead when live is 1.
#
__start_file() {
    local file="$1"
    local index="$2"
    local live="$3"

    local dir="$__tmp_root/$index"

    mkdir -- "$dir"
    : > "$dir/results"
    : > "$dir/log"

    set -m
    (
        # __stop_all signals the whole group. This shell has to outlive the file, which cleans up first. The file does
        # not inherit the trap.
        trap : INT TERM
        status=0

        if (( live )); then
            HARNESS_RESULTS="$dir/results" bash "$file" || status=$?
        else
            HARNESS_RESULTS="$dir/results" bash "$file" > "$dir/log" 2>&1 || status=$?
        fi

        printf '%s' "$status" > "$dir/status"
    ) </dev/null &
    __running[$index]=$!
    set +m
}

##
# __collect_ended
#
# Takes the files that have ended out of __running. One that was killed before it could write its status gets that of
# SIGKILL.
#
__collect_ended() {
    local index
    local dir

    for index in "${!__running[@]}"; do
        dir="$__tmp_root/$index"

        # The process is checked first: once it is gone, a status that is missing will not come any more.
        if kill -0 "${__running[$index]}" 2>/dev/null; then
            continue
        fi

        if [[ ! -s "$dir/status" ]]; then
            printf '137' > "$dir/status"
        fi

        unset '__running[$index]'
    done
}

##
# __finish_file <file> <index> <results_file>
#
# Prints the output of a file that has ended, and adds its results to those of all files. A file that failed without a
# failed test counts as one failure.
#
# Returns:
#   130 when the file was stopped by a signal.
#
__finish_file() {
    local file_name="${1##*/}"
    local dir="$__tmp_root/$2"
    local results_file="$3"

    local status

    status="$(< "$dir/status")"
    cat -- "$dir/log"

    if (( status > 128 )); then
        printf '%s stopped by a signal (status %s)\n' "$file_name" "$status" >&2

        return 130
    fi

    if (( status != 0 && $(__count_results "$dir/results" fail) == 0 )); then
        printf 'FAIL %s exited with status %s without a failed test\n' "$file_name" "$status"
        printf 'fail %s (exit %s)\n' "$file_name" "$status" >> "$dir/results"
    fi

    cat -- "$dir/results" >> "$results_file"
}

##
# __run_files <files_name> <jobs> <results_file>
#
# Runs the files, up to <jobs> at a time. Each one is printed as soon as it and all files before it have ended.
#
# Returns:
#   130 when a file was stopped by a signal.
#
# shellcheck disable=SC2178 # files_ref is a nameref
__run_files() {
    local -n files_ref="$1"
    local _jobs="$2"
    local _results_file="$3"

    local _count="${#files_ref[@]}"
    local _live=$(( _jobs == 1 || ${#files_ref[@]} == 1 ))
    local _started=0
    local _printed=0

    while (( _printed < _count )); do
        while (( _started < _count && ${#__running[@]} < _jobs )); do
            __start_file "${files_ref[_started]}" "$_started" "$_live"
            _started=$(( _started + 1 ))
        done

        # Ends as soon as one file does. The status of the files is in their folders. No redirection here: it would
        # also apply to the trap of a signal.
        wait -n || true
        __collect_ended

        while (( _printed < _started )) && [[ -z "${__running[$_printed]:-}" ]]; do
            __finish_file "${files_ref[_printed]}" "$_printed" "$_results_file" || return $?
            _printed=$(( _printed + 1 ))
        done
    done
}

##
# __print_summary <results_file>
#
# Prints the number of passed and failed tests, and the names of the failed ones.
#
# Returns:
#   1 when a test failed.
#
__print_summary() {
    local results_file="$1"

    local failed
    local line

    failed="$(__count_results "$results_file" fail)"
    printf '\n%s passed, %s failed\n' "$(__count_results "$results_file" pass)" "$failed"

    if (( failed == 0 )); then
        return 0
    fi

    printf '\nFailed tests:\n'

    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" == "fail "* ]]; then
            printf '  %s\n' "${line#fail }"
        fi
    done < "$results_file"

    return 1
}

main() {
    local -A options
    local -a args
    local -a files=()
    local results_file
    local status=0

    __parse_args options args "$@" || return $?
    __collect_files files "${args[@]}" || return $?

    if (( ${#files[@]} == 0 )); then
        printf 'No test files found\n' >&2

        return 2
    fi

    __tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/mp-tests.XXXXXX")"
    export HARNESS_TMP="$__tmp_root"
    results_file="$__tmp_root/results"
    : > "$results_file"

    __run_files files "${options[JOBS]}" "$results_file" || status=$?

    if (( status != 0 )); then
        __stop_all

        return "$status"
    fi

    __print_summary "$results_file"
}

trap '__cleanup' EXIT
trap '__stop_all; printf "\nInterrupted\n" >&2; exit 130' INT TERM

main "$@"
