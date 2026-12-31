# 04b: Hook Records

Status: Implemented. Branch: `v2/04b-hook-records`. Depends on 03g.

## Goal

Let a hook record the files it creates, so `mp` deletes them after a failure and in `mp remove`. Let `module.conf` name
commands and a menu entry for every strategy with an install folder, also when `post-install.sh` creates their files.
`STRATEGY=script` is dropped (D145).

## Scope

In scope:

- `lib/core/files.sh`: the files of hooks: notes, undo, record, removal. `lib/core/hook-api.sh`: `mp_record_file`.
- `lib/strategy/entries.sh`: `BIN` and `DESKTOP_*`, moved out of `archive.sh`.
- `lib/strategy/archive.sh`, `binary.sh`, `lib/integrate/desktop.sh`, `lib/dispatch/strategy.sh`, `cmd/install.sh`,
  `cmd/upgrade.sh`, `cmd/remove.sh`.
- The registry key `FILE` (repeatable).
- `schema.sh`: `script` goes; `BIN` and `DESKTOP_*` for `archive`, `binary` and `git`; `DESKTOP_TERMINAL` (D152);
  `binary` accepts `ASSET_EXTRA` (D147); `BIN` replaces `BIN_NAME` (D155).

Out of scope: `STRATEGY=git` itself (04d); the modules that use this (05).

## Design

### No `STRATEGY=script` (D145)

No v1 module needs it:

| Module | Why it was planned as `script` | Instead |
|---|---|---|
| `oh-my-posh` | A program and an archive of themes | `binary` with `ASSET_EXTRA`; `post-install.sh` unpacks the themes |
| `sdkman` | Several downloads; it upgrades itself | `archive`; `post-install.sh` writes its configuration |
| `nerd-font` | Several fonts, each a download | One font (D148), so `archive` |

A vendor's own installer is never run. Its logic is taken out of it, as v1 did for `starship`, `sdkman` and
`oh-my-posh`, and expressed as a source, a strategy and hooks.

`strategy_install`, `strategy_upgrade` and `strategy_remove` therefore need no hook environment, every failed upgrade of
a file strategy is put back by `mp`, and `mp remove` works for every recorded module that left the catalog.

### Commands and menu entry (D149)

`BIN` and the `DESKTOP_*` keys have the same meaning for `archive`, `binary` and `git`. A hook has no function to create
a link or an entry: it creates the file, and `module.conf` names it.

```ini
# vault: post-install.sh writes the three wrappers
BIN="vault-wrapper:vault"
BIN="vault-init"
BIN="vault-unseal"
```

| When | What happens |
|---|---|
| Before the confirmation | Every link and the menu entry are checked for something else at their path, as for `archive` today (03g) |
| In the strategy | Without a `post-install.sh`, a missing file fails the module, for `archive` still in the staging folder. With one, it is accepted for now. The links and the entry are created, so a link may point to nothing until the hook has run |
| After `post-install.sh` | `strategy_finish` checks that every file exists and stays inside the install folder (D137), and makes the programs executable, except for `git` (04d, D154) |

- The entry is still written before the hook, so `post-install.sh` can append to it (03g).
- A hook that needs a command at once calls it by its path in the install folder.
- `binary` has no `BIN_NAME` any more: `BIN` is required, and its first line also names the downloaded file (D155). That
  path is a file name, as `BIN_NAME` was. Further lines may name files of the hook. `kafdrop` has `BIN="kafdrop"`; its
  hook renames the download to `kafdrop.jar` and writes the wrapper in its place.
- `binary_detect` checks the recorded folder, as `archive` does. Today it takes the name of the program from the first
  link, which may be that of a wrapper now.
- `DESKTOP_TERMINAL=1` writes `Terminal=true`, for a program that shows its output or asks in a terminal, such as
  `kafka` and `kafdrop` (D152). `module_load` refuses any other value. Without the key it stays `Terminal=false`.

`lib/strategy/entries.sh`:

| Function | Purpose |
|---|---|
| `entries_check <id> <config_name>` | `link_check` for each link, and `desktop_check` when there is a `DESKTOP_EXEC` |
| `entries_check_files <id> <config_name> <folder> [--before-hook]` | The check of the files, and `chmod a+x` of the programs. With `--before-hook`, a file may be missing when the module has a `post-install.sh` |
| `entries_install <id> <config_name> <work_dir> <record_name>` | `link_bin` for each link, and `desktop_install` |

A strategy still calls `link_prepare` and `desktop_prepare` itself, also when the module has no entry: an entry of the
old version would stay otherwise. `binary` calls only the first today. The helper that checks whether a path stays in a
folder moves from `archive.sh` to `tree.sh`, because both libraries need it.

