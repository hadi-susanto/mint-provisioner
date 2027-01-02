# 04d: Git Checkouts

Status: Implemented. Branch: `v2/04d-git`. Depends on 04b and 04c.

## Goal

Install software that runs from, or is built in, a checkout of its repository. With this part every v1 module can be
expressed in v2.

## Scope

In scope:

- `lib/strategy/git.sh`: `STRATEGY=git`.
- `lib/pkg/git.sh`: `git_checkout`.
- `lib/dispatch/source.sh`: `source_resolve` and `source_download` for a `git` module without `PIP_PACKAGE`.
- `lib/core/schema.sh`: `REQUIRES_PACKAGE` for the strategy `git`; `SHALLOW` goes (D165).
- `lib/dispatch/strategy.sh`: the new strategy. `strategy_check` goes, also from `plan.sh`: every strategy exists now,
  and `module_load` refuses unknown ones. `registry_load` refuses an entry with an unknown strategy, because
  `strategy_detect` would otherwise call it installed.

Out of scope: finding the latest version, which exists (04c); Git submodules, until a module needs them; the modules
(05).

## Design

### Keys

- `SOURCE=git` (04c) has the repository, and what to follow: `RELEASE_TAG`, `BRANCH`, or the default branch. The
  strategy has no key of its own.
- `BIN` and `DESKTOP_*` (04b) name the commands and the menu entry, also for files that `post-install.sh` builds or
  writes. They work as for `archive`, and `mp` makes the programs executable.
- `REQUIRES_PACKAGE` (04c, D159) names the APT packages that the build or the program needs, such as those of GTK for
  `meld`.
- A Python application that pip cannot install, because its project has no packaging, uses this strategy too. It runs
  with the Python of the system, and `REQUIRES_PACKAGE` names its Python packages, such as `python3-gi`.

### Version

`mp outdated` and `mp upgrade` need no checkout: `git ls-remote` gives the latest tag or commit (04c), and `mp` compares
it with the recorded `VERSION`.

`source_resolve` keeps what it found in `SOURCE_RELEASE`, with the new key `REF`: `refs/tags/<tag>`, or the commit of
the branch (D166). `source_download` downloads nothing and fills `VERSION` and `REF` in the config. `MP_DOWNLOAD_DIR`
is empty.

### `git_checkout <id> <url> <ref> <folder>`

Fills an empty folder with one commit of a repository:

1. `git init`
2. `git fetch --depth 1 <url> <ref>`
3. `git checkout --detach FETCH_HEAD`

Returns 1 when a step fails (logged; Git says why). Every command runs:

- without `GIT_DIR`, `GIT_WORK_TREE`, `GIT_INDEX_FILE`, `GIT_OBJECT_DIRECTORY` and `GIT_COMMON_DIR` (D167);
- with `core.hooksPath=/dev/null`, so that no Git hook of the user runs in the checkout;
- with `GIT_TERMINAL_PROMPT=0`, `GIT_ASKPASS=true` and an empty stdin, so it never asks (04c);
- with `http.lowSpeedLimit=1000` and `http.lowSpeedTime=60`: a server that stalls for a minute is an error. There is no
  limit for the whole download, because a large repository may take long.

Their output goes to stderr.

### Strategy

`git.sh` has `git_check_install`, `git_install` and `git_detect`. Everything else is what `lib/dispatch/strategy.sh`
does for every strategy with an install folder.

`git_check_install` runs before the confirmation, and every check runs: `dpkg_require` when `REQUIRES_PACKAGE` is set,
`tree_check` and `entries_check`. A missing `git` is found by `source_resolve`, also before the confirmation (D37, D89).

`git_install`, for an install, an upgrade and a reinstall:

1. `tree_stage`, then `git_checkout` into the staging folder.
2. `entries_check_files --before-hook`.
3. `link_prepare`, `desktop_prepare`, `tree_place`, `entries_install`, and `VERSION` in the record.

Then `post-install.sh` builds what the module needs, in the final folder, and `strategy_finish` checks the files.

