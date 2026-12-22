# tests

Plain Bash tests, no framework, following the rclonex harness design.

```bash
tests/run.sh                          # every tests/test_*.sh
tests/run.sh tests/test_router.sh     # one or more files
bash tests/test_router.sh             # one file without the runner
tools/check                           # ShellCheck, then every test (what CI runs)
```

| Path | Role |
|---|---|
| `run.sh` | Runner: exit 0 all passed, 1 any failure, 2 usage, 130 interrupted |
| `lib/harness.sh` | Sandbox, asserts and helpers; sourced by every test file |
| `lib/contract.sh` | Contract checks over a catalog folder; `test_contract.sh` runs them on the real catalog |
| `mocks/mock` | One generic mock, linked as `sudo`, `apt-get`, `curl`, `aria2c`, `git`, ... ; logs every call |
| `fixtures/` | Test files for the runner tests, canned API responses, archives and sample catalogs |
| `test_<area>.sh` | One file per area; every `test_*` function is a test |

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
- Each test gets 10 seconds (`HARNESS_TIMEOUT` overrides it); a slower test is killed and fails.

## Sandbox

Each test runs in a fresh sandbox: every `MP_*` variable unset, then `MP_CATEGORIES` and `MP_MODULES` pointing to
empty `$SANDBOX/categories` and `$SANDBOX/modules`; `HOME` and `TMPDIR` inside `$SANDBOX`; `XDG_*`, `NO_COLOR` and
`FORCE_COLOR` unset; `LC_ALL=C`, stdin `/dev/null`, cwd `$SANDBOX`. `tests/mocks/mock` is linked first on `PATH` under
every name in `HARNESS_MOCKS` (`sudo`, `apt-get`, `curl`, `aria2c`, `git`, ...). A call to one of them is logged to
`$MOCK_LOG` and fails the test, even when the code under test ignores the exit status. Tests never reach the network,
the real system or the real `mp` state.

## Helpers

| Helper | Purpose |
|---|---|
| `use_lib <path>...` | Export `MP_ROOT`, `MP_CMD`, `MP_LIB` and source `lib/<path>`, to test library functions directly |
| `run_cmd <command>...` | Run with stdin `/dev/null`; sets `RUN_STDOUT`, `RUN_STDERR`, `RUN_STATUS`; never fails |
| `mp_run <arg>...` | `run_cmd` on the checkout's `mp` |
| `run_tty <input> <command>...` | Run on a pseudo-terminal (`script`), typing `input`; merged output in `RUN_STDOUT` |
| `assert_eq <expected> <actual> [message]` | Exact equality |
| `assert_status <n>` | Checks `RUN_STATUS` and shows the captured output on failure |
| `assert_contains`, `assert_not_contains <text> <needle> [message]` | Substring checks |
| `use_catalog <name>` | Point `MP_MODULES` and `MP_CATEGORIES` at `fixtures/catalogs/<name>` |

The fixture catalogs are `basic` (valid modules), `broken` (`basic` plus one invalid module) and `empty`.

Later phases add helpers as they need them: replying mocks, file asserts.

Test layers: unit (libraries), commands (`mp` end to end, every `--porcelain`), contract (every module in
`modules/`, plus `tools/gen-catalog --check`), and optional container integration tests in CI.