### `mp_record_file <path>` (D150)

A hook calls it before it creates a file outside the install folder, or replaces its own from the last time.

| At the path | Result |
|---|---|
| Nothing | Noted; status 0 |
| A file that is recorded for this module, or was noted earlier in this run | Noted; status 0 |
| Anything else | A warning that names the path; not noted; status 1 |
| The call is not valid (see below) | An error; not noted; status 2 |

The hook decides what status 1 means:

```bash
source "$MP_LIB/core/hook-api.sh"

# google-chrome: the user's own file stays, and the installation goes on.
if mp_record_file /etc/default/google-chrome; then
    printf 'repo_add_once="false"\n' | sudo tee "$MP_SYSTEM_ROOT/etc/default/google-chrome" >/dev/null
fi

# firefox: the pin is required, so set -e ends the hook and the module fails.
mp_record_file /etc/apt/preferences.d/mozilla.pref
sudo install -D -m 644 -- "$MP_MODULE_DIR/mozilla.pref" "$MP_SYSTEM_ROOT/etc/apt/preferences.d/mozilla.pref"
```

- **Its own file is written again** in every upgrade and reinstall, so a correction in the catalog arrives. Changes that
  the user made to it are lost.
- **It works for every strategy**, in `pre-install.sh` and `post-install.sh`. `MP_ACTION` tells; in any other hook the
  call is not valid.
- **The path** is absolute, without `.` or `..` components, control characters, a `/` at the end, or both kinds of
  quotes (the registry could not hold it). It is not a folder; a link to one is allowed, such as that of `nerd-font`. A
  path in a folder that the user cannot look into is not valid, because nobody can tell what is there.
- **`MP_SYSTEM_ROOT`:** the hook records a system path without that prefix and writes to the path with it. A path in
  `$HOME` has none.

### Notes, undo and record (D151)

`mp_record_file` appends the path to `.files/written` in `MP_WORK_DIR`, before the hook changes anything. Descriptor 3
is only for `mp_set`: `mp` reads it after the hook, and after Ctrl-C it exits before that, so the undo would not know
the file.

| Function of `files.sh` | Purpose |
|---|---|
| `files_note` | The work of `mp_record_file` |
| `files_undo <id> <work_dir>` | Deletes the noted files that the registry entry does not have. Can run again after an interruption (D132) |
| `files_record <id> <work_dir> <record_name>` | Fills `FILE`: the recorded and the noted files that exist |
| `files_check_path <id> <path>` | The rules for the path, also for a damaged registry entry |
| `files_remove <id> <path>` | Deletes a recorded file. One that is gone is no error |

- A file in `$HOME` is deleted as the user, any other with `system_remove`.
- `strategy_finish <id> <config_name> <work_dir> <record_name>` runs after `post-install.sh`: `entries_check_files` for
  a strategy with an install folder, then `files_record` for every strategy. The commands call it; a failure is one of
  the module, in the step `installed files`.
- A recorded file that the hook does not name any more stays recorded as long as it exists, so `mp remove` deletes it.
- `strategy_undo` calls `files_undo` for every strategy, also for `package` and `deb`. The order is links, menu entry,
  files, install folder.
- After a failed upgrade, a file that was recorded before keeps what the hook wrote. The next upgrade writes it again.
- After a power cut, a new file can stay without a record. The next run then gets status 1, with a warning that names
  it.

### Removal (D104)

`strategy_remove` deletes `FILE` after the strategy, for every strategy, in the order of the undo. The remove plan has a
row `file` for each.

`mp remove` starts sudo also for a recorded `FILE` outside `$HOME`, without a remove hook and for a module that left the
catalog (D102).

### `ASSET_EXTRA` with `binary` (D147)

The program is `ASSET`. The extra files stay in `MP_DOWNLOAD_DIR`, where `post-install.sh` finds them. What it unpacks
into the install folder is replaced and put back with it.

### Users

| Feature | v1 modules |
|---|---|
| `BIN` for a wrapper that the hook writes | `consul`, `vault`, `kafka`, `kafdrop`, `tlp-ui` |
| `BIN` with `git` | `meld`, `tlp-ui`, `system-toolkit` |
| Menu entry with `git` or `binary`, or for a file of the hook | `meld`, `tlp-ui`, `kafka`, `kafdrop` |
| `DESKTOP_TERMINAL` | `kafka`, `kafdrop` |
| `mp_record_file` | `firefox`, `google-chrome`, `microsoft-edge`; `nerd-font` for its font link; `onedrive-gui` for a menu entry that its hook writes itself, because a `pipx` module has no install folder |

