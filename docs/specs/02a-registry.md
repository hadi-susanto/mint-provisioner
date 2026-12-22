# 02a: Directories, System Paths and Registry

Status: Implemented. Branch: `v2/02a-registry`. Depends on 01.

## Goal

Lay the foundation of phase 02: where `mp` keeps its files, how it writes system files, and what it remembers about
an installed module. The harness learns to answer mocked commands instead of only refusing them. No command changes.

## Scope

In scope:

- `lib/core/`: `paths.sh`, `system.sh`, `registry.sh`.
- `log.sh`: `log_info`, `log_warn`, `log_success`; `color.sh`: the colors they use.
- `conf.sh`: only its header comment, which still mentions answers files (they are JSON now, D55).
- Harness: `MP_*_DIR` and `MP_SYSTEM_ROOT` inside the sandbox, replying mocks, a `sudo` mock, file asserts.
- `tests/README.md` for the new helpers.

Out of scope:

| Item | Spec |
|---|---|
| Questions, answers, hooks | 02b |
| Installed state, `mp list --installed`, registry data in `mp info` | 02d |
| Lock on the state directory | 02e |
| `--global` and the registry key `SCOPE` | 03 |

## Design

### Directories: `paths.sh`

One function per directory, printing the path. Each honors its override variable and is evaluated when called, never
at source time:

| Function | Override | Default |
|---|---|---|
| `mp_config_dir` | `MP_CONFIG_DIR` | `${XDG_CONFIG_HOME:-$HOME/.config}/mint-provisioner` |
| `mp_state_dir` | `MP_STATE_DIR` | `${XDG_STATE_HOME:-$HOME/.local/state}/mint-provisioner` |
| `mp_cache_dir` | `MP_CACHE_DIR` | `${XDG_CACHE_HOME:-$HOME/.cache}/mint-provisioner` |
| `mp_install_dir` | `MP_INSTALL_DIR` | `$HOME/.local/opt` |
| `mp_bin_dir` | `MP_BIN_DIR` | `$HOME/.local/bin` |

An empty override counts as unset. Each returns 1 with an error when it needs `HOME` and `HOME` is unset, or when the
result is not absolute. None of them creates the directory.

### System files: `system.sh`

Every path under `/etc`, `/usr`, `/opt` or `/var` that `mp` reads or writes itself goes through this library (D13).

| Function | Behavior |
|---|---|
| `mp_system_path <path>` | Prints the path prefixed with `MP_SYSTEM_ROOT` (empty for users) |
| `system_write <source> <path>` | `sudo install -D -m 644 <source> <prefixed path>` |
| `system_remove <path>` | `sudo rm -f -- <prefixed path>` |

Callers pass and record real paths (`/etc/apt/...`); only these functions add the prefix. A path that is not absolute
is an error.

### Registry: `registry.sh`

Two files per installed module, in `$(mp_state_dir)/registry/`:

| File | Content |
|---|---|
| `<id>.conf` | What was installed, in the `module.conf` format, read with `conf_read`. Its presence means the module is recorded. |
| `<id>.answers.json` | The non-secret answers, as one JSON object of `NAME: "text"` pairs (D55). Absent when there are none. |

```ini
# registry/vscode.conf
VERSION="1.107.0-1765000000"
INSTALLED_AT="2026-12-22T10:15:00+07:00"
SOURCE="apt"
STRATEGY="package"
PACKAGE="code"
APT_SOURCE="/etc/apt/sources.list.d/mp-vscode.sources"
APT_KEY="/etc/apt/keyrings/mp-vscode.gpg"
```

```json
{ "CHANNEL": "code" }
```

Keys in this phase: `VERSION`, `INSTALLED_AT` (ISO 8601), `SOURCE`, `STRATEGY`, `APT_SOURCE`, `APT_KEY`, and the
repeatable `PACKAGE`, `PPA` and `PURGE_PATH`. Later phases add the keys of what their strategies create.

- `APT_SOURCE` and `APT_KEY` do not repeat: a module has one repository, and its two files are named after the ID (D20).
- `PPA` repeats because a reinstall may add a different one after a catalog change; both are then removed later.
- `PURGE_PATH` is the only list that is not something `mp` created: it is a copy from `module.conf`, for
  `mp remove --purge` of a module that left the catalog (D65).

| Function | Behavior |
|---|---|
| `registry_exists <id>` | 0 when `<id>.conf` exists |
| `registry_ids <result_name>` | IDs with a `.conf` file, in byte order; any other file name is ignored |
| `registry_load <id> <values_name>` | Fills the values; repeatable keys are newline-joined, as `conf_read` returns them |
| `registry_answers <id> <answers_name>` | Fills the answers, keyed by question name. No file means no answers and no `jq` call. |
| `registry_write <id> <values_name> <answers_name>` | Replaces both files |
| `registry_delete <id>` | Deletes both files |

