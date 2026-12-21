# tests

Plain Bash tests, no framework, following the rclonex harness design.

| Path | Role |
|---|---|
| `run.sh` | Runner: `tests/run.sh [file...]`; exit 0 all passed, 1 any failure, 2 usage, 130 interrupted |
| `lib/harness.sh` | Sandbox, asserts and mock helpers; sourced by every test file |
| `mocks/mock` | One generic mock, linked as `sudo`, `apt-get`, `dpkg`, `curl`, `aria2c`, `git`, ... ; logs every call |
| `fixtures/` | Canned API responses, archives and sample modules |
| `test_<area>.sh` | One file per area; every `test_*` function is a test |

Each test runs in its own subshell with a fresh sandbox: temporary `HOME` with `XDG_*` unset, `MP_*_DIR` inside it,
mocks first on `PATH`, stdin `/dev/null`. Tests never reach the network, the real system or the real `mp` state.

Test layers: unit (libraries), commands (`mp` end to end, every `--porcelain`), contract (every module in
`modules/`, plus `tools/gen-catalog --check`), and optional container integration tests in CI.
