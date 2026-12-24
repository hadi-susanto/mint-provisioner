# 02d: Detection and `mp plan`

Status: Implemented. Branch: `v2/02d-plan`. Depends on 02c.

## Goal

Tell whether a module is installed, and show what `mp install` would do. `mp list` and `mp info` show the installed
state too. Everything stays read-only.

## Scope

In scope:

- `lib/pkg/dpkg.sh`; `lib/strategy/package.sh` with detection only; `lib/dispatch/plan.sh`.
- `lib/jq/plan-answers.jq`; `lib/jq/native.jq`, the text to JSON type conversion that it shares with
  `questions-entry.jq`.
- `resolver.sh`: `resolve_load`, moved from `cmd/questions.sh`, because `mp plan` and `mp install` load targets the same
  way.
- `cmd/plan.sh`, its router line and help section.
- `mp list --installed`; installed state in `mp info`.
- `docs/commands.md`; the status lines of `docs/questions.md` and `docs/answers.md`; `lib/README.md`; the status in
  `docs/specs/README.md`.

Out of scope: installing (02g); latest versions (03); detection of other strategies (03, 04).

## Design

### Packages: `dpkg.sh`

| Function | Behavior |
|---|---|
| `dpkg_version <package> <result_name>` | The installed version; 1 when it is not installed, 2 when `dpkg-query` fails |
| `dpkg_installed <package>` | The same statuses, without the version |

Both read `${db:Status-Status}`, which is `installed` also for a package on hold. `${Status}` would then be
`hold ok installed`, so comparing it with `install ok installed` reports a held package as missing.

### Loading: `resolve_load`

`resolve_load <ids_name> <invalid_name> <loaded_name>` in `resolver.sh` loads `module.conf` and the questions of each
target, calls `questions_check_placeholders` (02b), and lists the targets that passed. A bad placeholder, such as the
typo `{CHANEL}`, makes the target invalid, also when the module is then skipped. Without this check
`answers_substitute` would leave the line out as a question without an answer, and for an optional key such as
`PURGE_PATH` nobody would notice. The contract tests check only the catalog, not a module in the user's own
`MP_MODULES`.

Loading is its own step, because the `answers_read_*` functions need the questions, and `plan_build` needs the answers.

### Detection

`plan_detect <id>` in `plan.sh` returns 0 (installed), 1 (not installed) or 2 (error, logged):

1. With an `installed.sh`, its exit status: 0, 1, anything else an error.
2. Without a registry file the module is not installed, whatever its strategy. A broken registry file is an error.
3. Otherwise the detection of the recorded strategy, chosen by an explicit `case`. The registry decides, not
   `module.conf`, so a changed answer or catalog entry does not matter.

`package_detect <id> <registry_name>` in `package.sh`: the module is installed when every recorded `PACKAGE` is. An
entry without a `PACKAGE` is an error.

`installed.sh` runs with `MP_ACTION=detect` and its output goes to stderr, so it never mixes with `--porcelain`. It gets
no `ANSWER_<NAME>` variables (D74). Every command that detects calls `hook_cleanup` from its `EXIT` trap.

`plan_version <registry_name> <result_name>` gives the version installed now: for `package`, that of the first recorded
package per `dpkg`; for any other strategy, the recorded one.

`plan.sh` lives in `lib/dispatch/`, a new group above the strategies: it picks the strategy of a module, so `core` may
not hold it, and it is not a strategy itself (D76).

A package installed outside `mp` counts as not installed. `mp install` then runs `apt-get install`, which changes
nothing, and records it: the module is adopted (D22).

### Plan: `plan.sh`

`plan_build <ids_name> <given_name> [--force]` detects each loaded target and resolves its answers. It fills
library-owned arrays:

| Array | Content |
|---|---|
| `PLAN_IDS` | The planned modules in argument order; a module that failed is left out |
| `PLAN_ACTION` | Keyed by ID, see below |
| `PLAN_ANSWERS` | Keyed by `<id>.<NAME>`: the answers, secrets included |
| `PLAN_MISSING` | Keyed by ID: the questions that need an answer and have none, newline-joined |

`MODULE_SOURCE` and `MODULE_STRATEGY` already hold the source and strategy.

| State | `--force` | Action |
|---|---|---|
| Not installed | any | `install` |
| Installed | no | `skip` |
| Installed | yes | `reinstall` |

- A strategy that does not exist yet is an error of that module: `[<id>] strategy archive is not supported yet`. The
  plan checks this before detection, also with an `installed.sh`. `mp info` and `mp list` need no strategy for a module
  that is not recorded.
- A `skip` module's questions are not resolved. When an answer was given for it, a warning says that it is not used and
  names `--force` (D73).

`plan_print [--porcelain]` renders the plan that `mp plan` and `mp install` share.

### `mp plan`

`mp plan <id|alias>... [--force] [--set ...]... [--set-file ...]... [--answers <file>] [--porcelain] [-h]`

