# 03f: Install Folders, Links and `STRATEGY=binary`

Status: Implemented. Branch: `v2/03f-binary`. Depends on 03e.

## Goal

Install software as files of the user: one folder per module, linked into the bin folder, and put back when a later step
fails. Single binaries are the first strategy that uses it.

## Scope

In scope:

- `lib/integrate/`: `tree.sh`, `link.sh`; `lib/strategy/binary.sh`.
- `registry.sh`: the keys `INSTALL_PATH` and `LINK` (repeatable); `registry_install_dir` and `registry_check_path`.
  `hooks.sh`: `hook_env` uses the first for `MP_INSTALL_DIR` (D130).
- `strategy.sh`: `strategy_commit`; removal of recorded files for every strategy.
- `schema.sh` and `module.sh`: `binary` refuses `ASSET_EXTRA` (D131); the format of `BIN_NAME`.
- `cmd/install.sh`, `cmd/upgrade.sh`: Ctrl-C around the undo and the registry (D132), `strategy_commit`. These and
  `cmd/remove.sh`: sudo only when needed (D102).
- `docs/schema.md`: the status of `binary`, the format of `BIN_NAME`, and `ASSET_EXTRA`. `docs/commands.md`: the
  strategies that can be installed, when `sudo` is asked for, what a failure and Ctrl-C put back, and the recorded
  install folder. `docs/hooks.md`: sudo, `MP_INSTALL_DIR`, and what a failed hook puts back. `cmd/help.sh` where it says
  the same.

Out of scope: archives, also those with a single program in them, desktop entries, and the check for a running program
(03g); `--global` (03h); a program that needs a second download, such as `oh-my-posh` with its themes, which uses
`script` (04b, 05).

## Design

### The install folder of a module (D130)

`registry_install_dir <id> <result_name>` fills the folder that holds `<id>`: the parent of the recorded `INSTALL_PATH`,
else `mp_install_dir`. Below, `<install dir>` is that folder. An upgrade and a reinstall therefore stay where the module
is, and `mp` warns when `MP_INSTALL_DIR` names another folder: to move a module, remove it and install it again.

`hook_env` sets `MP_INSTALL_DIR` from it, so a hook finds the files in every command. Links always go to the current
`MP_BIN_DIR`; a recorded link in another folder is dropped like one that the new version does not have any more.

### Checks before the confirmation

`strategy_check_install` calls `binary_check_install`, so `mp plan`, `mp install` and `mp upgrade` report these problems
before anything is downloaded (D89). `tree_place` and `link_bin` check the conflicts again, because files can change
while the confirmation waits.

- `tree_check <id>`: refuses an existing `<install dir>/<id>` that is not recorded for this module. It also gives the
  warning about `MP_INSTALL_DIR`.
- `link_check <id> <name>`: refuses an existing `<bin dir>/<name>`, unless it is a link that is recorded for this module
  and still points into its folder.
- `BIN_NAME`, after the placeholders are replaced, matches `^[A-Za-z0-9][A-Za-z0-9._+-]*$`. `module_load` checks a value
  without a placeholder, so the contract tests find it too.

Both errors name the path and say to delete it when it is not needed. That is also the way out after a crash in a first
install, which leaves a folder or a link that is not recorded: `mp` cannot tell it from one of the user, so it never
deletes it.

In `mp upgrade`, a module that fails here gets the detail `check` in the summary instead of `release`.

### Install folders: `tree.sh`

| Function | Behavior |
|---|---|
| `tree_stage <id> <work_dir> <result_name>` | Repairs what a crash left behind, creates an empty `<install dir>/.<id>.new`, and fills its path. Notes the path of the install folder in `<work_dir>/.tree/path` |
| `tree_place <id> <work_dir> <record_name>` | Renames an existing `<install dir>/<id>` to `.<id>.old`, then the new folder into place. Records `INSTALL_PATH` |
| `tree_undo <id> <work_dir>` | Puts the old folder back, see below |
| `tree_commit <id> <work_dir>` | Deletes the old folder |
| `tree_remove <id> <path>` | Deletes a recorded folder, and `.<id>.old` and `.<id>.new` beside it |

- The strategy prepares the complete new folder in the staging folder. Both renames stay on one file system, so a full
  disk or a failed copy never harms the installed version.
- **Repair:** `.<id>.old` is renamed back when `<id>` is missing, else deleted. `.<id>.new` is deleted.
- `registry_check_path` accepts only an absolute path whose last component is the module ID, so a damaged registry entry
  cannot name another folder. `registry_install_dir` and `tree_remove` call it. A folder that is already gone is not an
  error.

