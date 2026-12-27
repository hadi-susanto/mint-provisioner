# 02h: `mp remove`

Status: Implemented. Branch: `v2/02h-remove`. Depends on 02g.

## Goal

Remove what `mp install` created, and with `--purge` the user's configuration too. This completes phase 02.

## Scope

In scope:

- `cmd/remove.sh`, its router line and help section; `docs/commands.md`.
- `lib/core/purge.sh`: finds, checks and deletes purge paths.
- `lib/dispatch/strategy.sh`: `strategy_remove_plan`, `strategy_remove`; `package.sh`: `package_remove_plan`,
  `package_remove`.
- `resolver.sh`: `resolve_targets --recorded`; `module.sh`: `module_exists`; `answers.sh`: `answers_substitute --only`;
  `questions.sh`: only a `choice` may be a placeholder in `PURGE_PATH`; `hooks.sh`: `hook_run_step`, moved from
  `cmd/install.sh`; `dpkg.sh`: `dpkg_removable`.
- `docs/hooks.md`: the remove hooks and their rules; `docs/schema.md`: `PURGE_PATH` and `PACKAGE`; `docs/answers.md`:
  its `PURGE_PATH` example; the status in `docs/specs/README.md`.

Out of scope: removing links, desktop entries and install folders (03); the message for `STRATEGY=script` (04).

## Design

### `mp remove`

`mp remove <id|alias>... [-y] [--non-interactive] [--purge] [-h]`

1. Refuse root and resolve the targets with `resolve_targets --recorded`. An argument that is neither in the catalog nor
   in the registry is exit 2.
2. Skip a target without a registry file with a warning, even when its packages are installed: `mp` removes only what it
   recorded (D15). Nothing else of it is read. When no target is left, exit 0, also without `-y`.
3. Load the other targets: the registry entry, and for a module in the catalog also `module.conf`, the questions and the
   recorded answers. Build the plan, with the purge paths when `--purge` is given.
4. When any target has a problem up to here, stop with exit 1 and remove nothing (D90).
5. Print the plan and confirm with `[y/N]`. `--purge` asks for the word `PURGE` instead, once. `-y` skips either
   question. Without a terminal, or with `--non-interactive`, a missing `-y` is exit 2. Answering no, typing another
   word, or cancelling is exit 1 with nothing changed.
6. Take the lock, then start sudo. `--non-interactive` gives the same warning as in `mp install` (D82).
7. For each module: read the registry entry again, now under the lock, then `pre-remove.sh`, the strategy, the purge
   paths, `post-remove.sh`, and last delete the registry files.
8. Print the summary; exit 1 when a module failed. A skipped target is `SKIPPED  not installed by mp`, and the last
   column of a failed one names the step.

The plan goes to stdout. When `mp` asks for the confirmation and stdout is not a terminal, `prompt_print` also shows it
on `/dev/tty` (D81).

A failed module keeps its registry files, so `mp remove` can be run again; every step accepts that its work is already
done. The other modules continue (D24).

After a plain `mp remove`, the record is gone, so a later `--purge` only skips the module. The help and
`docs/commands.md` say so: install it again, then remove it with `--purge`.

### Before the confirmation

| Problem of one target | Exit |
|---|---|
| Not in the catalog and not recorded | 2 |
| `module.conf` or `questions.json` is broken, or an alias collides (D91) | 1 |
| The registry entry or the recorded answers cannot be read | 1 |
| The recorded strategy is not supported yet | 1 |
| Another module's registry entry cannot be read, so a shared package cannot be ruled out | 1 |
| APT cannot remove the packages (`apt_remove_preview`) | 1 |
| A purge path is refused | 1 |

All targets are checked before stopping, so the problems are reported together. A broken module that is not a target
does not stop the run.

### The plan

With `--purge`:

```
ID      ITEM          DETAIL
vscode  package       code
vscode  source        /etc/apt/sources.list.d/mp-vscode.sources
vscode  key           /etc/apt/keyrings/mp-vscode.gpg
vscode  purge         ~/.config/Code
mysql   package       mysql-community-server
mysql   keep package  mysql-common (used by mysql-tools)
mysql   hooks         pre-remove.sh, post-remove.sh (may delete data outside the home folder)
-       also removed  phpmyadmin (depends on the packages above), with its configuration files
```

- `cmd/remove.sh` prints the rows of `strategy_remove_plan`, then adds the hooks and the purge paths. It does not know
  what a row means.