```
ID      ACTION   SOURCE  STRATEGY  ANSWERS
htop    skip     native  package   -
vscode  install  apt     package   CHANNEL=code
```

- It accepts the answer options of `mp install`, so the same command line can be tried first. They follow the parsing
  rules of 02c, and a failure to read an answer ends the command before any output: 2 for a wrong answer, 1 when it
  cannot be checked. An answer for a target that did not load is treated as in `mp questions` (D70).
- It never prompts, and shows a question without an answer as `NAME=?` (D61) and a secret as `NAME=***`. Answers are
  joined with `, ` in the order of the questions, and a control character is shown as a space. A question that `when`
  skips and that has no default is not shown.
- `--porcelain` columns: `id`, `action`, `source`, `strategy`, `answers`. `answers` is one compact JSON object, such as
  `{"CHANNEL":"code"}`, or `-` when there are none: a `NAME=value` list would be ambiguous, because answers may hold
  commas and tabs (D62). Values have the JSON type of their question, as in `mp questions --json` (D72). A secret is
  `"***"` and a missing answer is `null`.
- Exit 0 with a plan, 1 when a target is invalid, not supported or its detection failed (the others are still shown),
  2 for a usage error, a wrong answer or an unknown module.

### `mp list --installed`

Shows only modules that `plan_detect` finds installed; combines with the other filters. The columns do not change. Only
modules with a registry file or an `installed.sh` are checked, so the plain `mp list` stays as fast as it is. A
registry ID without a module folder is logged as a warning naming `mp remove <id>` (02h) and does not change the exit
status. A module whose detection failed is left out, and the command exits 1.

### `mp info`

Adds a last line, and `--porcelain` rows after the existing ones:

| State | Line | Rows |
|---|---|---|
| Not installed | `Installed: no` | `INSTALLED` `0` |
| Installed | `Installed: yes (<version>, <date>)` | `INSTALLED` `1`, `INSTALLED_VERSION`, `RECORDED_VERSION`, `INSTALLED_AT` |
| Installed, and updated outside `mp` | `Installed: yes (<version>, recorded <version>, <date>)` | The same |

- `INSTALLED_VERSION` is the version installed now (`plan_version`), `RECORDED_VERSION` the one in the registry. When
  they differ, a warning names both (D75). The exit status does not change.
- A value that is not known is left out: a module that `installed.sh` finds without a registry file is only `yes`.
- `<date>` is the day of `INSTALLED_AT`; the row holds the full time.
- When detection fails the module is shown without the state, and the command exits 1.

## Tests

| File | Covers |
|---|---|
| `test_dpkg.sh` | Installed, on hold, removed but configured, unknown package, two architectures, `dpkg-query` failing |
| `test_package.sh` | Detection: all packages, one missing, no recorded package, `dpkg-query` failing; version of the first package |
| `test_resolver.sh` | New cases: `resolve_load` order, invalid targets, broken questions, bad placeholders |
| `test_plan.sh` | `plan_detect` with `installed.sh` (0, 1, other, its output and environment) and without, broken registry file, unsupported strategy; every action; table; porcelain columns and typed JSON answers with commas and tabs; secrets masked; missing answers; given answers of a skipped module; a bad placeholder in a required and in an optional key makes the target invalid, others still shown; exit codes; no prompt on a terminal, no sudo, no state written |
| `test_list.sh`, `test_info.sh` | New cases: `--installed` alone and with filters, stale registry ID, failed detection, installed lines and rows, versions that differ |

## Decisions

- **D22:** A `package` module is installed only when it is in the registry; installing over a manual install adopts it.
- **D62:** The `answers` column of `mp plan --porcelain` is a compact JSON object. JSON escapes tabs and newlines, so
  the row stays one line, and `mp-ui` already needs `jq`.
- **D72:** The values of that object have the JSON type of their question, as in `mp questions --json`, so a reader
  needs no mapping of its own.
- **D73:** An answer given for a module that is skipped is a warning, not an error: the same command line must work for
  installed and new modules together.
- **D74:** `installed.sh` gets no answers. Reading them needs `jq` for each module, and `mp list --installed` must stay
  fast. A hook that needs one checks the system instead.
- **D75:** `mp info` shows the installed and the recorded version, and warns when they differ. APT updates packages
  without `mp`, so the recorded version alone would be wrong after a normal system update.
- **D76:** Libraries that pick the strategy or source of a module live in `lib/dispatch/`, the last group in the
  dependency order. `lib/strategy/` then holds one file per `STRATEGY` and nothing else.

## Design changes

Applied to `docs/v2-design.md`: the columns of `mp plan --porcelain` (D62) and their JSON types (D72); `installed.sh`
gets no answers (D74); `CLI` is not used by detection, which contradicted D22; `lib/dispatch/` in the layout (D76).
Applied to `CLAUDE.md`: the same, and the dependency order.

## Open questions

None.