`tree_place` writes the marker `<work_dir>/.tree/placed` before the first rename. Without it, `tree_undo` deletes only a
`.<id>.new` that this run staged: a run that fails in the download never touches an `.<id>.old` of an earlier one. With
it, the folders tell how far `tree_place` came:

1. When `.<id>.new` is missing, the new folder is in place: rename `<id>` to `.<id>.new`.
2. When `<id>` is missing, rename `.<id>.old`, if there is one, to `<id>`.
3. Delete the marker, then `.<id>.new`.

An undo that was interrupted can therefore run again from the start, and the old version is back before anything is
deleted.

### Links: `link.sh`

| Function | Behavior |
|---|---|
| `link_prepare <id> <work_dir> <record_name>` | Saves the recorded links in `<work_dir>/.link/`, and removes `LINK` from the record. An upgrade starts with a copy of the old entry, so old links would stay in it |
| `link_bin <id> <target> <name> <work_dir> <record_name>` | Symlink `<bin dir>/<name>` to the target; creates the bin folder; adds to `LINK`. Notes the link in `.link/` first, with a copy of the one it replaces |
| `link_undo <id> <work_dir>` | Deletes the links that this run added and restores the replaced ones. Does nothing without notes, and can run twice |
| `link_commit <id> <work_dir>` | Deletes the saved links that this run did not write again, with `link_remove` |
| `link_remove <id> <path> <install_path>` | Deletes a recorded link when it still points into `install_path`. Anything else at that path is not from `mp`: it stays, with a warning |

- `link_remove` compares the text of the link and does not resolve it, so it also works when the folder is gone already.
  A link that is gone is not an error.
- A bin folder that is not on `PATH` is a warning, once per run. When `mp` has just created `~/.local/bin`, it says that
  the folder is on `PATH` only after a new login.

### Undo and commit (D103)

`strategy_undo` calls `link_undo`, then `tree_undo`, so a failing `post-install.sh`, a failed `registry_write` or Ctrl-C
puts back the old version with its links, in an install, a reinstall and an upgrade.

`strategy_commit <id> <work_dir>` calls `link_commit`, then `tree_commit`. It runs after the registry was written,
before the command deletes the download (03e). Its failure is only a warning, because the module is installed. It does
nothing for `package` and `deb`.

Two moments in `cmd/install.sh` and `cmd/upgrade.sh` change (D132):

- **During an undo:** the module in progress is cleared after `strategy_undo`, not before it. After Ctrl-C, the EXIT
  trap then runs the undo again and finishes it. This applies to `package` too, and `apt_repo_undo` can already run
  twice.
- **Around the registry:** Ctrl-C is ignored from just before `registry_write` until `strategy_commit` is done. The
  module in progress is cleared in between. Otherwise the undo could put the old files back under the new entry, or a
  dropped link could stay that nothing records any more. When `registry_write` fails, the normal trap is set again
  before the undo.

### Removal

The recorded keys `INSTALL_PATH` and `LINK` mean the same for every strategy. After its `case`, `strategy_remove`
deletes them for any strategy, links first, and `strategy_remove_plan` lists them (02h). 03g and 04b add keys here and
not in each strategy. Each step accepts that its work is already done. A damaged `INSTALL_PATH` is a problem before the
confirmation (D90).

### Strategy: `binary`

For a release whose asset is the program itself, and nothing else (D131).

| Action | Behavior |
|---|---|
| Install, upgrade, reinstall | One function for all three (D126): `tree_stage`, copy the asset to `<BIN_NAME>` in it with mode 755, `link_prepare`, `tree_place`, `link_bin`; record `VERSION` |
| Detect | The recorded `INSTALL_PATH` holds an executable file with the name of the recorded `LINK` |
| sudo | Not needed (D31) |

- Detection takes the name from the registry. `BIN_NAME` of the catalog may be another one by now, or the module may
  have left the catalog. When only the link is gone, the module is still installed; `mp install --force` restores the
  link.
- `ASSET_EXTRA` is not valid with `STRATEGY=binary`, in `schema_keys`. 04a refuses `EXTRA_URL` of `resolve.sh` the same
  way.
- `strategy_check_file` refuses an asset whose name ends like an archive, a package or a compressed file: `.tar`,
  `.tar.*`, `.tgz`, `.txz`, `.tbz2`, `.zip`, `.7z`, `.gz`, `.xz`, `.bz2`, `.zst`, `.deb` and `.rpm`. Otherwise `mp`
  would install it as the program.
- A running program does not stop an upgrade. Linux keeps its file until it ends, and the next start uses the new
  version (D133, 03g).

### When sudo is needed

Until this part, every strategy needed sudo, so `mp install`, `mp upgrade` and `mp remove` started it in every run. They
now start it only when one of these is true for a module that they are about to change (D102):