- **Shared packages:** a package that a recorded module outside the targets also has is kept, and the row names that
  module. When every module that recorded it is a target, it is removed.
- **Also removed:** `apt_remove_preview` runs once, with the installed packages of all targets. Run per module, it would
  list the packages of other targets as extra ones. A package that another recorded module has is shown with its ID.
  That module's entry stays, and detection then finds it not installed.
- With `--purge`, the line says that APT deletes the configuration files of these packages too: `apt-get purge` does so
  for every package it removes, not only for the named ones.
- **Hooks:** the row names the remove hooks that will run. With `--purge` it adds that they may delete data outside
  `$HOME`, such as a database, which `mp` cannot list (D92).
- **Keys:** a key that another recorded module has is shown as `keep key`. A recorded package that is already gone is
  shown as `(not installed any more)`.
- For a module that left the catalog, the row says that its hooks are not available.

### Resolving: `resolve_targets <ids_name> <invalid_name> [--recorded] <arg>...`

With `--recorded`, an argument that is a recorded ID resolves to itself before any alias is looked up. After a module
`code` was renamed to `vscode` with the alias `code`, `mp remove code` removes the old entry and not `vscode`. Only
`mp remove` passes the option.

### Modules no longer in the catalog

A recorded module without `modules/<id>/module.conf` is removed from its registry entry alone (D64). Git leaves the
folder behind when it holds untracked files, so an empty or partial folder counts as gone too, and `--recorded` does not
report such a module as invalid. The exact ID is required, because aliases were in the lost `module.conf`.

| Part | Without `module.conf` |
|---|---|
| What the strategy created | Removed as usual: packages and repository files here, and later every recorded path, link and desktop entry (03, 04) |
| `pre-remove.sh`, `post-remove.sh` | Not run, also when the files are still there |
| `--purge` | Works as usual, with the `PURGE_PATH` values recorded in the registry (D65) |
| `STRATEGY=script` (04) | Refused: only its `remove.sh` knows how to undo it |

In this phase, `strategy_check` refuses `script` like every strategy that does not exist yet. 04 adds a message that
tells the user to restore the module folder from the clone's Git history. The registry entry is kept in both cases.

### Picking the strategy: `lib/dispatch/strategy.sh`

`cmd/remove.sh` never names a strategy, as in 02g. A new strategy adds its library and one line in each `case`.

| Function | Behavior |
|---|---|
| `strategy_remove_plan <ids_name> <rows_name> [--purge]` | Fills an associative array with the rows of each module, keyed by ID, and under `-` those that belong to no single module. Takes every target at once, for shared packages and the preview |
| `strategy_remove <id> <registry_name> [--purge]` | Removes what the entry recorded |

Both use the `STRATEGY` recorded in the registry. `MODULE_STRATEGY`, which `strategy_undo` uses, is empty when the
module left the catalog, and wrong when its strategy changed after the install.

### Strategy: `package_remove <id> <registry_name> [--purge]`

1. `apt_remove` the recorded packages that `dpkg_removable` finds and no other registry file records.
2. `apt_repo_remove` the recorded source and key, also for a PPA (D83). Without a recorded source, such as when the user
   had the repository before, nothing is deleted (D84).

- `dpkg_removable <package> [--purge]` succeeds when dpkg has anything of the package to remove, also when it is only
  half-installed. With `--purge`, a package of which only the configuration files are left counts too (D94).
- A package that another registry file records stays, with a message naming that module. Its record is dropped with this
  module's registry file, and the last module removes it. When two targets share a package, the second one therefore
  removes it; when the second one fails, the package stays recorded there.
- A source file belongs to one module only; a key that another module's source uses stays (D85).
- No `apt-get update` follows (D97).
- Dependencies stay (D96). After the first removal of a run, `package_remove` logs once that `sudo apt-get autoremove`
  removes dependencies that nothing needs any more.

### Hooks and answers

- Hooks get the recorded answers as `ANSWER_<NAME>`, `MP_ACTION=remove` and `MP_PURGE`. Secrets are not recorded, so
  their variables are empty. `mp_set` works between the two remove hooks; variables of the install are not available.
- `pre-remove.sh` that fails stops its module before anything is removed.
- A remove hook must accept that its work is already done, because a second run starts it again, possibly after the
  packages are gone (D95).
- `hook_run_step <id> <hook> <env_name>` in `hooks.sh` is the former `__run_hook` of `cmd/install.sh`, used by both
  commands: it runs a hook with `--vars`, turns status 130 into the signal that `mp` missed, and logs a failure.