- Every function that takes an ID checks its format (D5) first, because `mp remove` looks up arguments that are not in
  the catalog: `../../x` never becomes a path. For `registry_exists` such an ID is not recorded; for the others it is an
  error.
- `SOURCE`, `STRATEGY` and `INSTALLED_AT` are required, on reading and writing: an empty file would otherwise look like
  an installed module without packages. `VERSION` may be missing.
- Each file is written to a temporary file in the same directory and renamed over the old one.
- The answers file is written (or deleted, when there are no answers) first and `<id>.conf` last. Deletion goes the
  other way round. An answers file without its `.conf` is ignored, so an interrupted write never looks like an
  installed module.
- `jq` reads and writes the answers, passing them as arguments and NUL-separated output, so empty values, quotes and
  newlines survive. The caller removes secrets before writing; the registry does not know question types. A missing
  `jq` is reported as such, not as a broken file.
- `registry_write` refuses what `conf_read` could not read back: an unknown key, an empty value (D47), a carriage
  return, a newline in a key that does not repeat, and a value holding both quote characters (D48). The error names the
  key, and the old files stay untouched. Keys are written in a fixed order.
- A broken registry file is an error for that module, never treated as "not installed".

### Logging

`log_info`, `log_warn` and `log_success` use the prefixes fixed in 01a: `[INFO]` (blue), `[WARN]` (yellow) and
`[ OK ]` (green). Like `log_error`, they write to stderr and never fail.

### Harness

- The sandbox sets every `MP_*_DIR` under `$SANDBOX` and `MP_SYSTEM_ROOT=$SANDBOX/root`.
- Every mock stays a guard until a test gives it a reply:

| Helper | Purpose |
|---|---|
| `mock_reply <name> <status> [--stdout <text>] [--args <glob>]` | Canned reply. `--args` limits it to calls whose arguments, joined with spaces, match; the newest matching reply wins. A command without a mock gets one. |
| `mock_missing <name>` | Makes the command not found, also when the real system has it |
| `assert_mock_log <expected>` | Compares the calls logged so far, replied or not, and clears the log |
| `assert_file <path> [--content <text>]`, `assert_no_file <path>` | File checks |

- A call without a matching reply still fails the test, even after `assert_mock_log`. A call with a reply does not, so
  a test asserts only the calls it cares about.
- `mock_missing` cannot only remove the mock: the real command is next on `PATH` and would run. It replaces the rest of
  `PATH` with a sandbox folder of links to every command except the missing one.
- `sudo` runs the command it was given: another mock, or the real `install`, `rm` or `env`. It refuses any other
  command, also behind `env`, and any path of `install` and `rm` that resolves outside `$SANDBOX`. A refused call fails
  the test. With an option first (`sudo -v`, `sudo -n -v`) it needs a reply like any other mock.
- `jq` and `flock` stay real.

## Tests

| File | Covers |
|---|---|
| `test_paths.sh` | Every function: override, empty override, XDG fallback, `HOME` fallback, `HOME` unset, non-absolute result |
| `test_system.sh` | Prefix, write and remove through the `sudo` mock, relative path refused |
| `test_registry.sh` | Write and read back, fixed key order, repeatable keys, answers with empty values, quotes, newlines and a leading `-`, no answers means no file and no `jq`, missing `jq`, atomic replace, orphan answers ignored, every value that is refused with the old files untouched, required keys, empty and broken files, invalid IDs, listing, delete |
| `test_log.sh` | New cases: the three prefixes and colors |
| `test_harness.sh` | New cases: sandbox directories, replies, `--args`, replied calls pass without an assert, stray calls still fail, missing commands that the system has, log and file asserts, the `sudo` mock running, refusing commands and paths, and needing a reply for options |

## Decisions

- **D13:** All system files go through `system.sh`, prefixed by `MP_SYSTEM_ROOT` in tests, so no test can touch `/etc`
  even when a mock runs the real `install` or `rm`.
- **D15:** The registry records everything a strategy creates; removal deletes exactly that and nothing else. Only
  `--purge` deletes more: the purge paths (D23, D65).
- **D55:** Answers are JSON everywhere they are stored: `registry/<id>.answers.json` and `--answers` files. The
  `KEY=value` format has no empty values (D47) and no escapes (D48), so it cannot hold every answer. Everything else in
  the registry stays in the `.conf` format, readable without `jq`.
- **D56:** Required function parameters are positional and come first; optional ones are `--flag value` pairs parsed
  by the function itself, without a shared parser. An unknown flag is an error. Optional positional parameters cannot
  be skipped or read at the call site. A function that would need more than four required values takes the caller's
  associative array instead. The rule is in `AGENTS.md`; phase 01 functions keep their signatures.

## Design changes

Applied to `docs/v2-design.md`: the registry's two files (D55). Applied to `AGENTS.md` and `CLAUDE.md`: D55 and D56.

## Open questions

None.
