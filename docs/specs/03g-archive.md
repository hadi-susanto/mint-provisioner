# 03g: Desktop Entries and `STRATEGY=archive`

Status: Implemented. Branch: `v2/03g-archive`. Depends on 03f.

## Goal

Install software published as an archive, with its commands and its menu entry.

## Scope

In scope:

- `lib/integrate/desktop.sh`, `lib/strategy/archive.sh`.
- `tree.sh`: `tree_find_running` and `tree_check_running`. `paths.sh`: `mp_applications_dir`.
- `registry.sh`: the key `DESKTOP`, which does not repeat.
- `schema.sh`: the keys `DESKTOP_ARG` (repeatable) and `UPGRADE_WHILE_RUNNING`.
- `dispatch/strategy.sh`: `archive` in each `case`; the desktop entry in undo, commit, removal and the remove plan;
  running programs in the remove plan.
- `cmd/remove.sh`: the confirmation while a program runs, and the row for `KEEP_PATH`. `cmd/help.sh` where it says the
  same.
- `docs/schema.md`: the status and the keys of `archive`. `docs/commands.md`: the strategies that can be installed and
  planned, what a failure puts back, running programs in `mp upgrade`, `mp install --force` and `mp remove`.
  `docs/hooks.md`: what a failed hook puts back.

Out of scope: `--global` (03h); records of hooks (04b), which a module needs whose command or menu entry starts a file
that its hook writes, such as `kafka`.

## Design

### Desktop entries: `desktop.sh`

The entry is `<applications dir>/mp-<id>.desktop` (D30). `mp_applications_dir` prints `applications` in `XDG_DATA_HOME`,
by default `~/.local/share/applications`.

| Function | Behavior |
|---|---|
| `desktop_check <id>` | Refuses an existing entry that is not recorded for this module |
| `desktop_prepare <id> <work_dir> <record_name>` | Notes the recorded entry in `<work_dir>/.desktop/`, and removes `DESKTOP` from the record, as `link_prepare` does for `LINK` |
| `desktop_install <id> <config_name> <work_dir> <record_name>` | Checks again, saves a copy of the entry that it replaces, writes the new one and records `DESKTOP` |
| `desktop_undo <id> <work_dir>` | Deletes the new entry or puts the old one back. Does nothing without notes, and can run twice |
| `desktop_commit <id> <work_dir>` | Deletes the recorded entry when this run did not write it again |
| `desktop_remove <id> <path>` | Deletes a recorded entry, but only a file named `mp-<id>.desktop`. One that is gone is not an error |
| `desktop_check_path <id> <path>` | Refuses a recorded path that does not end in `/mp-<id>.desktop`, so a damaged registry entry cannot name another file. `desktop_remove` calls it, and `strategy_remove_plan` before the confirmation (D90) |

The entry has `Type`, `Name` from `NAME`, `Comment` from `DESCRIPTION`, `Exec`, `Terminal=false`, and `Icon`,
`Categories` and `StartupWMClass` when the module has them. `Exec` and `Icon` are absolute paths in the install folder.

- **Arguments:** each `DESKTOP_ARG` is one argument of `Exec`, in order, and may contain spaces. `mp` quotes and escapes
  the program and the arguments as the Desktop Entry Specification requires, so the module never does.
- **Field codes:** `%f`, `%F`, `%u` and `%U` are field codes only when they are the whole argument. They are written
  without quotes. Any other `%` becomes `%%`.
- `update-desktop-database` is not run: it only indexes `MimeType`, which `mp` does not write.
- **Hooks may extend the entry:** `post-install.sh` runs after `mp` wrote it, so it can append keys that `mp` does not
  write, such as `MimeType` for `deadbeef` (05). Every upgrade writes a new entry and runs the hook again. Undo and
  removal go by the path, never by the content.

### Strategy: `archive`

| Key | Meaning |
|---|---|
| `ARCHIVE_ROOT` | Folder inside the archive to use as the install root; `*` is the single top-level folder. Without it, the whole archive |
| `BIN` (repeatable) | `<path in install>` or `<path>:<link name>` |
| `DESKTOP_EXEC`, `DESKTOP_ARG` (repeatable), `DESKTOP_ICON`, `DESKTOP_CATEGORIES`, `DESKTOP_WM_CLASS` | The desktop entry; none without `DESKTOP_EXEC` |
| `KEEP_PATH` (repeatable) | Relative to the install folder; copied from the old folder on upgrade and reinstall |
| `UPGRADE_WHILE_RUNNING` | `1` allows an upgrade and a reinstall while the program runs (D134) |

