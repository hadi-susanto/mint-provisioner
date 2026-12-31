# 04c: Python Applications in Virtual Environments

Status: Implemented. Branch: `v2/04c-venv`. Depends on 04b.

## Goal

Install Python applications from PyPI or a Git repository, each in a virtual environment of its own. That environment is
the install folder of the module, so undo, links, menu entry and removal are those of `archive` and `binary`. pipx is
not used (D156).

## Scope

In scope:

- `lib/fetch/pypi.sh`: `SOURCE=pypi`.
- `lib/pkg/git.sh`: `SOURCE=git`, with the new key `RELEASE_TAG` (D162). 04d adds the clone.
- `lib/strategy/venv.sh`: `STRATEGY=venv`, for `pypi` and `git` (D161).
- `lib/pkg/dpkg.sh`: `dpkg_require`, for the key `REQUIRES_PACKAGE` (D159).
- `schema.sh`: `venv` replaces `pipx`; `PIP_PACKAGE` replaces the `PIPX_*` keys; `RELEASE_TAG`; `SHALLOW`
  moves from the source `git` to the strategy `git`, because pip makes its own clone.
- `lib/dispatch/source.sh`, `lib/dispatch/strategy.sh`. `source_check` goes, because every source exists now.

Out of scope: `STRATEGY=git`, and `REQUIRES_PACKAGE` for it (04d); `venv` with `external`, until a module needs it; the
modules (05).

## Design

### Keys

```ini
SOURCE=pypi
STRATEGY=venv
PIP_PACKAGE="openconnect-saml[gui]"
BIN="bin/openconnect-saml"
REQUIRES_PACKAGE="openconnect"
REQUIRES_PACKAGE="libxcb-cursor0"
```

| Key | Required | Repeatable | Meaning |
|---|---|---|---|
| `PIP_PACKAGE` | yes | yes | Python package, with extras in brackets when needed. The first line is the application, whose version is that of the module. Further lines are installed with it, in the version that pip chooses (D158) |
| `BIN` | yes | yes | As for `archive` (04b): the commands are in `bin/` |
| `DESKTOP_*` | | | As for `archive` (04b) |
| `REQUIRES_PACKAGE` | | yes | APT package that must be installed already |

- `PIP_PACKAGE` is a name, optionally with extras: letters, digits, `.`, `_` and `-`, starting and ending with a letter
  or digit, then `[<extra>,...]`. No version, URL, option or placeholder: `mp outdated` looks the first one up without
  answers, as for `REPOSITORY`. `module_load` checks it.

### `SOURCE=git`

```ini
SOURCE=git
REPOSITORY_URL="https://github.com/bpozdena/OneDriveGUI.git"
RELEASE_TAG="v{VERSION}"
STRATEGY=venv
PIP_PACKAGE="onedrive-gui"
BIN="bin/onedrive-gui"
```

| Key | Required | Meaning |
|---|---|---|
| `REPOSITORY_URL` | yes | Clone URL on any host, starting with `https://` |
| `RELEASE_TAG` | | Format of the release tags, with `{VERSION}` once: `v{VERSION}`, `tlpui-{VERSION}` |
| `BRANCH` | | Branch to follow. Not valid together with `RELEASE_TAG` |

| Set | Follows | `VERSION` |
|---|---|---|
| `RELEASE_TAG` | The highest tag of that format | What `{VERSION}` stands for, such as `2.4.0` |
| `BRANCH` | That branch | Its latest commit |
| Neither | The default branch of the repository | Its latest commit |

- `{VERSION}` stands for numbers with dots between them, and nothing else. A pre-release such as `v2.4.0RC1` is
  therefore skipped; Git sorts it above `v2.4.0`.
- The three keys have no other placeholder, because `mp outdated` reads them without answers. `RELEASE_TAG` and `BRANCH`
  hold only letters, digits, `.`, `_`, `+`, `/` and `-`, and do not start with `-`. `module_load` checks all of it.
- `questions.sh` allows `{VERSION}` in `RELEASE_TAG`, as in the asset keys.

| Function of `git.sh` | Purpose |
|---|---|
| `git_latest_tag <id> <url> <format> <result_name>` | `git ls-remote --tags --refs --sort=-v:refname`; the first tag that fits, as `VERSION` and `TAG` in an associative array. None is an error that names the format |
| `git_latest_commit <id> <url> <branch> <result_name>` | `git ls-remote` of `refs/heads/<branch>`, or of `HEAD` without a branch. A branch that does not exist is an error |

- Both run in a worker for `mp outdated` (03d), so they must neither ask nor hang: `GIT_TERMINAL_PROMPT=0`, because
  GitHub asks for a login when a repository does not exist, `GIT_ASKPASS=true` against a window that
  asks, an empty stdin, and `timeout --foreground 20`, so that Ctrl-C still reaches Git.
