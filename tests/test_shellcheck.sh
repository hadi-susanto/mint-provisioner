#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Prints every `source "$MP_LIB/..."` of a repository whose line above is not the comment that AGENTS.md asks for:
# __wrong_comments <repo_dir>
__wrong_comments() {
    # shellcheck disable=SC2016 # an awk program
    (cd -- "$1" && find lib cmd -name '*.sh' -print0 | sort -z | xargs -0 awk '
        FNR == 1 { above = "" }
        match($0, /^ *source "\$MP_LIB\/[^"$]+"/) {
            path = $0
            sub(/^ *source "\$MP_LIB\//, "", path)
            sub(/".*/, "", path)
            wanted = "# shellcheck source=" (FILENAME ~ /^lib\// ? "/dev/null" : "lib/" path)

            if (above != wanted) {
                print FILENAME ":" FNR ": the line above must be: " wanted
            }
        }
        { above = $0; sub(/^ +/, "", above) }
    ')
}

# ShellCheck reads a library again for every path to it, so a path in a library can cost gigabytes.
test_shellcheck_reads_every_library_once() {
    run_cmd __wrong_comments "$HARNESS_REPO_DIR"

    assert_status 0
    assert_eq "" "$RUN_STDOUT"
}

# shellcheck disable=SC2016 # Bash code for the samples
test_wrong_comments_are_reported() {
    mkdir -p repo/lib/core repo/cmd
    printf '%s\n' '# shellcheck source=/dev/null' 'source "$MP_LIB/core/log.sh"' \
        '# shellcheck source=lib/core/jq.sh' 'source "$MP_LIB/core/jq.sh"' > repo/lib/core/a.sh
    printf '%s\n' '# shellcheck source=lib/core/log.sh' 'source "$MP_LIB/core/log.sh"' \
        '# shellcheck source=/dev/null' 'source "$MP_LIB/core/jq.sh"' 'source "$MP_LIB/core/a.sh"' > repo/cmd/b.sh

    run_cmd __wrong_comments repo

    assert_status 0
    assert_eq "cmd/b.sh:4: the line above must be: # shellcheck source=lib/core/jq.sh
cmd/b.sh:5: the line above must be: # shellcheck source=lib/core/a.sh
lib/core/a.sh:4: the line above must be: # shellcheck source=/dev/null" "$RUN_STDOUT"
}

run_tests