An archive that holds a single program uses this strategy too, with one `BIN` (D131).

**Before the confirmation**, `archive_check_install` calls `tree_check`, `link_check` for each `BIN`, `desktop_check`
when there is a `DESKTOP_EXEC`, and `tree_check_running`. `archive_check_file` reports a missing `unzip` for a `.zip`
file, like a missing `aria2c` (D37). It does not check any other name.

**Install, upgrade and reinstall** are one function (D126):

1. `tree_stage` (03f), then extract into the subfolder `.mp-extract` of the staging folder: `unzip` for a name that ends
   in `.zip`, `tar` for any other (D136). A failure, or nothing extracted, fails the module.
2. Find the root. `*` needs exactly one top-level entry, which is a folder. Any other `ARCHIVE_ROOT` must be a folder in
   the archive. Move what the root holds to the staging folder, delete `.mp-extract`, and set the mode of the staging
   folder to 755, because an archive can change it.
3. Check that each `BIN` and `DESKTOP_EXEC` is a file, and make it executable: a `.zip` file may have no modes. Check
   that `DESKTOP_ICON` is a file.
4. Copy the `KEEP_PATH` paths from the old folder. Each replaces what the new version has there. One that the old folder
   does not have is skipped.
5. `tree_check_running` again, `link_prepare`, `desktop_prepare`, `tree_place`, then the links and the desktop entry;
   record `VERSION`.

Steps 1 to 4 change only the staging folder, so an archive with a changed layout fails in the install step, with the old
version untouched.

**Paths (D137):** one helper checks each path of steps 2 to 4 where it is used: resolved with `realpath`, it must stay
inside the folder that it belongs to. This also covers a symlink that the archive ships. `module_load` does not check
these keys.

Detection needs the recorded folder. sudo is not needed (D31).

### Undo, commit and removal

`strategy_undo` runs `link_undo`, `desktop_undo`, then `tree_undo`. `strategy_commit` and `strategy_remove` use the same
order. As for links, removal deletes a recorded `DESKTOP` for every strategy, and the remove plan lists it.

### A running program in an upgrade (D133, D134)

`tree_find_running <path> <result_name>` lists the processes whose executable is in a folder, by name and process ID.

- It compares `/proc/*/exe` with the `realpath` of the folder, because `/proc` never shows a symlink such as an
  `~/.local/opt` on another disk.
- A working directory in the folder does not count, or an open terminal would block the upgrade.
- A program that the Java or Python of the system runs is not found, because its executable is somewhere else. Neither
  is a process of another user, whose executable cannot be read.

`tree_check_running <id>` refuses to replace the install folder while a program runs from it, and names the processes.
It runs before the confirmation (D89), and again just before `tree_place`, because the program may have been started
since. Both apply to `mp upgrade` and `mp install --force`. `UPGRADE_WHILE_RUNNING=1` skips both; without it, or with
any other value, the module is refused.

As for any problem before the confirmation, a plain `mp upgrade` fails only this module and goes on with the others
(D99).

### A running program in a removal (D135)

`strategy_remove_plan` calls `tree_find_running` for each recorded `INSTALL_PATH`, whatever the strategy, and adds a row
`running` for each process. When there is one, `mp remove` still asks only once, with another question:

| Run | Behavior |
|---|---|
| Normal | `Programs are running. Remove anyway?`; no is status 1, and nothing is removed |
| `--purge` | The same warning, and the word `PURGE` as before |
| `-y` | A warning names the modules, and the removal goes on |
| Nobody can be asked, without `-y` | Status 2, as before |

`UPGRADE_WHILE_RUNNING` does not matter here.

### `KEEP_PATH` in a removal

**Removal deletes the whole folder**, `KEEP_PATH` files included: that key protects them only on upgrade and reinstall.
`mp remove` reads the key from `module.conf` and shows a row for each path that exists. A module that left the catalog
has no such row. Data that must survive a plain `mp remove` does not belong in the install folder (05, D106).