- `strategy_needs_sudo` (03c) says so for its strategy; for a removal, for the recorded one. It does for `package` and
  `deb`.
- It ships a hook that this command runs: `pre-install.sh` or `post-install.sh`, or `pre-remove.sh` or `post-remove.sh`.
  `docs/hooks.md` promises hooks that `sudo` does not ask for the password, and `mp` cannot know whether a hook uses it.

`installed.sh` does not count: it runs before the confirmation, without sudo. `mp upgrade` also starts sudo when it
updates old package lists (D120), which only a module with an APT source causes. The lock is always taken. The warning
of `--non-interactive` (D82) is about APT, so it is left out when no strategy needs sudo.

## Tests

| File | Covers |
|---|---|
| `test_tree.sh` | New and replaced folder, undo, commit; undo without the marker keeps an older `.<id>.old`; undo from each step of `tree_place`, and twice; foreign folder refused, by `tree_check` and `tree_place`; both leftovers of a crash, in an install and a removal; the recorded folder used and the warning; removal refused for another path |
| `test_link.sh` | New, replaced and dropped links; `LINK` holds only the new ones; undo, also twice; foreign file and link refused, by `link_check` and `link_bin`; changed link kept on removal; removal after the folder is gone; `PATH` warning |
| `test_binary.sh` | Install, detect, upgrade, reinstall, remove; detection with another `BIN_NAME` in the catalog, without the module in the catalog, and without the link; a `BIN_NAME` that is wrong after its placeholder is replaced; an archive and a compressed file refused |
| `test_registry.sh` | New cases: `INSTALL_PATH` and `LINK`; `registry_install_dir` with and without a recorded folder |
| `test_hooks.sh` | New case: `MP_INSTALL_DIR` is the recorded folder |
| `test_schema.sh`, `test_module.sh` | New cases: `ASSET_EXTRA` refused with `binary`; a `BIN_NAME` with `/`, with `..` and with a leading `-` |
| `test_strategy.sh` | New cases: `strategy_commit`, whose failure is a warning; recorded files removed and listed for every strategy. Changed cases: `binary` is supported |
| `test_install.sh`, `test_upgrade.sh` | New cases: a conflict stops before the confirmation; a failure after the files are in place restores the old version; Ctrl-C before the registry is written, during it, after it, and during an undo; `BIN_NAME` changes and the old link goes; `MP_INSTALL_DIR` changes and the module stays |
| `test_plan.sh` | New case: a conflict is reported |
| `test_install.sh`, `test_plan.sh`, `test_upgrade.sh`, `test_remove.sh` | New cases for a `binary` module with `HOLD=1` (03c): `mp install --force`, `mp plan --force` and `mp remove` refused before the confirmation; a plain `mp install` skips it, but is refused when its folder is gone, and `HOLD` stays recorded; `mp unhold` and then `mp remove` works without the folder; `mp upgrade` skips it; a hold set during the confirmation of `mp install --force`, `mp upgrade` and `mp remove` |
| `test_install.sh`, `test_upgrade.sh`, `test_remove.sh` | New cases: sudo not started for a `binary` module; started when it has a hook that runs, and when a `package` module is in the same run; a skipped module does not count |

## Decisions

- **D31:** Without `--global`, only APT operations use sudo; everything under `MP_INSTALL_DIR`, `MP_BIN_DIR` and
  `~/.local/share` is written as the user. Hooks may use it too (D102).
- **D102:** sudo starts only when a planned strategy needs it or a module ships a hook that will run, so a change to
  files in the home folder never asks for a password.
- **D103:** File strategies keep the old version until the registry is written, so any failure puts it back. For
  `package` and `deb` that is not possible: APT keeps no old version.
- **D130:** An upgrade and a reinstall use the recorded install folder, with a warning when `MP_INSTALL_DIR` names
  another one. Otherwise a variable that is missing in one shell would move the module and leave the old folder behind.
- **D131:** `binary` is only for a release whose single download is the program. A program inside an archive uses
  `archive`, and one that needs more downloads uses `script`. No module of v1 downloads a compressed single file.
- **D132:** Ctrl-C never leaves a half-finished undo, and never undoes a module that is recorded already.

## Design changes

Applied:

- To `docs/v2-design.md`: sudo only when needed in "Install flow", "Upgrade flow" and "Remove flow" (D102);
  `strategy_commit` after the registry in "Install flow" and "Upgrade flow"; the checks for conflicts before the
  confirmation; the recorded install folder in "Directories" (D130); `binary` without `ASSET_EXTRA` (D131).
- To `docs/hooks.md`: a module with a hook makes `mp` start sudo.

## Open questions

None.
