# 02g: `mp install`

Status: Implemented. Branch: `v2/02g-install`. Depends on 02d, 02e and 02f.

## Goal

Join the pieces: `mp install` works end to end for modules with `STRATEGY=package`. Hooks can pass variables to later
hooks of the same module.

## Scope

In scope:

- `lib/core/`: `report.sh`, `hook-api.sh`.
- `hooks.sh`: `hook_run --vars`; `answers.sh`: `answers_resolve --ask`, and the check for unlisted answers from
  `cmd/questions.sh`; `prompt.sh`: `prompt_print`; `plan.sh`: `plan_build --ask` and the placeholder check;
  `package.sh`: `package_install`, `package_undo`; `apt.sh`: `apt-fast` (D88).
- `lib/dispatch/strategy.sh`: every choice by `STRATEGY`, also the ones `plan.sh` made.
- `cmd/install.sh`, its router line and help section; `docs/commands.md`.
- `docs/hooks.md`: the hooks, their environment and `mp_set`, for module authors; its row in `docs/README.md`.
- `docs/answers.md` and `docs/questions.md`: their status lines, and that `mp install` asks; the status in
  `docs/specs/README.md`.

Out of scope: `mp remove` (02h); `--global`, downloads and `mp upgrade` (03); the `mp_record_*` functions (04).

## Design

### `mp install`

`mp install <id|alias>... [-y] [--non-interactive] [--force] [--set ...]... [--set-file ...]... [--answers <file>] [-h]`

1. Refuse root. Resolve the targets, load modules and questions, and read the answer options. An unknown module or a bad
   option or answer is exit 2.
2. `plan_build`: detect every target, then resolve the answers. Installed modules are skipped unless `--force`. With
   `--ask`, it asks the questions that no option or answers file answered; `mp install` passes it unless
   `--non-interactive` is given, stdin is not a terminal, or a target did not load.
3. When a target did not load or its plan failed, stop with exit 1 (D89). A question that still has no answer is an
   error that names it (exit 2).
4. When every module is `skip`, say so and exit 0, also without `-y`. Else print the plan and confirm with `[y/N]`; `-y`
   skips the question. Without a terminal, or with `--non-interactive`, a missing `-y` is exit 2. Answering no, or
   cancelling, is exit 1 with nothing changed.
5. Take the lock, then start sudo. With `--non-interactive`, warn once that it covers only the questions of `mp`: APT,
   `debconf` and `dpkg` may still ask (D82). The help and `docs/commands.md` say the same.
6. For each module: `pre-install.sh`, the strategy, `post-install.sh`, then the registry. `MP_ACTION` is `install`, also
   for a reinstall.
7. Print the summary. Exit 1 when a module failed.

The plan goes to stdout. When `mp` asks for the confirmation and stdout is not a terminal, `prompt_print` also shows the
plan on `/dev/tty`, so nobody confirms a plan that went to a file (D81).

### Before the confirmation: `plan_build --ask`

| Problem of one target | Exit |
|---|---|
| Unknown name, or a wrong answer in an option or the answers file | 2 |
| Broken `module.conf` or `questions.json` | 1 |
| Detection fails, such as a broken registry file | 1 |
| `choices.sh` fails, such as without a network | 1 |
| A required key has no value left, because its placeholder has no answer | 1 |

- Nothing is installed in any of these cases, also not the other targets (D89).
- Every target is loaded and detected before the first question, so those problems are reported together. Only
  `choices.sh` and the placeholder check can fail while questions are asked.
- Each module's answers are resolved once. Resolving first without and then with prompts would warn that a given answer
  is not used, although a prompt can still make its `when` match.
- `plan_build` replaces the placeholders in a copy of `module.conf` when no answer is missing. A `PACKAGE="{NAME}"`
  whose question was skipped is therefore found here, and by `mp plan`, instead of after sudo.
- `mp plan` does not pass `--ask`. It still shows the other modules when one fails.

### Ctrl-C and cleanup

- An `EXIT` trap calls `strategy_undo` for the module in progress, then `sudo_stop` and `hook_cleanup`. The undo comes
  first, because it needs the copies in the work directory.
- An `INT` trap ends the command with status 130. Without it, Bash goes on when the program it waits for turns Ctrl-C
  into a normal exit status, as `apt-fast` does: the module would fail and the next one would start.
- Since 1.9.14, `sudo` gives a command a terminal of its own (`use_pty`), so Ctrl-C reaches only that command and not
  `mp`. `apt.sh` therefore runs `sudo bash -c <program> mp apt-get ...`: this Bash notices Ctrl-C and exits with 130,
  and `mp` sends itself the signal that it missed. A hook that ends with 130 is treated the same. A hook that hides
  Ctrl-C behind another status only fails its module.
- `mp remove` (02h) sets the same `INT` trap.