## Tests

`tar` and `unzip` stay real on archives that the tests create. A running program is a copy of `sleep` in the install
folder.

| File | Covers |
|---|---|
| `test_desktop.sh` | File content; arguments with spaces, quotes and `%`; field codes; foreign file refused, by `desktop_check` and `desktop_install`; undo, also twice; commit deletes an entry that the new version does not have; undo and removal of an entry that a hook changed; removal, also of another file name; `XDG_DATA_HOME` |
| `test_archive.sh` | `.zip`, some `tar` formats and a name without an extension; a file that is no archive, and an empty one; `ARCHIVE_ROOT`, also `*` with several top-level entries and a missing folder; a `.zip` file without modes; the mode of the folder; `KEEP_PATH`, also missing in the old folder; paths that leave the folder, also through a symlink; missing `BIN` with the old version untouched; install, detect, upgrade, reinstall, remove, staging cleanup |
| `test_tree.sh` | New cases: `tree_find_running` with and without a symlinked folder; a working directory in it does not count |
| `test_strategy.sh` | New cases: `DESKTOP` in undo, commit, removal and the remove plan. Changed cases: `archive` is supported |
| `test_install.sh`, `test_upgrade.sh` | New cases: a running program refused before the confirmation and before the swap, and allowed with `UPGRADE_WHILE_RUNNING=1`; a new version without `DESKTOP_EXEC` |
| `test_remove.sh` | New cases: a running program with yes, no, `-y`, `--purge` and nobody to ask, also for a `binary` module; the `KEEP_PATH` row, and none without the module in the catalog |
| `test_registry.sh`, `test_schema.sh`, `test_paths.sh` | New cases: `DESKTOP`; the new keys; `mp_applications_dir` |
| `test_plan.sh` and others | Changed cases: `pipx` instead of `archive` where a test needs a strategy that is not supported yet |

## Decisions

- **D30:** Desktop entries are named `mp-<id>.desktop` and are per user (`~/.local/share/applications`), matching
  `~/.local/opt`, unless the module is global (D59).
- **D133:** Only `archive` refuses an upgrade while the program runs. It opens some of its many files only when it needs
  them, so the old process could load new files or miss one, and lose work. A `binary` is one file that is open already,
  and Linux keeps it until the program ends; refusing would only block upgrading `claude-code` from inside itself.
- **D134:** `UPGRADE_WHILE_RUNNING=1` lifts D133 for a module whose program does not need its other files later, such as
  `codex`, which could not be upgraded from inside itself otherwise. The module says so, because `mp` cannot tell: even
  an archive with a single program often holds a `README` and a license.
- **D135:** A removal asks instead of refusing. The user wants the program gone, and one question is enough to save open
  work first.
- **D136:** `tar` gets every file that is not a `.zip`. It finds the compression in the content and fails for a file
  that is no archive, so a list of formats would only refuse files that work, such as a download without an extension.
- **D137:** The paths of `archive` are checked once, in the staging folder. The catalog is reviewed, so a check of the
  values when a module loads would add little, but the content of an archive is not, and a placeholder can insert text
  of the user.

## Design changes

Applied:

- To `docs/v2-design.md`: `archive` desktop keys (`DESKTOP_EXEC`, `DESKTOP_ARG`, `DESKTOP_ICON`, `DESKTOP_CATEGORIES`,
  `DESKTOP_WM_CLASS`) replace `DESKTOP`; `ARCHIVE_ROOT=*`; `BIN` with `:<link name>`; `UPGRADE_WHILE_RUNNING`; `DESKTOP`
  in the registry does not repeat; a running program in "Upgrade flow" (D133, D134) and in "Remove flow" (D135).
- To `04a-external.md`: a `.zip` file needs a name that ends in `.zip`; `tar` needs no extension (D136).
- To `04b-script.md`: `mp_record_desktop` accepts arguments.
- To `05-catalog-port.md`: `--exec-args` becomes `DESKTOP_ARG`; the other options of v1 are dropped, and `deadbeef` gets
  its file associations and actions from `post-install.sh`.

## Open questions

None.
