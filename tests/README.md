# tests

Plain Bash tests, no framework, following the rclonex harness design.

```bash
tests/run.sh                          # every tests/test_*.sh, several at a time
tests/run.sh --jobs 1                 # one after another
tests/run.sh tests/test_router.sh     # one or more files
bash tests/test_router.sh             # one file without the runner
tools/check                           # ShellCheck, then every test (what CI runs)
```

| Path | Role |
|---|---|
| `run.sh` | Runner: exit 0 all passed, 1 any failure, 2 usage, 130 interrupted. `--jobs <n>` sets how many files run at a time: by default one per CPU, at most 6 |
| `lib/harness.sh` | Sandbox, asserts and helpers; sourced by every test file |
| `lib/contract.sh` | Contract checks over a catalog folder; `test_contract.sh` runs them on the real catalog |
| `lib/naming.awk` | Checks the names of local variables (`AGENTS.md`, "Nameref Shadowing"); `test_naming.sh` runs it |
| `mocks/mock` | One generic mock, linked as `sudo`, `apt-get`, `curl`, `aria2c`, `git`, ... ; logs every call and gives canned replies |
| `mocks/python` | Python for `STRATEGY=venv`, installed by `mock_python` |
| `fixtures/` | Test files for the runner tests, canned API responses, archives and sample catalogs |
| `test_<area>.sh` | One file per area; every `test_*` function is a test |

The output of a file is shown when it and all files before it have ended, so the order never changes. With one job or
one file it is shown at once.

## Writing a test file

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

- Every `test_*` function is a test, named after the behavior it checks. Helpers in a test file use the `__` prefix.
- Each test runs in its own subshell with `set -e`, so the first failing assert or command ends it, and nothing it
  changes leaks into the next test.
- A command expected to fail runs through `run_cmd` or `mp_run`, then `assert_status`. Never let an expected failure
  trip `set -e`.
- Test files run at the same time, so they must not share anything outside their sandbox.
- Each test gets 10 seconds (`HARNESS_TIMEOUT` overrides it); a slower test is killed and fails.

## Sandbox

Each test runs in a fresh sandbox: every `MP_*` variable unset, then `MP_CATEGORIES` and `MP_MODULES` pointing to empty
`$SANDBOX/categories` and `$SANDBOX/modules`, and every `MP_*_DIR` and `MP_SYSTEM_ROOT` (`$SANDBOX/root`) to a folder in
the sandbox that does not exist yet; `HOME` and `TMPDIR` inside `$SANDBOX`; `XDG_*`, `NO_COLOR`, `FORCE_COLOR`,
`GITHUB_TOKEN` and `GITLAB_TOKEN` unset; `LC_ALL=C`, stdin `/dev/null`, cwd `$SANDBOX`. Tests never reach the network,
the real system or the real `mp` state. `jq` and `flock` are real, so they must be installed.

## Mocks

`tests/mocks/mock` is linked first on `PATH` under every name in `HARNESS_MOCKS` (`sudo`, `apt-get`, `curl`, `aria2c`,
`git`, ...). Every call is logged to `$MOCK_LOG`.

```bash
mock_reply dpkg-query 0 --stdout $'installed\t3.3.0\n' --args "* htop"
mock_reply apt-get 0

run_cmd sudo apt-get install -y htop

assert_status 0
assert_mock_log $'sudo apt-get install -y htop\napt-get install -y htop'
```

- A call without a matching `mock_reply` fails the test, even when the code under test ignores the exit status. A call
  with a reply does not, so assert only the calls that matter.
- `sudo` runs the command it is given: another mock, or the real `install` or `rm`, directly or behind
  `env NAME=value`. It refuses any other command and any path that resolves outside `$SANDBOX`, which fails the test.
  With an option first (`sudo -v`) it needs a reply like any other mock. `sudo bash -c <program> mp <command>`, as
  `apt.sh` uses it, is checked and logged as `sudo <command>`.
- `curl` also writes `<url> <content>` to `$MOCK_HEADERS` for every `-H @<path>`, because `$MOCK_LOG` shows only the
  path.
- `dpkg --print-architecture` answers `amd64` without a `mock_reply`, because every hook gets `MP_ARCH`.

## Release lookups of modules

The contract tests run the `resolve.sh` of every module. Each needs `fixtures/resolve/<id>.conf`, with one
`<url> <file in fixtures/http>` line for each address that it reads.

## Helpers

| Helper | Purpose |
|---|---|
| `use_lib <path>...` | Export `MP_ROOT`, `MP_CMD`, `MP_LIB` and source `lib/<path>`, to test library functions directly |
| `run_cmd <command>...` | Run with stdin `/dev/null`; sets `RUN_STDOUT`, `RUN_STDERR`, `RUN_STATUS`; never fails |
| `mp_run <arg>...` | `run_cmd` on the checkout's `mp` |
| `run_tty <input> <command>...` | Run on a pseudo-terminal (`script`), typing `input`; merged output in `RUN_STDOUT` |
| `run_dialog <steps_name> <command>...` | Like `run_tty`, but types each reply only after its prompt is shown: `steps` holds pairs of a text to wait for and the keys to type. Use it for secrets, which `run_tty` would type before the echo is off |
| `assert_eq <expected> <actual> [message]` | Exact equality |
| `assert_status <n>` | Checks `RUN_STATUS` and shows the captured output on failure |
| `assert_contains`, `assert_not_contains <text> <needle> [message]` | Substring checks |
| `mock_reply <name> <status> [--stdout <text>] [--args <glob>]` | Canned reply; `--args` matches the arguments joined with spaces; the newest match wins |
| `mock_http <url> <status> [<fixture>]` | Reply of `curl` for one URL: its exit status, and a file in `fixtures/http/` with the output of `curl -i` |
| `mock_redirect <url> <target>` | Makes `http_redirect` find a target for a URL |
| `mock_download <url> <file>` | Makes `aria2c` write a copy of a file to its `-d` and `-o` |
| `mock_python <command>...` | Installs a Python into `MP_SYSTEM_ROOT` whose `venv` and `pip` create these commands; logs to `$SANDBOX/python.log`, and sources `$SANDBOX/venv.hook` or `$SANDBOX/pip.hook` first |
| `use_repository` | Puts the real `git` in place of the mock, and creates the repository `https://example.com/o/app.git`, with a clone in `$SANDBOX/source` |
| `publish_program <text>` | Pushes a commit to it, whose program `app` prints the text |
| `build_deb <package> <file>` | Builds a small package with the real `dpkg-deb` |
| `start_program <file> <pid_name>` | Starts a program that runs until the test ends it, and fills the variable with its process ID |
| `mock_hold <package>...` | Makes packages on hold for `dpkg_held`; `mock_hold_at_sudo <package>` only from the first call of `sudo` on |
| `mock_missing <name>` | Makes a command not found, also when the real system has it |
| `assert_mock_log <expected>` | Compares the logged calls, one per line and quoted as `printf %q` does, and clears the log |
| `assert_file <path> [--content <text>]`, `assert_no_file <path>` | File checks |
| `use_catalog <name>` | Point `MP_MODULES` and `MP_CATEGORIES` at `fixtures/catalogs/<name>` |

The fixture catalogs are `basic` (valid modules), `broken` (`basic` plus one invalid module), `questions` (a module for
every question type, `when` and a `choices.sh`) and `empty`.

Test layers: unit (libraries), commands (`mp` end to end, every `--porcelain`), contract (every module in
`modules/`, plus `tools/gen-catalog --check`), and optional container integration tests in CI.