### Ctrl-C and cleanup

- The `INT` trap ends the command with status 130, as in 02g, so the next module does not start.
- The `EXIT` trap warns about the module in progress, then calls `sudo_stop` and `hook_cleanup`. Nothing is undone: the
  registry entry is still there, and a second run finishes the removal.

### Purge paths: `lib/core/purge.sh`

`PURGE_PATH` is relative to `$HOME`, repeats, and may use globs (`.config/JetBrains/IntelliJIdea*`). The values come
from `module.conf`, with placeholders replaced by the recorded answers; a line whose placeholder has no answer is left
out (02b), so `.config/foo/{NAME}` never becomes `.config/foo/`. The registry's copy is used only when the module left
the catalog, so a path corrected in the catalog also applies to earlier installs (D65). A plain `mp remove` never reads
either.

`answers_substitute <id> <config_name> <answers_name> --only PURGE_PATH` replaces the placeholders of this key alone.
Without the option it fails when any required key has no value left. A question that the catalog added to `PACKAGE`
after the install would then block `--purge`, although a removal never reads `PACKAGE` from `module.conf`.

| Function | Behavior |
|---|---|
| `purge_find <id> <values> <paths_name>` | Expands the newline-joined values and fills an array with the absolute paths that exist. Returns 1 when one is refused; every problem is logged |
| `purge_delete <id> <paths_name>` | Checks each parent folder again and deletes the paths. Returns 1 when one is refused or cannot be deleted |

The module author wrote the paths and they are reviewed, so a path inside `$HOME` is trusted. The checks keep a mistake
from leaving `$HOME` (D92), and are the same for both origins:

- `$HOME` must be set, absolute and not `/`. It is resolved with `realpath` before anything is compared with it.
- Slashes at the end of a value are removed first: `rm -rf link/` empties the folder that the link points to.
- A value that is empty, starts with `/`, or has a `.` or `..` component is refused.
- A match with a `.` or `..` component is refused too. Before Bash 5.2, the glob `.*` also matches `..`.
- A match whose parent folder resolves outside `$HOME` is refused, and so is `$HOME` itself.
- A match that is a symlink is deleted itself; its target is not touched.
- No match is not an error.

Globs are expanded in a subshell that starts in `$HOME`, without word splitting, so spaces in a value and special
characters in the path of `$HOME` are safe, and the caller's shell options do not change.

`purge_find` runs for the plan, and `purge_delete` deletes exactly the paths that were shown (D93), after the strategy's
removal (D23). It runs `rm -rf --one-file-system` as the user, never with sudo. A file that the user may not delete
fails the module; `mp remove` without `--purge` can then finish it.

**Placeholders:** only a `choice` question may be a placeholder in `PURGE_PATH`; `questions_check_placeholders` refuses
the other types. The user types the answer to a `text` question, and `*` would turn `.config/{NAME}` into `.config/*`.

**Shared folders:** the contract tests refuse a value that would delete the files of other programs: `.config`,
`.cache`, `.local`, `.local/bin`, `.local/share` or `.local/state` itself, and one whose first component in `$HOME` or
in one of these folders has no letter or digit, such as `.config/*`.

**Outside `$HOME`:** a module deletes system data, such as `/var/lib/mysql`, in `post-remove.sh` with sudo, and only
when `MP_PURGE` is `1`. Otherwise the hook keeps it and says where it is. Seven modules of v1 need this (05).

After a reinstall with another choice, `--purge` uses the last answer: the configuration of the earlier package stays
when its path depends on the answer. This is accepted.

## Tests

