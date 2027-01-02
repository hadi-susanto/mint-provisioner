# module.conf schema

Every module is a folder `modules/<id>/` with a `module.conf`. This page lists the keys `module.conf` may hold, per
`SOURCE` (where the latest version and the artifact come from) and `STRATEGY` (how the artifact is put on the system).
`lib/core/schema.sh` holds the same schema, and `tests/test_schema.sh` fails when this page and the schema disagree.

## Format

```ini
# modules/htop/module.conf
NAME=htop
DESCRIPTION="Interactive process viewer."
CATEGORY=tui
SOURCE=native
STRATEGY=package
PACKAGE=htop
```

- One `KEY=value`, `KEY="value"` or `KEY='value'` per line. Keys and `#` comments start in the first column, and
  nothing surrounds `=` (D48). Blank lines may hold spaces.
- The file is data: never sourced, no escapes, no variable expansion, no inline comments.
- A value is never empty (D47). Leave an optional key out instead of writing `KEY=`.
- A repeatable key repeats the line, one value per line. Never put a comma list in one value.
- `ALIAS`, `TAG`, `VENDOR` and `CATEGORY` use the ID format: lowercase letters, digits and `-`, starting with a letter
  or a digit (D5).
- No value contains a tab.
- A key that is not listed for the module's source and strategy is an error, and so is a missing required key.
- A value of a source or strategy key or `PURGE_PATH` may contain `{NAME}`, where `NAME` is a question in the module's
  `questions.json` (see [`questions.md`](questions.md)). The asset keys and `RELEASE_TAG` may
  contain `{VERSION}`. `{UBUNTU_CODENAME}` and `{UBUNTU_VERSION}` are the Ubuntu release of the system, also on Linux
  Mint, such as `noble` and `24.04`: in the asset keys, `REPO_URL`, `REPO_KEY_URL` and `REPO_SUITE` (D169). `{` has no
  other use.

## Common keys

Every module may use these, whatever its source and strategy.

| Key | Required | Repeatable | Meaning |
|---|---|---|---|
| `NAME` | yes | | Display name |
| `DESCRIPTION` | yes | | One sentence, shown by `mp list`, `mp info` and the catalog |
| `CATEGORY` | yes | | A category ID; `categories/<id>.conf` must exist |
| `TAG` | | yes | Free tag in the ID format, used by `mp list --tag` |
| `VENDOR` | | | Vendor in the ID format, used by `mp list --vendor` |
| `HOMEPAGE` | | | Project page, starting with `https://` |
| `ALIAS` | | yes | Extra name the resolver accepts; unique in the catalog and never another module's ID |
| `CLI` | | | Command the module provides, shown by `mp info` |
| `SOURCE` | yes | | One of the sources below |
| `STRATEGY` | yes | | One of the strategies below, valid with the source |
| `PURGE_PATH` | | yes | Path relative to `$HOME`, may end in a glob, deleted by `mp remove --purge`. See below |

`PURGE_PATH` never leaves the home folder, and names only files of this program (D92):

- An absolute path, and a `.` or `..` as a folder, are refused.
- A folder that many programs share, such as `.config` or `.local/share`, is refused by the contract tests, and so is
  everything in it (`.config/*`).