### Asking: `answers_resolve --ask`

With `--ask`, a question that no option or answers file answers is prompted for, in file order, starting from the
recorded answer, else its `default`. A reinstall therefore asks again, and Enter keeps the last answer (D63). A question
that `when` skips is not asked. Cancelling (Ctrl-D) ends the command with exit 1; nothing has been changed yet.

| Type | Prompt (02e) |
|---|---|
| `text`, `number` | `ask_text` |
| `choice`, `multi` | `ask_choice`, `ask_multi`, with the choices of `questions_choices` |
| `confirm` | `ask_confirm`; "no" is the answer `0`, not a cancel (D78) |
| `secret` | `ask_secret` |

A prompt starts with the module, as in `[mysql] Port: `, because one run may ask for several modules.
- One loop serves every type: `questions_check_answer` checks the reply, and a refused one, also an empty one (D67), is
  asked again (D79). The next prompt starts from the refused reply, except for a `secret`.
- `prompt_print <text>`, public in `prompt.sh`, shows the reason on `/dev/tty` like the prompt itself. On stderr it
  would be lost with `2>log` (D81).
- A recorded answer or default that `choices.sh` no longer lists is dropped with a warning before asking, as in
  `mp questions` (D69), because `ask_choice` and `ask_multi` accept only a listed default. Both use one function in
  `answers.sh`, which checks one question.

Without a prompt, a reinstall uses the recorded answer, so `mp install --force -y --non-interactive` never falls back
to a default silently. A `secret` is never recorded, so a required one then needs `--set-file` every time. `mp upgrade`
(03) always uses the recorded answers and never asks (D33).

### Picking the strategy: `lib/dispatch/strategy.sh`

`cmd/install.sh` runs the hooks and hands over data: the module's configuration, its work directory and the array to
record in. It never names a strategy. `strategy.sh` picks the functions with an explicit `case` on `STRATEGY`:

| Function | Uses the strategy of | A strategy that does not exist yet |
|---|---|---|
| `strategy_check <id> <strategy>` | its argument | Error `[<id>] strategy archive is not supported yet`, status 1 |
| `strategy_detect <id> <registry_name>` | the registry | The same error, status 2 |
| `strategy_version <registry_name> <result_name>` | the registry | The recorded version |
| `strategy_install <id> <config_name> <work_dir> <record_name>` | `module.conf` | The same error, status 1 |
| `strategy_undo <id> <work_dir>` | `module.conf` | Nothing to undo |

- Only `package` exists, which serves the `native`, `ppa` and `apt` sources. A new strategy adds its library in
  `lib/strategy/`, with the same parameters, and one line in each `case`.
- `plan_build` calls `strategy_check` for every target, so an unsupported strategy still stops the run before the first
  question. `strategy_detect` and `strategy_version` replace the choice in `plan_detect` and the whole `plan_version`
  (02d).

### Strategy: `package_install <id> <config_name> <work_dir> <record_name>`

1. Add the PPA or the repository: `ppa_add` or `apt_repo_add`. `<work_dir>` is the module's `MP_WORK_DIR`.
2. `apt_update_if_needed`, then `apt_repo_check` when step 1 recorded a source (D86).
3. `apt_install` every `PACKAGE` line, after placeholders are replaced. `PACKAGE` repeats; there are no comma lists
   (D21). A package that is not installed afterwards fails the module: APT also accepts the name of a virtual package,
   which detection would never find.
4. Record the packages of step 3 as `PACKAGE`, and as `VERSION` the installed version of the first one.
5. When the module was recorded before, add each package of the old entry that is still installed, after the new ones
   (D77). Keep `APT_SOURCE` and `APT_KEY` of the old entry too when step 1 recorded none and the file still exists, for
   example after the module changed to `native`; `mp remove` then still deletes them.

A module that offers several packages asks a `choice` whose values are the package names, and has
`PACKAGE="{TOOLKIT}"`. Only the chosen package is installed and recorded, never the other choices or the placeholder:
detection, upgrade and removal use the record.

A reinstall can choose another package. `mp` does not remove the old one, so its record stays while it is installed:

| Recorded before | Chosen now | Old package afterwards | Recorded |
|---|---|---|---|
| `google-chrome-stable` | `google-chrome-beta` | Still installed | `google-chrome-beta`, `google-chrome-stable` |
| `doublecmd-gtk` | `doublecmd-qt` | Removed by APT, because the two conflict | `doublecmd-qt` |

`VERSION` is always that of the package chosen now, because it comes first.

The record can differ from the system in two cases. Both are accepted, because `mp install` repairs them:

- The user removes the old package with APT. Detection needs every recorded package, so the module counts as not
  installed, and the next `mp install` records it again.
- `post-install.sh` fails after another package was chosen. The new package is installed, but not recorded. When the old
  one is still installed too, the module counts as installed, so the repair needs `mp install --force`.