## Tests

| File | Covers |
|---|---|
| `test_files.sh` | Notes, undo twice, record, removal; in home and in a system folder; a recorded file that is gone; a damaged path |
| `test_hook_api.sh` | New cases: each status of `mp_record_file`; its own file again; a link to a folder; each path that is not valid; a hook that is not an install hook |
| `test_entries.sh` | `BIN` and the menu entry; a missing file with and without `--before-hook`; a path that leaves the folder |
| `test_archive.sh`, `test_binary.sh` | New cases: a file that only the hook creates; one that the hook does not create; the first `BIN` with a link name; a download that the hook replaces with a wrapper; a menu entry with `binary`, and one that the new version does not have. Changed case: detection of `binary` |
| `test_desktop.sh` | New case: `DESKTOP_TERMINAL` |
| `test_strategy.sh` | New cases: `FILE` removed and undone for every strategy; the cases of `script` go |
| `test_install.sh`, `test_upgrade.sh` | New cases: a file of a `package` and of an `archive` module; a new file gone after a failure and after Ctrl-C in the hook, a recorded one kept; the file of a user untouched; extra files of a `binary` module |
| `test_remove.sh` | New cases: the plan with files; sudo for a system file only; a module that left the catalog |
| `test_registry.sh` | New case: `FILE` repeats |
| `test_schema.sh`, `test_module.sh`, `test_contract.sh` | `script` is unknown; `binary` with `ASSET_EXTRA`; the keys of `binary` and `git`; a wrong `DESKTOP_TERMINAL` |

## Decisions

- **D39:** Hooks record what they create through `hook-api.sh`; records are committed to the registry only when the
  module succeeds.
- **D104:** Recorded files, links, desktop entries and the install folder are removed by one step for every strategy, so
  a hook's files never depend on the strategy that the module uses.
- **D105:** `mp_record_path` accepts only the module's own install folder. Superseded by D145: only `script` needed
  `mp_record_path` and `mp_record_version`, because every other strategy records both itself.
- **D145:** There is no `STRATEGY=script`. No module needs it, and it would be an exception in every command: `mp` could
  not put back a failed upgrade, nor remove a module that left the catalog. It can be added with the first module that
  no other strategy fits.
- **D146:** A hook names a link or menu entry with `mp_record_link` or `mp_record_desktop`, and `mp` creates it after
  the hook. Superseded by D149.
- **D147:** `binary` accepts `ASSET_EXTRA`. This replaces the part of D131 that refused it, whose reason was that
  `script` covers a program with more downloads.
- **D148:** `nerd-font` installs one font, not several as in v1. One font is one release file, which `archive` can
  install, upgrade and put back.
- **D149:** `module.conf` names every link and menu entry, for every strategy with an install folder, also for files
  that `post-install.sh` creates. There is one way to describe them, and a conflict is found before the confirmation.
  The cost: in a module with a `post-install.sh`, a missing file is found only after the hook, and the old version is
  put back. A module also cannot link files by a pattern, so `system-toolkit` lists its commands.
- **D150:** `mp_record_file` itself refuses a path where something exists that `mp` did not record for the module. A
  check in each hook could be forgotten, and `mp remove` would then delete a file of the user. The hook gets a status
  instead of a failure, because some files are required and others are not.
- **D151:** A record is a note in the work folder, not a message to `mp`, because the undo needs it after Ctrl-C.
- **D152:** `DESKTOP_TERMINAL=1` is a key, because the programs of two modules cannot be used without a terminal.
- **D155:** `BIN` replaces `BIN_NAME`. Both named the command of a module, and only `kafdrop` would have needed them
  together. The cost: for `binary`, the order of the `BIN` lines matters.

## Design changes

- Applied to `docs/v2-design.md`: no `script` strategy; `mp_record_file`; `BIN` and `DESKTOP_*` for `archive`, `binary`
  and `git`; `DESKTOP_TERMINAL`; `binary` with `ASSET_EXTRA` and without `BIN_NAME`; `fonts` removed from
  `lib/integrate/`.
- Applied to `CLAUDE.md` and `lib/README.md`: no `script` strategy and no `fonts`.
- Applied to `04d-git.md` and `05-catalog-port.md`: `BIN`, `DESKTOP_*` and `mp_record_file` in place of `script` and the
  functions of D146.

With the implementation: `docs/schema.md`, `docs/hooks.md` and `modules/README.md` lose `script`; `docs/schema.md` gets
the keys and `docs/hooks.md` gets `mp_record_file`; `lib/README.md`.

## Open questions

None.