- They use no API, so there is no token and no limit as in 03d.
- A missing `git` is an error, in `mp install` and `mp upgrade` before the confirmation (D37, D89).

### Version and requirement

`pypi_latest_version <name> <result_name>` reads `info.version` from `https://pypi.org/pypi/<name>/json`, with
`http_get_json`. The name is the first `PIP_PACKAGE` without its extras. A version with other characters than letters,
digits, `.`, `!`, `+`, `_` and `-` is refused.

`source_resolve` finds the version before the confirmation, and with it what pip gets as the application:

| `SOURCE` | Requirement |
|---|---|
| `pypi` | `<package>==<version>` |
| `git` | `<package> @ git+<REPOSITORY_URL>@<tag or commit>` |

- For a branch, pip gets the commit and not the name, so it installs what the user confirmed (D101).
- `SOURCE_RELEASE` gets the key `REQUIREMENT` and no `URL`. `source_download` then downloads nothing and fills
  `VERSION` and `REQUIREMENT` in the config, so `venv.sh` does not know the sources. `MP_DOWNLOAD_DIR` is empty.
- `aria2c` is not needed, so `source_resolve` does not check it for `pypi` and `git`.
- pip checks the files of PyPI against the checksums there. A repository has none: `mp` relies on HTTPS and its host.
  pip builds the application, so the project needs a `pyproject.toml` or a `setup.py`.
- `source_has_files` is renamed to `source_needs_resolve`, because `pypi` and `git` have no files. Its answer stays the
  same: no for `native`, `ppa` and `apt`.

### Strategy

`venv.sh` has `venv_check_install`, `venv_install` and `venv_detect`. Everything else is what `lib/dispatch/strategy.sh`
does for every strategy with an install folder.

`venv_check_install` runs before the confirmation, and every check runs:

1. `dpkg_require` for `python3-venv` and each `REQUIRES_PACKAGE`.
2. `tree_check` and `entries_check`.

`venv_install`, for an install, an upgrade and a reinstall:

1. `tree_stage`, `link_prepare`, `desktop_prepare`, then `tree_place` with the empty folder: the old version now lies
   beside it (D157).
2. `/usr/bin/python3 -I -m venv <folder>` (D160).
3. `<folder>/bin/python -I -m pip install --no-input --disable-pip-version-check <requirement> <further packages>`: one
   call, so pip finds versions that fit together.
4. `entries_check_files --before-hook`, `entries_install`, and `VERSION` in the record.

- With `-I`, Python does not take a module from the current folder of the user, such as a `pip.py`.
- Both commands run as the user, without `PYTHONPATH` and `PYTHONHOME`, with `PIP_USER=0`, `GIT_TERMINAL_PROMPT=0`,
  `GIT_ASKPASS=true` and an empty stdin. A `pip.conf` with `user = true` would fail otherwise. The rest of it counts,
  such as a mirror. Their output goes to stderr.
- `/usr/bin/python3` goes through `mp_system_path`, so that the tests can put a mock there.
- `strategy_finish` checks the files after `post-install.sh`, as for `archive` and `binary`.
- sudo is needed only for hooks (D102).

| Action | Behavior |
|---|---|
| Undo | `tree_undo`, `link_undo`, `desktop_undo`: the old environment is renamed back. No network |
| Detect | The recorded folder exists, and it was built for the Python of the system (D160) |
| Hold | `HOLD=1` in the registry entry |
| Remove | The recorded links, menu entry, files and folder |

What the user notices, for `docs/commands.md`:

- During an upgrade the command is missing until pip is done.
- A running application is not noticed, because its program is the Python of the system (03g). It may fail when it loads
  another file after the upgrade.
- When the application needs a newer Python than the system has, pip says so and the module fails. An installed version
  stays.
- After a power cut during pip, the folder is incomplete and the old version is lost with the next run. The registry
  still has the old version, so `mp upgrade` builds the folder again.

### `dpkg_require <id> <package>...`

Returns 1 when a package is not installed. The error names all of them in one command:

```
[openconnect-saml] needs more packages; install them with: sudo apt-get install python3-venv openconnect
```

`mp` does not record them, and `mp remove` leaves them. They were installed by name, so `apt-get autoremove` leaves them
too.

## Tests

New mock: `tests/mocks/python`, which `mock_python` puts into the system root of the sandbox. `-m venv` creates
`bin/python` and `lib/python3.<n>`; that `bin/python` records its arguments and creates the commands that the test
names. The mock of `pipx` in the harness goes.

The tests of `git.sh` use the real `git` and a bare repository in the sandbox. Its `~/.gitconfig` replaces the
`https://` URL with that folder (`url.<folder>.insteadOf`), and `GIT_CONFIG_NOSYSTEM` is set.