### Packages that APT removes

`apt-get install -y` removes installed packages that conflict with the new ones, without asking: `mariadb-server`
removes `mysql-community-server`. The plan of `mp` cannot announce it, because the repository of a `ppa` or `apt` module
is added only after the confirmation. This is an edge case and accepted. APT lists the packages in its output and keeps
their configuration files. The help and `docs/commands.md` warn about it.

### `apt-fast`

`apt_install` runs `apt-fast` when that command exists, else `apt-get` (D88). `apt-fast` downloads the packages with
`aria2c` over several connections and then calls `apt-get` with the same arguments.

```
sudo env _APTMGR=apt-get apt-fast install -y -o DPkg::Lock::Timeout=120 -- <package>...
```

- `-y` also skips the download question of `apt-fast`. `_APTMGR` overrides `/etc/apt-fast.conf`, which may name `apt` or
  `aptitude`.
- `apt-get` still installs the packages, so the terminal, the questions (D82) and the exit status stay the same. It also
  downloads what `aria2c` could not.
- `apt-get update`, removals and simulations stay with `apt-get`: `apt-fast` only passes them on.
- `apt-fast` has a lock of its own and does not wait for it. When it is held, or left behind by a killed run, the module
  fails, and the message of `apt-fast` names the file to delete. `mp` does not try again with `apt-get`.

### Registry entry

For every strategy, `mp install` adds `INSTALLED_AT`, `SOURCE`, `STRATEGY` and the module's `PURGE_PATH` values to what
the strategy recorded, then writes the registry with the answers from `answers_record`. Purge paths are stored with
their placeholders replaced and their globs kept (D65); a line whose placeholder has no answer is left out (02b).

### Failure

- A module that fails is reported and the run continues with the next one (D24).
- Nothing is written to the registry for it. `strategy_undo` calls `package_undo`, and that calls `apt_repo_undo`,
  also when only `post-install.sh` or `registry_write` failed, or after Ctrl-C: a repository that this run added is
  removed again, and one that it replaced is put back. Packages that were installed stay; the next `mp install` adopts
  them (D22).
- A failed `--force` reinstall keeps the old registry files, which still match the repository files that were put back.

### Variables from hook to hook

A hook is a separate process, so it cannot set a variable in `mp` or in a later hook. It sends variables over file
descriptor 3, a pipe that only `mp` reads (D57):

```
pre-install.sh --mp_set, descriptor 3--> mp (array in memory) --HOOK_<NAME>--> post-install.sh
```

`hook_run` opens the descriptor only with `--vars`, which comes before the first argument like `--timeout`. The install
hooks and the remove hooks (02h) use it. For `installed.sh` and `choices.sh` the descriptor is closed: they have no
later hook, and `choices.sh` runs in a subshell, where the variables would be lost.

```bash
# lib/core/hook-api.sh, sourced by hooks

# File descriptor a hook uses to send variables back to mp. It is a pipe that mp opens before starting the hook:
# 0, 1 and 2 are stdin, stdout and stderr, and 3 is the first free number. Only mp_set writes to it, so normal hook
# output never mixes with variables. sudo closes it, so call mp_set in the hook itself, not inside `sudo bash -c`.
#
# Bash needs a literal number to open a descriptor, so hooks.sh has to write `3>&1`. Change both together.
readonly MP_VARS_FD=3

mp_set() {
    local name="$1"
    local value="$2"

    printf '%s=%s\0' "$name" "$value" >&"$MP_VARS_FD"
}
```

```bash
# lib/core/hooks.sh, in hook_run with --vars. __hook_start is the subshell that hook_run has now: it exports the
# environment, changes to the work directory and starts the hook with an empty stdin.

exec {_out}>&1

# 3>&1 opens MP_VARS_FD (hook-api.sh) on the pipe mapfile reads; the literal 3 is required by Bash. >&"$_out" sends the
# hook's normal output back to the real stdout. That copy is closed, or a program that the hook leaves running would
# keep a pipe such as `mp install | tee log` open.
mapfile -d '' -t hook_records < <(
    exec 3>&1 >&"$_out" {_out}>&-
    __hook_start "$_hook" "$_env_name" "$_timeout" "$@" || _status=$?
    printf '%s\0' "$_status" >&3
)

exec {_out}>&-
```

- The last record is the hook's exit status. Every other record is `NAME=value`; a name that does not match
  `^[A-Z][A-Z0-9_]*$` fails the module, and so does a missing status. `mp_set` checks the name first, and fails with an
  error when the descriptor is closed: outside `mp`, or in a hook without `--vars`.
- `hook_run` adds each variable to the module's hook environment as `HOOK_<NAME>`. The last value of a name wins. Values
  are data: never evaluated, never logged and never recorded, so they are gone when the module ends.