| File | Covers |
|---|---|
| `test_purge.sh` | Globs, spaces, no match; special characters in `$HOME`; `$HOME` unset, `/` and itself a symlink; absolute path, `.` and `..`, also as a match of `.*` with `globskipdots` off; slash at the end of a symlink with the target untouched; symlink match; parent outside `$HOME`, also when it changes between finding and deleting; only the found paths deleted; a file that cannot be deleted; caller's shell options unchanged |
| `test_module.sh` | New case: `module_exists`, not for a folder without `module.conf` |
| `test_resolver.sh` | New cases for `--recorded`: recorded ID before an alias, alias without a record, module that left the catalog, folder without `module.conf`, order and duplicates, unknown everywhere; without the option, a recorded ID that left the catalog is not found |
| `test_answers.sh` | New case: `--only` replaces one key and ignores a required key without an answer |
| `test_questions.sh` | New case: every type but `choice` refused in `PURGE_PATH` |
| `test_dpkg.sh` | New cases for `dpkg_removable`: installed, half-installed, only configuration files with and without `--purge`, unknown |
| `test_hooks.sh` | New cases for `hook_run_step`: failure logged, status 130 |
| `test_strategy.sh` | New cases: both functions reach `package` through the recorded strategy, also when the catalog has another one or none; the error of each strategy that does not exist yet, `script` included |
| `test_package.sh` | New cases: remove and purge per source; packages already gone; configuration files left; package shared with a target, with another module, and with a broken entry; shared key; no recorded source; one preview for all targets; packages of other modules named; no update; the `autoremove` hint once |
| `test_remove.sh` | Full flow and order; not recorded, also alone without `-y` and with a broken module; every row of the table of problems, with nothing removed; plan with hooks and its extra text for `--purge`; confirmation, `PURGE`, another word, cancel, `-y`, `--non-interactive` with its warning, no terminal; plan on the terminal when stdout is a file; hook environment; failing `pre-remove.sh` and `post-remove.sh`; failure keeps the registry, the next module continues and a second run finishes; Ctrl-C: status 130, no next module, registry kept; root refused; second run refused; summary and exit codes |
| `test_remove.sh` (not in the catalog) | Removed by ID, `--purge` with the recorded paths, notice in the plan, a leftover folder's hooks not run, `script` refused with its entry kept |
| `test_remove.sh` (purge) | Placeholders, `module.conf` wins over a different recorded path, unsafe recorded path refused, nothing deleted without `--purge`, a question added to `PACKAGE` after the install |
| `test_contract.sh` | New cases: a `PURGE_PATH` that is absolute, has `..`, or names a shared folder or everything in it |

## Decisions

- **D23:** `PURGE_PATH` (repeatable, relative to `$HOME`, globs allowed) replaces v1's `purge_home_paths` calls.
- **D64:** `mp remove` also accepts the ID of a recorded module that left the catalog, except for the `script` strategy.
  The registry lists what was created (D15), so software never becomes impossible to remove with `mp`.
- **D65:** The registry keeps a copy of the module's `PURGE_PATH` values, used only by `--purge` and only when the
  module is no longer in the catalog. Hooks are not copied: they are code that depends on `lib.sh` and the current
  libraries.
- **D90:** `mp remove` stops before the confirmation when one target has a problem, as `mp install` does (D89). D24
  applies after the confirmation.
- **D91:** A target whose module is in the catalog but broken stops the run, instead of being treated as gone. Its hooks
  and purge paths may matter, and fixing or updating the catalog is easy. Only a missing `module.conf` counts as gone.
- **D92:** `PURGE_PATH` never leaves `$HOME`. Paths inside it are trusted, because they are reviewed with the catalog;
  answers are not, so only a `choice` can be a placeholder. System data needs sudo and care for each program, so it is
  left to `post-remove.sh`.
- **D93:** `--purge` deletes exactly the paths that the user confirmed. Expanding the globs again after the removal
  could delete something that was never shown.
- **D94:** `--purge` also purges a recorded package that was removed with APT before. Its configuration files are what
  the user asked to delete.
- **D95:** Remove hooks must be repeatable, and there is no `--force` that ignores a failing one. A hook that fails has
  usually left something behind, which `mp` would then forget.
- **D96:** `mp` never runs `autoremove`, which could remove packages that `mp` did not install, and only suggests it. A
  module lists the packages that hold the software in `PACKAGE`, not a metapackage: removing that would leave the
  software installed, without its repository.
- **D97:** No `apt-get update` after a removal. APT ignores the package lists of a source that is gone, and the next
  update deletes them.

## Design changes

Applied to `docs/v2-design.md` and `CLAUDE.md`: recorded modules that left the catalog (D64). Applied to
`docs/v2-design.md`: `PURGE_PATH` in the registry (D65).

Also applied:

- `docs/v2-design.md`: a "Remove flow" beside "Install flow" (D90, D93, D97); placeholders in `PURGE_PATH` and data
  outside `$HOME` (D92); repeatable remove hooks (D95); shared packages and no `autoremove` (D96); `purge` in the
  list of `lib/core/`, also in `CLAUDE.md`.

Applied to later specs: the message that refuses a `script` module that left the catalog (04b); v1's `remove_data_dir`
as `post-remove.sh` (D92) and no metapackages in `PACKAGE` (D96) in 05.

## Open questions

None.