- Only a `choice` question can be a placeholder in it. An answer that the user types could be `*`.
- Data outside the home folder is deleted by [`post-remove.sh`](hooks.md#remove-hooks).

## Sources

`PACKAGE` names the packages that hold the software, one per line, and not a metapackage, which only depends on them.
`mp remove` removes what is listed and leaves dependencies alone (D96).

### `native`

Latest version: `apt-cache policy`. Packages from the distribution's own repositories.

| Key | Required | Repeatable | Meaning |
|---|---|---|---|
| `PACKAGE` | yes | yes | APT package name; every line is installed |

### `ppa`

Latest version: `apt-cache policy`, after adding the PPA. `mp` finds its signing key on Launchpad and
writes the same two files as for `apt`; `add-apt-repository` is not used.

| Key | Required | Repeatable | Meaning |
|---|---|---|---|
| `PPA` | yes | | Launchpad PPA as `owner/name`, without `ppa:` |
| `PACKAGE` | yes | yes | APT package name; every line is installed |

### `apt`

Latest version: `apt-cache policy`, after adding the repository. A third-party APT repository,
written as a deb822 `.sources` file with its key in `/etc/apt/keyrings/`.

| Key | Required | Repeatable | Meaning |
|---|---|---|---|
| `REPO_KEY_URL` | yes | | URL of the repository's signing key |
| `REPO_URL` | yes | | Repository URL |
| `REPO_SUITE` | yes | | Suite, such as `stable`; it ends in `/` for a flat repository |
| `REPO_COMPONENT` | | | Component, such as `main`, or several separated by spaces; required, except for a flat repository, which has none |
| `APT_SOURCE_NAME` | | | Name of the source file and its key, as `mp-<name>`, for modules with the same repository; the module ID by default. See below |
| `PACKAGE` | yes | yes | APT package name; every line is installed |

Two source files with the same repository and component make APT print warnings. So modules with the same repository share
one: they have the same `APT_SOURCE_NAME`, which may be the ID of one of them. That one then needs no such key, and does
not have to be installed. The file stays until the last of these modules is removed (D184). Their `REPO_*` keys must be
the same, or one module would overwrite the repository of another; a contract test checks it. Modules that use different
components of a repository each keep their own file.

### `github`

Latest version: the tag of the latest release, without a leading `v`. The asset keys may contain `{VERSION}`. A checksum
that GitHub publishes for an asset is used first, so most modules need no `SHA256_ASSET`.

| Key | Required | Repeatable | Meaning |
|---|---|---|---|
| `REPOSITORY` | yes | | Repository as `owner/name`; no placeholder |
| `ASSET` | yes | | Glob matching exactly one release asset, for amd64 |
| `ASSET_ARM64` | | | As `ASSET`, for arm64. Without it, the module cannot be installed there |
| `SHA256_ASSET` | | | Glob of the release asset with the SHA256 checksum: a list such as `SHA256SUMS`, or a file for `ASSET` alone. When it is set, a missing checksum fails the module |
| `SHA256_ASSET_ARM64` | | | As `SHA256_ASSET`, for arm64; only needed when `SHA256_ASSET` does not list `ASSET_ARM64` |
| `ASSET_EXTRA` | | yes | Glob of another release asset to download with `ASSET`, for the install hooks: they find it in `MP_DOWNLOAD_DIR` |

### `gitlab`

Latest version: the tag of the latest gitlab.com release, without a leading `v`. The asset keys may contain `{VERSION}`,
and are compared with the file name in the URL of each asset, not with its title.

| Key | Required | Repeatable | Meaning |
|---|---|---|---|
| `REPOSITORY` | yes | | Project path on gitlab.com, as `group/project`; no placeholder |
| `ASSET` | yes | | Glob matching exactly one release asset, for amd64 |
| `ASSET_ARM64` | | | As `ASSET`, for arm64. Without it, the module cannot be installed there |
| `SHA256_ASSET` | | | Glob of the release asset with the SHA256 checksum: a list such as `SHA256SUMS`, or a file for `ASSET` alone. When it is set, a missing checksum fails the module |
| `SHA256_ASSET_ARM64` | | | As `SHA256_ASSET`, for arm64; only needed when `SHA256_ASSET` does not list `ASSET_ARM64` |

### `external`

For vendors that publish somewhere else. The latest version, its URL and its checksum come from the shared resolver that
`RESOLVER` names, or, without `RESOLVER`, from the module's [`resolve.sh`](hooks.md#resolvesh). A module has one of the
two, never both. A resolver knows the file for amd64 and the one for arm64, and a missing checksum fails the module.

| Key | Required | Repeatable | Meaning |
|---|---|---|---|
| `RESOLVER` | | | Shared resolver: `jetbrains` or `hashicorp` |
| `PRODUCT` | | | Required with `RESOLVER`, and only valid there: a JetBrains product code, such as `IIU`, or a HashiCorp product, such as `vault`; no placeholder |

### `pypi`

Latest version: the one that PyPI shows for the first `PIP_PACKAGE` of the `venv` strategy, the only strategy that takes
this source.

This source has no keys of its own.

### `git`

A Git repository on any host. With `RELEASE_TAG`, the latest version is that of the highest tag of this format. Without
it, it is the latest commit of a branch, so every new commit is a new version (D162). `git` must be installed. None of
the keys can have the answer to a question.

| Key | Required | Repeatable | Meaning |
|---|---|---|---|
| `REPOSITORY_URL` | yes | | Clone URL, starting with `https://` |
| `RELEASE_TAG` | | | Format of the release tags, with `{VERSION}` once, such as `v{VERSION}`. It stands for numbers with dots between them, so a pre-release such as `v2.4.0RC1` is skipped |
| `BRANCH` | | | Branch to follow, not together with `RELEASE_TAG`; default: the default branch of the repository |

## Strategies

### `package`

Valid sources: `native`, `ppa`, `apt`. Installs every `PACKAGE` with `apt-get install`; upgrades
with `--only-upgrade`; removal also drops the PPA or repository.

This strategy has no keys of its own.

### `deb`

Valid sources: `github`, `gitlab`, `external`. Installs the downloaded `.deb` and its dependencies with APT. The name of
the asset must end in `.deb`, or in `.zip` for a file that holds exactly one `.deb` (D168). A `.zip` file needs `unzip`.

| Key | Required | Repeatable | Meaning |
|---|---|---|---|
| `DEB_PACKAGE` | yes | | dpkg package name, used for detection and removal; the file must hold this package |

### `archive`

Valid sources: `github`, `gitlab`, `external`. Extracts the archive into the folder of the module, links its commands
and writes a menu entry, `mp-<id>.desktop`. A `.zip` file needs `unzip`; `tar` gets every other file and must know its
format (D136). The old version stays until the new one is recorded.

Also takes the keys of [Commands and menu entry](#commands-and-menu-entry). Every path is relative to the install folder
and must stay inside it.

| Key | Required | Repeatable | Meaning |
|---|---|---|---|
| `ARCHIVE_ROOT` | | | Folder inside the archive to use as the install folder; `*` is the single folder at its top, and nothing else may be there |
| `KEEP_PATH` | | yes | File or folder that an upgrade and a reinstall copy from the old version over the new one. `mp remove` deletes it |
| `UPGRADE_WHILE_RUNNING` | | | `1` allows an upgrade and a reinstall while the program runs; otherwise they are refused (D133). Only for a program that does not open its other files later, such as a single file with a `README` beside it |

### `binary`

Valid sources: `github`, `gitlab`, `external`. For a release whose asset is the program itself (D131): installs it
into its own folder and links it into the bin folder. An archive or a compressed file is refused; use `archive` for a
program inside one. Other files that the program needs are `ASSET_EXTRA`, which `post-install.sh` installs (D147).

Also takes the keys of [Commands and menu entry](#commands-and-menu-entry).

| Key | Required | Repeatable | Meaning |
|---|---|---|---|
| `BIN` | yes | yes | As below. The first one also names the downloaded file, which is installed as `MP_INSTALL_DIR/<id>/<path>`: that path is a file name of letters, digits, `.`, `_`, `+` and `-`, starting with a letter or digit |

### `venv`

Valid sources: `pypi`, `git`. Installs a Python application with pip into a virtual environment, which is the folder of
the module (D156). It uses the Python of the system and needs the package `python3-venv`. With `git`, pip builds the
application from the tag or commit, so the project needs a `pyproject.toml` or a `setup.py`. The command is missing while
an upgrade runs.

Also takes the keys of [Commands and menu entry](#commands-and-menu-entry).

| Key | Required | Repeatable | Meaning |
|---|---|---|---|
| `PIP_PACKAGE` | yes | yes | Name of a Python package, with extras in brackets when needed, such as `black[jupyter]`; no version, URL or placeholder. The first line is the application, in the version of the module. Further ones are installed with it, in the version that pip chooses (D158) |
| `BIN` | yes | yes | As below. pip puts the commands of the application into `bin/` |
| `REQUIRES_PACKAGE` | | yes | APT package that must be installed already. A missing one fails the module, with the command that installs it (D159) |

### `git`

Valid sources: `git`. Installs a checkout of the repository, without its history. Every upgrade is a new checkout that
replaces the folder of the module, also what the user changed there (D165). Builds run in the module's
`post-install.sh`. Git submodules are not fetched.

Also takes the keys of [Commands and menu entry](#commands-and-menu-entry).

| Key | Required | Repeatable | Meaning |
|---|---|---|---|
| `REQUIRES_PACKAGE` | | yes | As for [`venv`](#venv): an APT package that the build or the program needs |

### Commands and menu entry

For `archive`, `binary`, `venv` and `git`. Links in the bin folder, and the menu entry `mp-<id>.desktop`. Every path is
relative to the install folder and must stay inside it. A missing file fails the module, and the installed version
stays. A file that `post-install.sh` creates, such as a wrapper, may be named too: with that hook, `mp` checks the
files after it (D149).

| Key | Required | Repeatable | Meaning |
|---|---|---|---|
| `BIN` | | yes | Command to link: `<path>` or `<path>:<link name>`; made executable |
| `DESKTOP_EXEC` | | | Program that the menu entry starts; made executable. Without it there is no menu entry |
| `DESKTOP_ARG` | | yes | One argument for it. It may contain spaces: `mp` adds the quotes that the menu entry needs. `%f`, `%F`, `%u` or `%U` as a whole argument stands for the files or URLs to open; any other `%` is literal |
| `DESKTOP_ICON` | | | Icon file of the menu entry |
| `DESKTOP_CATEGORIES` | | | `Categories` of the menu entry, such as `Development;IDE;` |
| `DESKTOP_WM_CLASS` | | | `StartupWMClass` of the menu entry |
| `DESKTOP_TERMINAL` | | | `1` starts the program in a terminal, for one that shows its output or asks there |

## Valid pairs

| `STRATEGY` | `native` | `ppa` | `apt` | `github` | `gitlab` | `external` | `pypi` | `git` |
|---|---|---|---|---|---|---|---|---|
| `package` | yes | yes | yes | | | | | |
| `deb` | | | | yes | yes | yes | | |
| `archive` | | | | yes | yes | yes | | |
| `binary` | | | | yes | yes | yes | | |
| `venv` | | | | | | | yes | yes |
| `git` | | | | | | | | yes |

## Examples

A third-party APT repository with a question:

```ini
NAME="Visual Studio Code"
DESCRIPTION="Microsoft's extensible source-code editor."
CATEGORY=ide
TAG=editor
VENDOR=microsoft
ALIAS=code
SOURCE=apt
REPO_KEY_URL="https://packages.microsoft.com/keys/microsoft.asc"
REPO_URL="https://packages.microsoft.com/repos/code"
REPO_SUITE=stable
REPO_COMPONENT=main
STRATEGY=package
PACKAGE="{CHANNEL}"
```

A GitHub release archive:

```ini
NAME="Apache Maven"
DESCRIPTION="Build tool for Java projects."
CATEGORY=dev
SOURCE=github
REPOSITORY=apache/maven
ASSET="apache-maven-{VERSION}-bin.tar.gz"
STRATEGY=archive
ARCHIVE_ROOT="*"
BIN=bin/mvn
KEEP_PATH=conf/settings.xml
KEEP_PATH=conf/toolchains.xml
```

A Python application from PyPI:

```ini
NAME=pgcli
DESCRIPTION="PostgreSQL CLI with autocompletion and syntax highlighting."
CATEGORY=db
SOURCE=pypi
STRATEGY=venv
PIP_PACKAGE=pgcli
BIN=bin/pgcli
```

A Python application from the release tags of a Git repository:

```ini
NAME=OneDriveGUI
DESCRIPTION="Graphical interface for the OneDrive client."
CATEGORY=gui
SOURCE=git
REPOSITORY_URL="https://github.com/bpozdena/OneDriveGUI.git"
RELEASE_TAG="v{VERSION}"
STRATEGY=venv
PIP_PACKAGE=onedrive-gui
BIN=bin/onedrive-gui
REQUIRES_PACKAGE=libxcb-cursor0
```
