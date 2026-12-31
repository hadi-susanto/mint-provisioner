# module.conf schema

Every module is a folder `modules/<id>/` with a `module.conf`. This page lists the keys `module.conf` may hold, per
`SOURCE` (where the latest version and the artifact come from) and `STRATEGY` (how the artifact is put on the system).
`lib/core/schema.sh` holds the same schema, and `tests/test_schema.sh` fails when this page and the schema disagree.

**Status** says from which phase a source or strategy installs. The loader and the contract tests accept every key
listed here since phase 01, so a module can be written and checked before its strategy exists.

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
  `questions.json` (see [`questions.md`](questions.md)). The asset keys may contain `{VERSION}`. `{` has no other use.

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

Status: phase 02. Latest version: `apt-cache policy`. Packages from the distribution's own repositories.

| Key | Required | Repeatable | Meaning |
|---|---|---|---|
| `PACKAGE` | yes | yes | APT package name; every line is installed |

### `ppa`

Status: phase 02. Latest version: `apt-cache policy`, after adding the PPA. `mp` finds its signing key on Launchpad and
writes the same two files as for `apt`; `add-apt-repository` is not used.

| Key | Required | Repeatable | Meaning |
|---|---|---|---|
| `PPA` | yes | | Launchpad PPA as `owner/name`, without `ppa:` |
| `PACKAGE` | yes | yes | APT package name; every line is installed |

### `apt`

Status: phase 02. Latest version: `apt-cache policy`, after adding the repository. A third-party APT repository,
written as a deb822 `.sources` file with its key in `/etc/apt/keyrings/`.

| Key | Required | Repeatable | Meaning |
|---|---|---|---|
| `REPO_KEY_URL` | yes | | URL of the repository's signing key |
| `REPO_URL` | yes | | Repository URL |
| `REPO_SUITE` | yes | | Suite, such as `stable`; it ends in `/` for a flat repository |
| `REPO_COMPONENT` | | | Component, such as `main`, or several separated by spaces; required, except for a flat repository, which has none |
| `PACKAGE` | yes | yes | APT package name; every line is installed |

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

Status: phase 04. Latest version: PyPI `info.version` of the `pipx` strategy's `PIPX_PACKAGE`. Only valid with the
`pipx` strategy.

This source has no keys of its own.

### `git`

Status: phase 04. Latest version: `git ls-remote`.

| Key | Required | Repeatable | Meaning |
|---|---|---|---|
| `REPOSITORY_URL` | yes | | Clone URL, starting with `https://` |
| `BRANCH` | | | Branch to follow; default: the remote's default branch |
| `SHALLOW` | | | `1` (default) for a shallow clone, `0` for a full one |

## Strategies

### `package`

Status: phase 02. Valid sources: `native`, `ppa`, `apt`. Installs every `PACKAGE` with `apt-get install`; upgrades
with `--only-upgrade`; removal also drops the PPA or repository.

This strategy has no keys of its own.

### `deb`

Valid sources: `github`, `gitlab`, `external`. Installs the downloaded `.deb` and its dependencies with APT. The asset
must have a name that ends in `.deb`.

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

### `pipx`

Status: phase 04. Valid sources: `pypi`, `github`. Installs a Python application with pipx; with `github`, from
`git+https://github.com/<REPOSITORY>@<tag>`.

| Key | Required | Repeatable | Meaning |
|---|---|---|---|
| `PIPX_PACKAGE` | yes | | pipx package name, used by install, `pipx inject` and `pipx uninstall`; the PyPI name with `pypi` (D49) |
| `PIPX_INJECT` | | yes | Extra package injected into the venv |
| `PIPX_PYTHON` | | | Python interpreter for the venv |

### `git`

Status: phase 04. Valid sources: `git`. Clones the repository; upgrades with `pull --ff-only`. Builds run in the
module's `post-install.sh`.

This strategy has only the keys of [Commands and menu entry](#commands-and-menu-entry).

### Commands and menu entry

For `archive`, `binary` and `git`. Links in the bin folder, and the menu entry `mp-<id>.desktop`. Every path is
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
| `pipx` | | | | yes | | | yes | |
| `git` | | | | | | | | yes |

## Examples

A third-party APT repository with a question (phase 02):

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

A Python application from PyPI (phase 04):

```ini
NAME=pgcli
DESCRIPTION="PostgreSQL CLI with autocompletion and syntax highlighting."
CATEGORY=db
SOURCE=pypi
STRATEGY=pipx
PIPX_PACKAGE=pgcli
```
