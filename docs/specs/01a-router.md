# 01a: Router, Help and Test Harness

Status: Implemented. Branch: `v2/01a-router`. First part of phase 01.

## Goal

Lay the base every later spec builds on: the `mp` entrypoint, the command router, a working `mp help`, error logging
with colors, the test runner and sandbox harness, and `tools/check` as the single check entrypoint for developers and
CI. `help` is the only command. Nothing reads a module, touches the system, needs sudo or reaches the network.

Libraries and harness helpers hold only what this spec uses. Every later spec adds the functions it first needs.

## Scope

In scope:

- `mp`, `cmd/main.sh`, `cmd/help.sh`.
- `lib/core/`: `color.sh`, `log.sh` (`log_error` only).
- `tests/run.sh`, `tests/lib/harness.sh`, `tests/mocks/mock`, `tests/fixtures/runner/`, and the test files under
  Tests.
- `tools/check`, and CI switched to it.
- `AGENTS.md`: the exceptions for `mp` and for test files.

Out of scope:

| Item | Spec |
|---|---|
| `MP_CATEGORIES`, `conf.sh`, `category.sh` | 01b |
| `MP_MODULES`, `schema.sh`, `module.sh`, `resolver.sh`, contract tests | 01c |
| `mp list`, `mp info`, `table.sh`, fixture catalogs | 01d |
| `log_info`, `log_warn`, `log_success`; `paths.sh` and `MP_*_DIR` in the sandbox; mocks that reply | 02 |

## Design

### Entrypoint: `mp`

- Refuses Bash older than 4.4 with an inline top-level guard that prints an error and exits 1 (D1). The guard uses
  only syntax old Bash understands. It is checked in review; no test can run an older Bash.
- Resolves its real location with `readlink -f "${BASH_SOURCE[0]}"`, because it is called through a link in
  `~/.local/bin`.
- Exports `MP_ROOT`, `MP_CMD` (`$MP_ROOT/cmd`) and `MP_LIB` (`$MP_ROOT/lib`), always computed.
- Ends with `exec bash "$MP_CMD/main.sh" "$@"`. It defines no functions; `AGENTS.md` exempts it from the `main()`
  rule.

### Router: `cmd/main.sh`

- `__parse_args` stores the first word in `options[CMD]`, defaulting to `help` when there is none. A leading `-h` or
  `--help` selects `help` and passes the remaining words on, so `mp -h <command>` is `mp help <command>`. Any other
  leading option is a usage error (exit 2).
- The `case` lists only commands that exist: in this spec, `help`. Any other word, including a command planned for a
  later spec, logs `Unknown command: <word>` with a pointer to `mp help`, and exits 2 (D10).
- Each branch routes with a literal path, `exec bash "$MP_CMD/<command>.sh" "${args[@]}"`; a path is never built from
  user input.

### Help: `cmd/help.sh`

- Holds all help text, on stdout, plain (no color), exit 0.
- The overview: `mp`, `mp help`, `mp -h`, `mp --help`. It shows the usage line, one line per implemented command, and
  how to get a command's help. Only commands the router lists appear (D10).
- A command's help: `mp help <command>`, `mp -h <command>`, `mp <command> -h`, `mp <command> --help`. All print the
  same text. `mp help -h` and `mp help --help` are `mp help help`.
- `mp help` with an unknown command, an unknown option or more than one command is a usage error (exit 2).
- Contract for every later command script: `__parse_args` treats `-h` or `--help` wherever an option may appear, never
  as the value of another option, by running `exec bash "$MP_CMD/help.sh" <command>`. A bare `help` argument is never
  special (D46). A spec that adds a command adds its router line and its help section in the same change.

### Colors and logging: `color.sh`, `log.sh`

- `color_enabled <fd>` returns 0 when colors are on for that file descriptor: off when `NO_COLOR` is non-empty, else on
  when `FORCE_COLOR` is non-empty and not `0`, else on when the descriptor is a terminal. `NO_COLOR` wins over
  `FORCE_COLOR`. Logs ask for fd 2; tables, from 01d, ask for fd 1 (D8).
- `color_code <fd> <name>` prints the escape sequence for a name, or nothing when colors are off for the fd; an unknown
  name returns 1. `color.sh` knows only the names used so far, `red` and `reset`; later specs add the ones they use.