| Action | Behavior |
|---|---|
| Undo | `tree_undo`, `link_undo`, `desktop_undo`: the old checkout is renamed back, with everything that was built in it. No network |
| Detect | The recorded folder exists |
| Hold | `HOLD=1` in the registry entry |
| Remove | The recorded links, menu entry, files and folder |

- sudo is needed only for hooks (D102).

What the user notices, for `docs/commands.md`:

- An upgrade replaces the install folder. Changes that the user made there are lost, local commits included (D165).
- A running application is not noticed when an interpreter of the system runs it, such as Python (03g). It may fail when
  it loads another file after the upgrade.

## Tests

The setup of `test_git.sh`, with the real `git` and a bare repository in the sandbox, moves to the harness as
`use_repository`, because `test_git_strategy.sh` and the tests of the commands need it too. `publish_program` pushes a
version to it.

| File | Covers |
|---|---|
| `test_git.sh` | `git_checkout`: a tag, also with a branch of the same name; a commit that is not the latest one any more; only one commit is fetched; an unknown ref; `GIT_DIR` and `GIT_WORK_TREE` of another repository, which stays as it was; a Git hook of the user does not run; no prompt; the limit for a server that stalls |
| `test_git_strategy.sh` | Install, upgrade and reinstall; upgrade after a force-push, a new URL, and a change between a branch and tags; changed files of the user are replaced; `BIN` and a menu entry, also with a file of the hook; a program that is not executable; a missing `REQUIRES_PACKAGE`; undo after a failure of Git and of the hook, with the old folder, its built files and the links as before; detection; no sudo |
| `test_source.sh` | New cases: `git` with the strategy `git`: `REF` for a tag and for a branch, no `aria2c`; `REF` of an earlier call is reset |
| `test_schema.sh`, `test_module.sh`, `test_contract.sh` | `SHALLOW` is unknown; `REQUIRES_PACKAGE` with the strategy `git` |
| `test_registry.sh` | An unknown strategy in an entry |
| `test_strategy.sh`, `test_plan.sh`, `test_detect.sh`, `test_remove.sh` | The cases for a strategy that is not supported yet go, or use an unknown one in the registry |
| `test_install.sh`, `test_upgrade.sh`, `test_remove.sh` | New cases: a `git` module from start to end; `MP_VERSION` in the hooks is the installed commit, also when a newer one was pushed after the lookup; Ctrl-C during the fetch |

## Decisions

- **D38:** git upgrades roll back to the previous commit when the rebuild fails (v1's `git_restore_commit`). Superseded
  by D165.
- **D154:** `mp` does not make the programs of a checkout executable. Git tracks that mode, so the change would count as
  an edit, and every later upgrade would be refused. Superseded by D165.
- **D165:** Every version is a new checkout in the staging folder, always with `--depth 1`. Upgrading in place would
  fail for good after a force-push or when a hook changes a tracked file, and `git reset` does not put back what was
  built. The folder belongs to `mp`, as for `archive`, so changes of the user there are replaced without a check. The
  cost: each upgrade fetches all files again, 2 to 9 MB for the three modules of v1, and builds everything again.
- **D166:** `mp` fetches a full ref or a commit, never a short name. The commit of a branch is the one that the user
  confirmed (D101), also when a newer one was pushed since, and `MP_VERSION` is right in the hooks. `git clone --branch`
  would take a branch instead of a tag with the same name. The cost: the server has to allow fetching a commit, as
  GitHub and GitLab do.
- **D167:** `git_checkout` unsets the variables that name another repository. With `GIT_DIR`, Git would ignore the
  staging folder and change the repository of the user. Unsetting them affects only the Git commands of `mp` and not the
  shell of the user, so there is nothing to confirm: refusing to run without `--force` would only cost a second try.

## Design changes

Applied to `docs/v2-design.md`: no `SHALLOW`; an upgrade is a new checkout.

With the implementation: `docs/schema.md`, whose notes on phases go too, and `docs/commands.md`.

## Open questions

None.