| File | Covers |
|---|---|
| `test_pypi.sh` | The version; an unknown package; a reply without a version; a version that is not valid |
| `test_git.sh` | The highest tag, also `1.10.0` above `1.9.0`; a pre-release skipped; another format; no tag that fits; the commit of a branch and of the default branch; an unknown branch and repository; no prompt; the timeout; missing `git` |
| `test_venv.sh` | Install with further packages and extras; the arguments and environment of both commands; upgrade; undo after a failure of `venv`, of pip and of the hook, with the old folder and links as before; a missing command; `BIN` and a menu entry with a file of the hook; detection, also after a new Python release; no sudo |
| `test_dpkg.sh` | `dpkg_require`: none missing, several missing in one message |
| `test_source.sh` | New cases: `pypi` and `git` with `venv`: the version for `mp outdated`, the requirement for a tag and for a branch, no `aria2c`. The cases for a source that does not exist yet go |
| `test_schema.sh`, `test_module.sh`, `test_contract.sh` | `pipx` is unknown; the keys of `venv` with both sources; `github` with `venv` is refused; `SHALLOW` only with the strategy `git`; `RELEASE_TAG` with `BRANCH`; each `PIP_PACKAGE`, `RELEASE_TAG` and `BRANCH` that is not valid |
| `test_install.sh`, `test_upgrade.sh`, `test_remove.sh` | New cases: a `venv` module from start to end; a missing package stops the run before the confirmation; Ctrl-C during pip |
| `test_strategy.sh`, `test_plan.sh`, `test_detect.sh`, `test_remove.sh` | Changed cases: `git` instead of `pipx` where a test needs a strategy that is not supported yet |

## Decisions

- **D36:** pipx upgrades reinstall the exact version with `--force` and re-apply injections, instead of `pipx upgrade`,
  so the recorded version is always the installed one. Superseded by D156.
- **D37:** `mp` never installs a module's prerequisite on its own; a missing tool fails the module with a hint.
- **D156:** `STRATEGY=venv` replaces `pipx`: each application has its own environment in `MP_INSTALL_DIR/<id>`. pipx
  has one home for all applications and its own links, so `mp` could neither put back a failed upgrade nor protect a
  file of the user: in pipx 1.4.3 (Ubuntu 24.04), `install --force` changes the existing environment and replaces
  whatever has the place of a link. The cost: a copy of pip in each environment, 16 MB with the environment itself.
- **D157:** The environment is built in its final folder, not in the staging folder, because its scripts hold its
  absolute path and do not work after a rename. The old version is moved aside first, and comes back to the path it was
  built for. The cost: the command is missing while pip runs.
- **D158:** The first `PIP_PACKAGE` is the application, as the first `BIN` names the program of `binary` (D155). Further
  lines replace `PIPX_INJECT`. They have no version, because a fixed one would block upgrades of the application.
- **D159:** `REQUIRES_PACKAGE` names APT packages that the user has to install. Installing them would need sudo for a
  strategy that has no other use for it, and a removal could not tell whether they are still needed. There is no
  `REQUIRES` for modules, and no hook checks for another one: the application itself tells the user what it misses, as
  `onedrive-gui` does without the `onedrive` client.
- **D160:** The environment uses `/usr/bin/python3`, not the first one in `PATH`, which may be that of a version manager
  or of another active environment and disappear. After an upgrade of the distribution to a new Python release, its
  packages are not found any more. `venv_detect` therefore checks that `lib/<name>` exists, where `<name>` is that of
  the program behind `/usr/bin/python3`, such as `python3.12`. Without it the module counts as not installed, and
  `mp install <id>` builds it again.
- **D161:** `venv` takes its repositories from `SOURCE=git`, not from `github`. pip needs a repository and a tag, never
  an asset, so `ASSET`, which `github` requires, would need an exception. `git` works with every host. The cost: `mp`
  takes the highest tag, not the release that the maintainer marked as the latest.
- **D162:** Tags and branches have a key each. A tag stays as it is, so its name gives the version; a branch moves, so
  only the commit tells what is installed. One key for both would have to guess, and a tag and a branch can have the
  same name. `RELEASE_TAG` is a format and not a glob, because `v*` would also match pre-releases. The cost: when a
  project changes the format, `mp` finds no newer version until the module is corrected.

## Design changes

- Applied to `docs/v2-design.md`: `venv` in place of `pipx`; `PIP_PACKAGE`, `RELEASE_TAG` and `REQUIRES_PACKAGE`; no
  registry key `PIPX`; no dependencies between modules.
- Applied to `CLAUDE.md` and `lib/README.md`: the libraries.
- Applied to `01c-modules.md`: D49 is superseded.
- Applied to `03h-global.md`, `04d-git.md`, `05-catalog-port.md` and `07-later.md`: `venv` in place of `pipx`, and
  `REQUIRES_PACKAGE`.

With the implementation: `docs/schema.md`, because `test_schema.sh` compares it with `schema.sh`; `docs/commands.md`;
`docs/hooks.md`; the list of mocks in `CLAUDE.md` and `docs/v2-design.md`.

## Open questions

None.