- Any value that Bash can hold survives, including empty ones, quotes and newlines.
- `mp` waits until every writer closed the pipe. A hook that leaves a program running must start it with `3>&-`.
- Files go into `MP_WORK_DIR` instead (D58).
- `__hook_start` calls `lock_release_child` before starting any hook, with or without `--vars`.
- A hook cannot run `mp install` or `mp remove`: its own run holds the lock (D14). `docs/hooks.md` says so.

### Summary: `report.sh`

`report_add <id> <status> [--message <text>]` collects `OK`, `SKIPPED` and `FAILED` results; `report_print` prints
them as a table on stdout in the order of the arguments, and returns 1 when one is `FAILED`.

```
ID      RESULT   DETAIL
htop    SKIPPED  already installed
vscode  OK       1.107.0-1765000000
```

## Tests

| File | Covers |
|---|---|
| `test_report.sh` | Order, messages, status |
| `test_hook_api.sh` | A variable from `pre-install.sh` reaches `post-install.sh` through the real `hook_run`, which fails when the two places that name descriptor 3 disagree; empty values, quotes, newlines; last value wins; bad names; exit status kept; normal output unchanged; not visible to another module; refused outside `mp`, and in `installed.sh` and `choices.sh` also when the caller has descriptor 3 open |
| `test_answers.sh` | New cases for `--ask`: recorded answer as the starting value and used without a prompt, defaults, every type, asking again from the refused reply, a default that is not listed any more, "no" and cancel told apart, `when`, secrets |
| `test_prompt.sh` | New case: `prompt_print` with stdout and stderr redirected |
| `test_plan.sh` | New cases: `--ask` resolves once, without a false warning about a given answer; no question after a failed detection; a required key without a value fails the module, also in `mp plan`, but not while an answer is missing |
| `test_strategy.sh` | Every function reaches `package`; the error of each strategy that does not exist yet, and nothing to undo for it |
| `test_apt.sh` | New cases: `apt-fast` used for an install when it exists, with `apt-get` as its package manager; `apt-get` without it, and always for update and removal; no second try after a failure |
| `test_package.sh` | New cases: install per source, placeholders in `PACKAGE`, only the chosen package recorded, another choice on reinstall with the old package still installed and gone, adopting, repository that the user already has, package list not downloaded, sources removed again or put back after a failure, also of `registry_write`, old source kept in the record |
| `test_install.sh` | The full flow and its order; registry entry, with `PURGE_PATH` placeholders replaced and globs kept; skip and `--force`; hook failures; one failure among several modules, summary and exit 1; `-y`, `--non-interactive` with its warning, and no terminal; no and cancel at the confirmation; plan shown on the terminal when stdout is a file; every row of the table of problems before the confirmation, with nothing installed; all `skip` without `-y`; missing answer; root refused; Ctrl-C, also when the running program turns it into a normal failure, and behind a `sudo` with its own terminal: status 130, no next module, repository put back; second run refused; sudo started once and stopped; no sudo when nothing is to do; work directories gone; a hook's background program does not keep the lock |

The developer's machine may have `apt-fast`, so tests that install call `mock_missing apt-fast` or
`mock_reply apt-fast`.

## Decisions

- **D21:** `PACKAGE` is a repeatable key; comma lists are not used anywhere.
- **D24:** A failed module never stops the run; the summary lists it and the exit status is 1.
- **D57:** Hooks send variables to `mp` over file descriptor 3 (`mp_set`), and `mp` passes them to the module's later
  hooks as `HOOK_<NAME>`. Sourcing hooks instead would let one hook's `exit` or shell options break the run, and a
  state file would have to be parsed, protected and cleaned.
- **D63:** `mp install` on a terminal asks every question that the command line and answers file leave open, even when
  the registry has an answer; that answer is the prompt's default. A reinstall is the moment to change an answer.
- **D77:** A reinstall that chooses another package keeps the old one in the record while it is installed. `mp` never
  requests a removal unasked, and a package that it installed and forgot could no longer be upgraded or removed with
  `mp` (D15). APT itself may still remove packages that conflict with a new one; the documentation warns about it.
- **D88:** `mp` installs packages with `apt-fast` when it exists. The user chose it by installing it, so there is no
  option for it, and `mp` never installs it on its own (D37).
- **D89:** `mp install` stops before the confirmation when one target has a problem. Nothing has changed yet, so fixing
  it or leaving it out costs little, while going on would install only a part of what was asked. D24 applies after the
  confirmation.

## Design changes

Applied to `docs/v2-design.md`: `mp_set` and `HOOK_<NAME>` (D57); the prompt comes before the registry (D63).
Also applied: the lock, taken before sudo, and the stop before the confirmation in "Install flow" (D14, D89);
`apt-fast` (D88); `aria2c` is required only for modules that download a file, checked in 03.

## Open questions

None.