- `log_error <message>...` writes `[ERR ] <message>` to stderr, the words joined with spaces; only the prefix is
  colored. It never fails, so a log call cannot trip `set -e`. Messages about one module start with `[<id>]`; that is
  the caller's job.
- The other prefixes are fixed now so every log line has the same width: `[INFO]`, `[WARN]`, `[ OK ]`. Their
  functions arrive with their first caller in 02.

### Test runner: `tests/run.sh`

`tests/run.sh [file...]` (D11)

- Without arguments it runs every `tests/test_*.sh`, sorted. Arguments are test file paths; a path that does not exist
  or is not named `test_*.sh` is a usage error (exit 2) before any test runs.
- Files run one after another, never in parallel. Each runs as a job-control background job (`set -m`), so it gets its
  own process group and does not start with SIGINT ignored.
- The runner creates one temporary root per run, exported as `HARNESS_TMP`, and the results file `HARNESS_RESULTS`
  inside it. It removes the root on exit, also after an interrupt.
- On INT or TERM it kills the running file's process group, removes the root, and exits 130. A file that dies from a
  signal also stops the run with 130.
- It does not source `lib/`, so a broken library cannot break the tool that reports it.
- Output: the harness's line per test as it runs, then the totals, then the failed tests. A file that exits non-zero
  counts as a failure even when it recorded none, for example after a syntax error.
- Exit 0 when every test passed, 1 when any failed, 2 on a usage error, 130 when interrupted.

### Harness: `tests/lib/harness.sh`

Sourced by every test file, which defines `test_*` functions and ends with `run_tests`. A test file can also run on
its own, `bash tests/test_log.sh`; it then makes and removes its own temporary root. The harness does not source
`lib/`.

`run_tests` finds the `test_*` functions with `declare -F` and runs each in its own subshell with `set -e` and a fresh
sandbox. It prints `ok   <file>::<test>` or `FAIL <file>::<test>` followed by the test's output, and records each
result in `HARNESS_RESULTS` when set. A file without tests fails.

- **Status capture.** A test never runs inside `if` or `||`, because that context turns `set -e` off for the whole
  subshell. The harness runs it with `set +e` and reads `$?`.
- **Timeout.** Each test runs as its own process group and gets 10 seconds (`HARNESS_TIMEOUT` overrides it). A test
  that runs longer is killed with its whole group and reported as `FAIL <file>::<test> (timed out after 10s)`.
- **Interrupts.** On INT or TERM the harness kills the running test's group, then exits 130.

The sandbox, set up inside the test's subshell:

- `SANDBOX`, a new directory under the temporary root.
- Every `MP_*` variable unset, so nothing from the developer's shell reaches the code under test. `HARNESS_TMP` and
  `HARNESS_RESULTS` unset too, so a nested run never writes into the outer run's results.
- `HOME=$SANDBOX/home` and `TMPDIR=$SANDBOX/tmp` (both created); `XDG_CONFIG_HOME`, `XDG_STATE_HOME`,
  `XDG_CACHE_HOME`, `XDG_DATA_HOME` and `XDG_RUNTIME_DIR` unset; `NO_COLOR` and `FORCE_COLOR` unset; `LC_ALL=C`;
  stdin `/dev/null`; cwd `$SANDBOX`.
- Guard mocks: `$SANDBOX/bin` comes first on `PATH` and links `tests/mocks/mock` under every name in
  `HARNESS_MOCKS`: `sudo`, `apt-get`, `apt-cache`, `dpkg`, `dpkg-query`, `add-apt-repository`, `curl`, `aria2c`,
  `wget`, `git`, `gpg`, `pipx`, `xdg-desktop-menu`. The mock appends its name and arguments (quoted with `%q`) to
  `$MOCK_LOG` (`$SANDBOX/mock.log`), prints an error to stderr and exits 1. After each test the harness fails it when
  the log is not empty, so a stray call fails the test even when the code under test ignores the exit status.

Helpers:

| Helper | Behavior |
|---|---|
| `use_lib <path>...` | Exports `MP_ROOT`, `MP_CMD` and `MP_LIB` for the checkout under test and sources `$MP_LIB/<path>`, for example `use_lib core/log.sh` |
| `run_cmd <command> <arg>...` | Runs a command or function with stdin `/dev/null`; stdout in `RUN_STDOUT`, stderr in `RUN_STDERR`, exit status in `RUN_STATUS`; never fails itself |
| `mp_run <arg>...` | `run_cmd` on the checkout's `mp` |
| `run_tty <input> <command> <arg>...` | Runs on a pseudo-terminal through `script -qec` from util-linux, typing `input` (may be empty). Arguments are quoted with `printf %q`; `-e` passes the command's status to `RUN_STATUS`. The terminal merges the streams into `RUN_STDOUT`, with carriage returns removed; `RUN_STDERR` is empty |
| `assert_eq <expected> <actual> [message]` | Equal strings |
| `assert_status <expected>` | `RUN_STATUS` of the last run; shows the captured output on failure |
| `assert_contains <text> <needle> [message]`, `assert_not_contains <text> <needle> [message]` | Substring checks |

A failed assertion prints its file and line, the expected value and the actual value, and returns 1.

`tests/fixtures/runner/` holds small test files that pass, fail, call a guard mock, run past the timeout, or wait to be
interrupted. The runner and harness tests run them through `tests/run.sh`; discovery only looks at `tests/test_*.sh`,
so they never run on their own.

A test file looks like this:

```bash
#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

test_help_prints_overview() {
    mp_run help

    assert_status 0
    assert_contains "$RUN_STDOUT" "Usage: mp"
}

run_tests
```

### `tools/check`

Takes no arguments. Runs `tools/shellcheck-all`, then `tests/run.sh`, stopping at the first failure and returning its
status (D12). Later specs append their checks, such as `tools/gen-catalog --check` in 06. CI runs `tools/check`
instead of `tools/shellcheck-all`.

### Repository details

- `mp`, `tests/run.sh` and `tools/check` are committed executable. `cmd/*.sh` and test files run through `bash
  <file>` and need no executable bit.
- Test files carry `# shellcheck source=tests/lib/harness.sh` above the `source` line, so `tools/shellcheck-all`
  follows it.
- `AGENTS.md` gains two exceptions to the `main()` rule: the `mp` entrypoint, and test files, which end with
  `run_tests`. The harness, unlike `lib/`, owns the test process: it may set traps and shell options.

## Tests

| File | Covers |
|---|---|
| `test_harness.sh` | Sandbox variables, `MP_*` unset, `LC_ALL`, `TMPDIR`, `PATH` order; guard mock logs the call and fails the test even when its status is ignored; every assert passing and failing; `run_cmd`/`mp_run` capture; `run_tty` gives a terminal and passes the status; timeout kills a slow test (with a short `HARNESS_TIMEOUT`); file without tests fails |
| `test_runner.sh` | Exit codes 0, 1 and 2, file selection, invalid path or name, a file that exits non-zero without results, temporary root removed; interruption (runner started with `set -m`): exit 130, the test's processes gone, root removed |
| `test_router.sh` | Every overview and command-help form, `mp help -h`; unknown command (also a later one such as `install`) exit 2; unknown leading option exit 2; `mp help <unknown>`, unknown option and extra arguments exit 2; every command in the overview routes and has a help section (D10) |
| `test_log.sh` | Prefix, words joined, stderr only, nothing on stdout; colors with `NO_COLOR`, `FORCE_COLOR`, `FORCE_COLOR=0`, both set, no terminal, and a terminal through `run_tty`; unknown color name |

## Decisions

- **D1:** Bash 4.4 or newer. Before 4.4, `"${arr[@]}"` of an empty array is unbound under `set -u`. Mint 21+ and
  Ubuntu 22.04+ ship 5.x.
- **D8:** Logging and colors follow rclonex: stderr only, six-character prefixes, `NO_COLOR`/`FORCE_COLOR`.
- **D10:** The router lists only implemented commands. Help never advertises a command that does not work yet.
- **D11:** Plain-Bash harness modeled on rclonex instead of bats-core: no extra dependency, same rules as the code.
- **D12:** `tools/check` is the single developer and CI entrypoint; there is no Makefile.
- **D46:** Help is reached only through `mp help <command>` and `-h`/`--help`. A bare `help` argument is never
  special, so it can never collide with a module ID or alias (`mp info help`).

## Design changes

None.

## Open questions

None.
