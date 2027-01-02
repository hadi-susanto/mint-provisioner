# Mint Provisioner v2 Design

Status: draft. v2 is a rewrite on the orphan branch `main-v2`. It is a breaking release: no v1 registry, state,
module or option is read or migrated.

## Why v1 is being rewritten

Measured on v1 (`f3a65e6`):

| Problem | Cause in v1 |
|---|---|
| Moving a module to another category breaks it | The ID `<category>/<module>` is the folder, the registry path, the `lib/workflow/<cat>/<mod>/` path and the doc link at once; 73 module scripts hardcode it. |
| Module boilerplate | 797 module scripts, 10k lines. 80 of 142 `install.sh` and 48 of 93 `upgrade.sh` have 6 lines or fewer: they only call a workflow with parameters. |
| Two prompt libraries | `mp ui` (whiptail) and module `interactive.sh` (basic prompt) need both backends, because modules call prompt functions themselves. |
| Cluttered libraries | 99 files, 13k lines, split by command (`installer`, `remover`, `updater`, `workflow`) instead of by concern. |
| No tests | Correctness of docs against code is a manual checklist in `CLAUDE.md`. |
| Hand-written catalog | Module counts and category pages drift from the module folders. |

## Goals

1. A module's identity never depends on its category or any other changeable fact.
2. Most modules are a single `module.conf`; scripts exist only for behavior a strategy cannot express.
3. One prompt backend in `mp`. Any other frontend only builds `mp` arguments.
4. Every library and command is testable without root, network or a real package manager.
5. Every generated document is checked by a test.

## Non-goals

- Compatibility with v1 (IDs, registry, state, options, module environment variables such as `VSCODE_CHANNEL`).
- Distributions other than Linux Mint and Ubuntu.
- A whiptail progress display. `mp-ui` hands the terminal to `mp`.

## Module IDs

- A module ID is the module's folder name: `modules/<id>/`. The layout is flat; there are no category folders.
- Format: lowercase letters, digits and `-`; starts with a letter or a digit (`vscode`, `intellij-idea`,
  `brave-browser`).
- IDs are unique across the catalog. Products that share a short name are named explicitly: `brave-browser` and
  `brave-origin`, `mysql-server` and `mysql-workbench`.
- An ID never equals another module's alias.
- The category, vendor and tags are metadata fields. Changing any of them changes one line and nothing else.
- Commands that take modules accept only IDs and aliases. Anything else, a category name included, is rejected as not
  found (exit 2) before any work starts. The one exception is `mp remove`, which also accepts the ID of a recorded
  module that is no longer in the catalog.
  `mp list --category ide` shows a category's modules.

```bash
mp install vscode pycharm vault brave-browser
mp install code             # alias of vscode
mp install ide              # error: module not found: ide
```

## `module.conf`

Each module has `modules/<id>/module.conf`. The format follows rclonex pair files:

- One `KEY=value`, `KEY="value"` or `KEY='value'` per line. Blank lines and full-line `#` comments are allowed.
- The file is read as data, never sourced. There is no escape processing and no variable expansion.
- A key not allowed for the module's `SOURCE` and `STRATEGY`, a duplicate key, or a malformed line is an error
  reported as `file:line`, listing the allowed keys. Only keys documented as repeatable may repeat.
- Placeholders: a value may contain `{NAME}`, where `NAME` is a question the module declares (see Questions). It is
  replaced with the answer, literally, after all answers are known. A `secret` or `multi` cannot be a placeholder, and
  `NAME`, `DESCRIPTION` and the other keys shown without answers hold none. In `PURGE_PATH`, only a `choice` can be one:
  a typed answer such as `*` would delete too much (D92). A line whose placeholder has no answer is left out. The only
  other placeholders are `{VERSION}`, in the asset keys, and `{UBUNTU_CODENAME}` and `{UBUNTU_VERSION}`, in the asset
  keys and in `REPO_URL`, `REPO_KEY_URL` and `REPO_SUITE`: the Ubuntu release of the system, also on Linux Mint, such as
  `noble` and `24.04` (D169). Nothing else is substituted. `REPOSITORY` cannot have one: the latest version is looked up
  without the answers.

The same parser reads category files and registry files. It runs in pure Bash with no external
process, so `mp list` can read every module without forking once per file. Only questions and answers (see Questions and
answers) are JSON and use `jq`, and only for the modules a command actually targets.

### Keys every module has

| Key | Required | Meaning |
|---|---|---|
| `NAME` | yes | Display name |
| `DESCRIPTION` | yes | One sentence, used by `mp info`, `mp list --porcelain` and the generated catalog |
| `CATEGORY` | yes | A category ID: a file `categories/<id>.conf` must exist |
| `TAG` | no, repeatable | One free tag per line, used by `mp list --tag` |
| `VENDOR` | no | Vendor name, for display and `mp list --vendor` |
| `HOMEPAGE` | no | Project page, shown by `mp info` |
| `ALIAS` | no, repeatable | Extra name the resolver accepts |
| `CLI` | no | Command the module provides, shown by `mp info` |
| `SOURCE` | yes | Where the version and artifact come from (below) |
| `STRATEGY` | yes | How the artifact is installed (below) |
| `PURGE_PATH` | no, repeatable | Path relative to `$HOME`, may end in a glob (`.config/JetBrains/IntelliJIdea*`); deleted by `mp remove --purge`. Paths that escape `$HOME` are refused; `post-remove.sh` deletes system data (D92). |

### Categories

One file per category in the top-level `categories/` folder. The file name without `.conf` is the category ID that
modules put in `CATEGORY`; it follows the module ID format.

```ini
# categories/ide.conf
NAME="IDEs and editors"
DESCRIPTION="Integrated development environments and code editors."
ICON="📝"
```

| Key | Required | Meaning |
|---|---|---|
| `NAME` | yes | Short display name, used by `mp list` and catalog headings |
| `DESCRIPTION` | yes | One sentence, used by the catalog's category page |
| `ICON` | no | One emoji, put before `NAME` in catalog headings and the catalog index; not shown by `mp` itself |

New keys can be added later without touching modules. A module whose `CATEGORY` has no file is an error, and so is a
category file no module uses.

## Sources

`SOURCE` answers "which version is the latest, and where is it". It replaces v1's separate `SOURCE` and
`UPDATE_MODE` keys and the per-module resolvers under `lib/workflow/<cat>/<mod>/`.

| `SOURCE` | Extra keys | Latest version | Artifact |
|---|---|---|---|
| `native` | `PACKAGE` (repeatable) | `apt-cache policy` | APT |
| `ppa` | `PPA`, `PACKAGE` | `apt-cache policy` | APT, after adding the PPA |
| `apt` | `REPO_KEY_URL`, `REPO_URL`, `REPO_SUITE`, `REPO_COMPONENT` (not for a flat repository, whose suite ends in `/`), optional `APT_SOURCE_NAME` for modules that share a source file (D184), `PACKAGE` | `apt-cache policy` | APT, after adding the repository and key |
| `github` | `REPOSITORY`, `ASSET`, optional `ASSET_ARM64`, `SHA256_ASSET`, `SHA256_ASSET_ARM64`, `ASSET_EXTRA` (repeatable) | Latest release tag; without a token, from the redirect of the release page (D114) | The one release asset matching the glob `ASSET`, or `ASSET_ARM64` on arm64 (D125), which may contain `{VERSION}` |
| `gitlab` | `REPOSITORY`, `ASSET`, optional `ASSET_ARM64`, `SHA256_ASSET`, `SHA256_ASSET_ARM64` | Latest gitlab.com release | As `github` |
| `external` | `RESOLVER` or a `resolve.sh` hook | Printed by the resolver | URL printed by the resolver |
| `pypi` | none (the version is that of the `venv` strategy's first `PIP_PACKAGE`) | PyPI `info.version` | `pip install` |
| `git` | `REPOSITORY_URL` on any host, optional `RELEASE_TAG` (such as `v{VERSION}`) or `BRANCH`, never both (D162) | `git ls-remote`: the highest tag of that format, else the latest commit of the branch | Clone, or `pip install` from the tag or commit |

`PACKAGE` is repeatable, one package per line; every line is installed. The registry records the installed packages,
and detection, upgrade and removal use that record (a package installed outside `mp` is adopted by `mp install`).

`external` resolution:

- `RESOLVER=jetbrains` (with `PRODUCT=IIU`) or `RESOLVER=hashicorp` (with `PRODUCT=vault`) selects a shared resolver in
  `lib/vendor/`. JetBrains products then use `STRATEGY=archive` with `ARCHIVE_ROOT="*"`.
- Without `RESOLVER`, the module ships `resolve.sh`, a read-only script that prints `KEY=value` lines: `VERSION`,
  `URL`, and optional `SHA256` or `SHA512` (D140). It gets no answers. The same output serves `mp outdated` and the
  download, so v1's separate `latest.sh` and resolver files merge into one.

## Strategies

`STRATEGY` answers "how is the artifact put on the system". Install, upgrade and removal all follow from it.

| `STRATEGY` | Valid sources | Extra keys | Install | Upgrade | Remove |
|---|---|---|---|---|---|
| `package` | `native`, `ppa`, `apt` | none | `apt-get install` | `apt-get install --only-upgrade` | `apt-get remove` (`purge` with `--purge`) and drop the PPA or repository that `mp` added |
| `deb` | `github`, `gitlab`, `external` | `DEB_PACKAGE` (dpkg name, for removal) | Install the downloaded `.deb`, or the only one in a downloaded `.zip` (D168) | Same | `apt-get remove DEB_PACKAGE` |
| `archive` | same as `deb` | `ARCHIVE_ROOT` (`*` strips a single top-level directory), `BIN` and `DESKTOP_*` (see below), `KEEP_PATH` (repeatable, relative to the install dir), `UPGRADE_WHILE_RUNNING` (`1`) | Extract into the install dir, link `BIN`, write the desktop entry | Staged extract and directory swap, copying `KEEP_PATH` paths over; refused while a process runs from the dir, unless `UPGRADE_WHILE_RUNNING=1` (D133, D134) | Delete what the registry recorded |
| `binary` | same as `deb`; `ASSET` is the program itself (D131), and `ASSET_EXTRA` is for `post-install.sh` (D147) | `BIN`, whose first line also names the downloaded file (D155), and `DESKTOP_*` | Place the binary, link `BIN`, write the desktop entry | Same; the old version stays until the new one is recorded (D103) | Delete what the registry recorded |
| `venv` | `pypi`, `git` (D161) | `PIP_PACKAGE` (required, repeatable; the first is the application, D158), `BIN` (required), `DESKTOP_*`, `REQUIRES_PACKAGE` | Build a Python virtual environment in the install dir, `pip install` into it, link `BIN`, write the desktop entry | Same; the old environment is moved aside until the new one is recorded (D157) | Delete what the registry recorded |
| `git` | `git` | `BIN`, `DESKTOP_*` and `REQUIRES_PACKAGE` (builds run in `post-install.sh`) | Fetch the tag or commit with `--depth 1` into the install dir, link `BIN`, write the desktop entry | Same; a new checkout replaces the old one, which comes back on a failure (D165) | Delete what the registry recorded |

`BIN` (repeatable, `<path>` or `<path>:<link name>`) names the commands of a module with an install folder. The menu
entry comes from `DESKTOP_EXEC`, `DESKTOP_ARG` (repeatable, one argument each), `DESKTOP_ICON`, `DESKTOP_CATEGORIES`,
`DESKTOP_WM_CLASS` and `DESKTOP_TERMINAL` (`1`). Every path is relative to the install folder, and may be that of a file
that `post-install.sh` creates (D149).

`REQUIRES_PACKAGE` (repeatable) names APT packages that a `venv` or `git` module needs. `mp` does not install them: a
missing one fails the module before the confirmation, with the command that installs it (D159). There are no
dependencies between modules: an application tells the user itself what it misses.

There is no strategy for a module that installs itself (D145). A vendor's installer is never run: its logic is taken out
of it and expressed as a source, a strategy and hooks.

Every strategy records in the registry what it created: install path, links, desktop entries, packages, PPAs and
repositories. Removal is generic: it deletes exactly what the registry lists. Only `--purge` also deletes the
module's `PURGE_PATH` matches. A package that another recorded module has too stays until the last of them is removed.
`mp` never runs `apt-get autoremove`, so `PACKAGE` names the packages that hold the software, not a metapackage (D96).

## Downloads

`aria2c` and `curl` have separate jobs; there is no fallback between them.

- **`aria2c` downloads every artifact** (`.deb`, archives, binaries, `ASSET_EXTRA`): several connections,
  redirects. Files land in `MP_CACHE_DIR/<id>/<version>/`, are deleted after success, and stay after a failure (D26). A
  file is resumed only when a checksum can prove the result (D129).
- **`curl -fsSL` reads text**: GitHub and GitLab API responses, checksum files, APT keys, and anything a resolver reads.
  `aria2c` cannot write to stdout, so it never replaces these.
- **Checksums are verified by `mp`** with `sha256sum` or `sha512sum`, not by `aria2c --checksum`, so every source gets
  the same check and the same error message.
- A missing tool is an error only for a module that needs it: `aria2c` when it downloads a file, `curl` when it reads
  text. `mp doctor` checks both.
- pip downloads the packages of a `venv` module, and Git clones a repository.
- APT downloads its own packages. `mp` runs `apt-fast` instead of `apt-get` for installs and upgrades when the user has
  it (D88).

`mp` reads two credentials (D115), and works without them:

| Sent only to | Variables, the first that is set and not empty |
|---|---|
| `api.github.com` | `MP_GITHUB_TOKEN`, `GITHUB_TOKEN` |
| `gitlab.com/api/` | `MP_GITLAB_TOKEN`, `GITLAB_TOKEN` |

A token is never logged and never passed as an argument.

SourceForge is not a source. A module whose file is hosted there uses `SOURCE=external` and a `resolve.sh`.

## Hooks

A module ships a script only to add behavior. All hooks are optional.

| Hook | Runs | Purpose |
|---|---|---|
| `resolve.sh` | `SOURCE=external` without `RESOLVER` | Print `VERSION`, `URL`, and `SHA256` or `SHA512` |
| `choices.sh` | Before listing or asking a `choice` or `multi` question that has no `choices` | Receives the question name; prints `value<TAB>label` lines (for example the Nerd Font family list) |
| `installed.sh` | Detection | Exit 0 when installed, 1 when not; replaces the default check. Gets no `ANSWER_<NAME>` (D74) |
| `pre-install.sh` | After download, before the strategy, on install and upgrade | Prepare (for example a vendor-specific key) |
| `post-install.sh` | After the strategy, on install and upgrade | Extra steps (for example Lapce's tree-sitter grammars); `MP_ACTION` is `install` or `upgrade` |
| `pre-remove.sh`, `post-remove.sh` | Around removal | Extra cleanup, repeatable because a failed removal runs them again (D95). `MP_PURGE` is `1` with `--purge`; only then `post-remove.sh` deletes system data, such as a database (D92) |

Hooks run with strict mode and receive `MP_ID`, `MP_ACTION`, `MP_PURGE`, `MP_VERSION`, `MP_DOWNLOAD_DIR`, `MP_ARCH`,
`MP_WORK_DIR`, `MP_MODULE_DIR`, `MP_INSTALL_DIR`, `MP_BIN_DIR`, `MP_SYSTEM_ROOT` and one `ANSWER_<NAME>` per
question. Their stdin is empty and every path is absolute. They source libraries through `MP_LIB` and read the module's
own files through `MP_MODULE_DIR`. `choices.sh` is stopped after 10 seconds, `resolve.sh` after 60.

Hooks of one module share data in two ways, and neither outlives the run:

- **Variables:** `mp_set <NAME> <value>` from `lib/core/hook-api.sh` sends a variable to `mp` over file descriptor 3,
  and later hooks of the module get it as `HOOK_<NAME>`.
- **Files:** `MP_WORK_DIR`, the hooks' current directory, is a private temporary folder that `mp` deletes at the end.

A hook that creates a file outside the install folder calls `mp_record_file` from `lib/core/hook-api.sh` first. It
refuses a path where something exists that `mp` did not record for the module (D150). The record is committed to the
registry only when the module succeeds, so removal stays generic. Temporary state cleanup belongs to the framework, so
v1's 104 `cleanup.sh` files disappear.

Helpers shared by one module's hooks go in `modules/<id>/lib.sh`, sourced only by that module's hooks. Code two
modules need goes to `lib/`.

Default detection when there is no `installed.sh`: a module is installed only when its registry file exists and what
it records is still present (packages per dpkg, the install path; for `venv` also the Python release it was built for,
D160).

## Questions and answers

Modules declare questions; they never call prompt functions. Questions live in an optional
`modules/<id>/questions.json`, read with `jq`, because they need structure that flat `KEY=value` lines express badly:
lists of choices, bounds, patterns and conditions. Everything else stays in `module.conf`.

```ini
# modules/vscode/module.conf
NAME="Visual Studio Code"
DESCRIPTION="Microsoft's extensible source-code editor."
CATEGORY="ide"
TAG="editor"
VENDOR="microsoft"
ALIAS="code"
SOURCE="apt"
REPO_KEY_URL="https://packages.microsoft.com/keys/microsoft.asc"
REPO_URL="https://packages.microsoft.com/repos/code"
REPO_SUITE="stable"
REPO_COMPONENT="main"
STRATEGY="package"
PACKAGE="{CHANNEL}"
```

```json
{
  "questions": [
    {
      "name": "CHANNEL",
      "type": "choice",
      "prompt": "Which Visual Studio Code channel do you want to install?",
      "choices": [
        { "value": "code", "label": "Stable (code, recommended)" },
        { "value": "code-insiders", "label": "Insiders (code-insiders)" }
      ],
      "default": "code"
    }
  ]
}
```

More shapes, for example a database module:

```json
{
  "questions": [
    { "name": "CUSTOM_PORT", "type": "confirm", "prompt": "Use a port other than 3306?", "default": false },
    { "name": "PORT", "type": "number", "prompt": "Port", "min": 1024, "max": 65535, "default": 3306,
      "when": { "CUSTOM_PORT": true } },
    { "name": "DATA_DIR", "type": "text", "prompt": "Data directory", "pattern": "^/", "default": "/var/lib/mysql" },
    { "name": "ROOT_PASSWORD", "type": "secret", "prompt": "Root password", "min": 12 },
    { "name": "TOOLS", "type": "multi", "prompt": "Extra tools", "min": 0,
      "choices": [ { "value": "shell", "label": "MySQL Shell" }, { "value": "workbench", "label": "Workbench" } ],
      "default": [] }
  ]
}
```

| Field | Applies to | Meaning |
|---|---|---|
| `name` | all, required | `^[A-Z][A-Z0-9_]*$`, unique in the file; the placeholder `{NAME}` and `ANSWER_<NAME>` use it |
| `type` | all, required | `choice`, `multi`, `text`, `number`, `confirm` or `secret` |
| `prompt` | all, required | Question text |
| `choices` | `choice`, `multi` | Array of `{ "value", "label" }`; when absent, `choices.sh` provides them |
| `default` | all but `secret` | Same type as the answer: string, number, boolean, or array for `multi` |
| `min`, `max` | `number` (whole numbers only); `multi` (number of selections); `text`, `secret` (number of characters) | Inclusive bounds |
| `pattern` | `text` | Bash extended regular expression the answer must match |
| `when` | all | Object of `NAME: value` pairs naming earlier questions; the question is asked only when every answer matches (for `multi`, when it contains the value; `true`/`false` match a `confirm`). Otherwise it is not asked and its answer is its `default`; without one it has no answer and is not recorded. |

Answers reach hooks and placeholders as text: `multi` is comma-separated, `confirm` is `1` or `0`. On the command line a
name is case-insensitive (`--set vscode.channel=insiders`), and `confirm` accepts `yes`/`no`, `true`/`false` or `1`/`0`.
Every validation rule applies to an answer from any source, not only to prompts, with one exception: `choices.sh` does
not run to check a recorded answer or a default (D66). An answer is a single line and never empty, except a `multi` with
nothing chosen (D67). An unknown field or an invalid `pattern` is an error, which the contract tests check for each
`questions.json`.

Every answer is known before sudo is cached and before any download. Each is resolved in this order:

1. `--set <id>.<name>=<value>` on the command line.
2. `--answers <file>`, a JSON file: `{ "<id>": { "<NAME>": <value> } }`. Modules that are not targets are skipped.
3. A plain terminal prompt, only in `mp install`, when stdin is a terminal and `--non-interactive` is not given. It
   starts from the recorded answer, else the `default`, so a reinstall asks again and Enter keeps the last answer.
4. The answer recorded in the registry by the last install. `mp upgrade` always uses it and never asks.
5. The question's `default`. A question with no default and no answer is an error in `mp install`; read-only commands
   show it as missing.

Secrets are never accepted through `--set` (visible in `ps`) and never recorded. They come from a terminal prompt or
`--set-file <id>.<name>=<path>` (`/dev/fd/N` works, which is how `mp-ui` passes them).

Confirmations that belong to `mp` itself (the install plan, upgrades, `PURGE` for `mp remove --purge`) stay in the
core and are skipped with `-y`; without a terminal and without `-y` they exit 2.

## Commands

| Command | Purpose | Machine output |
|---|---|---|
| `mp install <id\|alias>...` | Plan, ask, confirm, install | |
| `mp plan <...>` | Show what `install` would do, read-only | `--porcelain` |
| `mp remove <...> [--purge]` | Remove what the registry recorded | |
| `mp outdated [<...>] [--jobs N]` | Compare installed and latest versions: `up-to-date`, `outdated`, `held` (D116, D123) or `error`. APT modules with one lookup (D113), network sources with N parallel workers (1–16, default 6, D32) | `--porcelain` |
| `mp upgrade [<...>] [-y]` | Upgrade outdated modules | |
| `mp hold <...>`, `mp unhold <...>` | Keep modules at their version, or end that: APT's hold for packages, `HOLD` in the registry for the rest (D118) | |
| `mp list [--category C] [--tag T] [--vendor V] [--installed]` | List modules | `--porcelain` |
| `mp info <...>` | Metadata, registry, questions | `--porcelain` |
| `mp questions <...>` | Questions that `install` would ask, with current defaults | `--json` |
| `mp doctor [--offline]` | Environment checks: tools, distribution, links and `PATH`, writable directories, APT list age, GitHub rate limit (not with `--offline`), registry files | |
| `mp self-update` | Update `mp` itself | |
| `mp help [command]` | Help | |

Common options: `-y`, `--non-interactive`, `--set`, `--set-file`, `--answers`, `--force`. `--non-interactive` covers
only the questions of `mp`; APT, `debconf` and `dpkg` may still ask, and `mp` warns about it (D82).

`mp self-update` runs `git pull --ff-only` on the clone at `MP_ROOT` and prints the old and new commit. It refuses
when the clone has tracked edits or cannot fast-forward, and never touches installed modules, links or state.
Re-running `install.sh` does the same fast-forward.

`--porcelain` prints tab-separated rows on stdout, logs only on stderr, never prompts, and is covered by tests.
Columns are only ever appended. `mp list --porcelain`: `id`, `category`, `name`, `vendor`, `tags`, `aliases`,
`source`, `strategy`, `description` (lists comma-joined; an empty column is `-`). `mp info --porcelain`:
`id<TAB>key<TAB>value` rows. `mp questions --json` follows the same rules but prints one JSON document,
`{ "modules": [ { "id", "questions" } ] }`, with each question as in `questions.json` plus resolved `choices` and the
current `default`, because questions do not fit in rows; `default` is left out when `choices.sh` no longer lists it
(D69). Without `--json` it prints a table. `mp plan --porcelain`:
`id`, `action` (`install`, `reinstall`, `skip`), `source`, `strategy`, `answers` (one compact JSON object, values in the
JSON type of their question, secrets as `"***"`, missing answers as `null`). These two formats are the
only interfaces other programs may rely on.

## `mp-ui`

`ui/mp-ui` is a separate whiptail frontend, linked as `~/.local/bin/mp-ui` by `install.sh`.

1. `mp list --porcelain` builds the command and module menus.
2. `mp questions --json <ids>` lists the questions, which `mp-ui` reads with `jq` and renders with whiptail.
3. It runs `exec mp install -y --non-interactive --set … <ids>` (or the matching `remove`, `upgrade` command).

`mp-ui` never sources `mp` libraries. It can be deleted without touching `mp`.

## `install.sh`

The `curl | bash` installer for `mp` itself, modeled on rclonex `install.sh`. It replaces v1's `bootstrap.sh`.

```bash
curl -fsSL https://raw.githubusercontent.com/hadi-susanto/mint-provisioner/main/install.sh | bash
curl -fsSL .../install.sh | bash -s -- --dir ~/apps/mint-provisioner
./install.sh                     # inside a clone: uses that clone
```

Options: `[--dir DIR] [--branch B] [--bin-dir DIR] [-y] [--no-deps] [--force] [--uninstall]`.

- Clone location: `--dir`, else `MP_DIR`, else `${XDG_DATA_HOME:-~/.local/share}/mint-provisioner`, like other
  git-cloned tools (`NVM_DIR`, `PYENV_ROOT`). Made absolute first. Over SSH when GitHub accepts the user's key, else
  HTTPS. An existing mint-provisioner clone there is fast-forwarded; any other existing path is refused.
- Links `mp` and `mp-ui` into `--bin-dir`, else `MP_BIN_DIR`, else `~/.local/bin`, without sudo. An existing file or
  link is replaced only with `--force` or when it already points to this clone. It never edits rc files. When the bin
  directory is not on `PATH` it warns, and explains that the stock `~/.profile` adds `~/.local/bin` only when it exists
  at login, so a newly created one needs a new login (or `source ~/.profile`).
- Installs missing dependencies (`git`, `jq`, `curl`, `aria2`, `bash-completion`) with `sudo apt-get install` after a
  confirmation; `-y` skips it, `--no-deps` only warns. It is the only place outside a module install that runs sudo.
- Links `completion/mp.bash` into the bash-completion user directory (problems only warn) and prints the zsh `fpath`
  line. It never edits rc files.
- Refuses to run as root and refuses Bash older than 4.4.
- Its guards and `main` run only when executed or piped, not when sourced, so tests can source it.
- Standalone: its own small log helpers, no `lib/`.
- `--uninstall` removes only the links that point into a mint-provisioner clone, and prints how to remove the clone,
  state and cache. It never deletes software that `mp` installed.

## Repository layout

```
README.md               user docs landing page
AGENTS.md               Bash coding rules for every script
CLAUDE.md               agent context: doc map, layout, validation
mp                      entrypoint: exports MP_ROOT, MP_CMD, MP_LIB, MP_MODULES, MP_CATEGORIES; execs cmd/main.sh
install.sh              curl | bash installer
cmd/                    one script per command; cmd/main.sh routes explicitly
lib/core/               log, jq, conf parser, module loader, resolver, registry, questions, answers, prompt, hooks,
                        hook API, lock, sudo, report, notes, purge
lib/jq/                 jq programs, run with jq -f
lib/fetch/              download (aria2c), text fetch (curl), checksums, github, gitlab, pypi
lib/pkg/                apt, ppa, apt repositories, dpkg, git
lib/integrate/          desktop entries, symlinks, install folders
lib/strategy/           package, deb, archive, binary, venv, git; entries (BIN and DESKTOP_* for those with an install
                        folder)
lib/vendor/             shared resolvers: jetbrains, hashicorp
lib/dispatch/           picks the strategy or source of a module: strategy (calls its functions), detect (is it
                        installed), source (installed and latest version), plan (install plan)
categories/             <category-id>.conf: NAME, DESCRIPTION, ICON
modules/<id>/           module.conf, optional questions.json and hooks
ui/mp-ui                whiptail frontend
tools/gen-catalog       writes docs/catalog/; --check fails when it is stale
tests/                  harness, mocks, test_*.sh
completion/             bash and zsh
docs/                   this design, specs/ (one per phase), user docs, generated catalog
```

Library rules carried over from v1: sourced only, no strict mode change, a `_LOADED` guard, documented public
functions. New rules: **no side effects when sourced** (no checks, no `readonly` derived from the environment, no
directory creation), and every directory comes from a function that honors an override variable.

## Directories

| Variable | Default | Content |
|---|---|---|
| `MP_CONFIG_DIR` | `$XDG_CONFIG_HOME/mint-provisioner` | Optional `mp.conf` and answers files |
| `MP_STATE_DIR` | `$XDG_STATE_HOME/mint-provisioner` | `registry/<id>.conf`, `registry/<id>.answers.json`, `mp.lock` |
| `MP_CACHE_DIR` | `$XDG_CACHE_HOME/mint-provisioner` | Downloads |
| `MP_BIN_DIR` | `~/.local/bin` | Links to `mp`, `mp-ui` and module commands |
| `MP_INSTALL_DIR` | `~/.local/opt` | Where `archive`, `binary`, `venv` and `git` modules install, one folder per module (`~/.local/opt/<id>`). Independent of the clone location. An installed module stays in its recorded folder (D130). |

`MP_MODULES` and `MP_CATEGORIES` default to the clone's `modules/` and `categories/`; `mp` keeps a preset value, so
tests and local catalogs can point elsewhere. A value that is not a folder is an error. `MP_SYSTEM_ROOT` (tests only,
empty for users) prefixes every system path `mp` writes, so no test can touch `/etc`.

A registry file uses the `module.conf` format: `VERSION`, `INSTALLED_AT`, `SOURCE`, `STRATEGY`, `HOLD` (`1`,
or absent; never for packages, D118), `INSTALL_PATH`, `APT_SOURCE`, `APT_KEY`
(also for a PPA, D83), `DESKTOP`, and repeatable `PACKAGE`, `LINK`, `FILE`, `PURGE_PATH`. `PURGE_PATH` is a copy from
`module.conf`, used only by `mp remove --purge` of a module that is no longer in the catalog. The non-secret answers are
in `<id>.answers.json` beside it, one JSON object of `NAME: "text"` pairs, because they may be empty or hold any
character.

## Tests

The harness follows rclonex `tests/lib/harness.sh` rather than adding bats-core:

- Each `test_*` function runs in a subshell with `set -e` and a fresh sandbox: temporary `HOME` and `MP_*_DIR`,
  and `tests/mocks/` first on `PATH`.
- Mocks record their arguments and return canned output for `curl`, `aria2c`, `apt-get`, `apt-cache`, `apt-mark`,
  `dpkg`, `dpkg-query`, `sudo`, `git`, `gpg`, `xdg-desktop-menu`, and for the Python of `venv`. API responses live in
  `tests/fixtures/`.

Test layers:

1. **Unit:** conf parser, resolver, answers, registry, each fetcher and strategy against mocks.
2. **Commands:** `mp` end to end in the sandbox, including every `--porcelain` and `--json` output.
3. **Contract, over every module:** `module.conf` parses; keys are valid for its `SOURCE` and `STRATEGY`; category
   exists and every category is used; `questions.json` matches the schema and every `{NAME}` placeholder names a
   question; a question without `choices` has `choices.sh`; IDs and aliases are unique; every hook has
   strict mode; shellcheck passes; `tools/gen-catalog --check` passes.
4. **Optional integration:** real installs inside a Mint or Ubuntu container, in CI only.

The contract layer replaces v1's manual "Sync Check Procedure".

## Generated catalog

`tools/gen-catalog` reads `categories/*.conf` and every `module.conf`, and writes:

- `docs/catalog/<category>.md`, one page per category: a heading `<ICON> <NAME>`, the category `DESCRIPTION`, then one
  entry per module of that category, sorted by ID: name (linked to `HOMEPAGE`), ID, aliases, tags, source, and
  `DESCRIPTION`, followed by the module's `modules/<id>/NOTES.txt` in a code block when it has one.
- `docs/catalog/README.md`: the total count and one row per category (icon, linked name, description, module count).

Output is deterministic (sorted, no dates), so `--check` can compare it with the committed files. No document holds a
hand-written module count.

## Install flow

1. Resolve arguments to IDs (ID or alias); an unknown argument stops the run with exit 2. Load and validate each
   `module.conf`.
2. Detect installed modules; skip them unless `--force`. A recorded module that is not skipped fails when the catalog
   now uses another strategy: the user removes it first (D98). It also fails when it is on hold, with or without
   `--force` (D119).
3. Resolve every answer and substitute placeholders. A package on hold that APT would have to change is a problem
   (D119), and so is a folder or link in the way that `mp` did not record. Then look up the release of each module with
   files to download (D101). When a target failed up to here, stop: nothing is installed (D89).
4. Print the plan and confirm (`-y` skips).
5. Take the lock (D14). Cache sudo, when a strategy or a hook of the plan needs it (D102).
6. For each module: check again that it is not on hold, download and verify, `pre-install.sh`, strategy,
   `post-install.sh`, write the registry, delete the old version (`strategy_commit`) and the download. Framework cleanup
   always runs, also after a failure.
7. Print the summary, then the `NOTES.txt` of each module that was installed (D177); exit non-zero when any module
   failed.

## Upgrade flow

1. Resolve arguments to IDs; an unknown argument stops the run with exit 2. Without arguments, take every recorded
   module; one that left the catalog is skipped.
2. When a target has an APT source and the package lists are more than 7 days old, take the lock, cache sudo and update
   them, so that the confirmation shows the versions that will be installed (D120).
3. Compare the installed and latest versions. A module on hold is skipped (D123). For each outdated module, resolve the
   recorded answers, else the defaults. A recorded answer that is not valid any more is a problem (D121); a missing
   secret is not (D100). A program that runs from the folder of an `archive` module is a problem, also in
   `mp install --force` (D133). Then look up the release of a module with files to download (D101).
4. When a named target has a problem, stop: nothing is upgraded. Without arguments, it fails alone and the others go on
   (D99).
5. Print the versions and confirm (`-y` skips). Take the lock, and cache sudo when it is needed (D102), unless step 2
   did.
6. For each outdated module: read its registry entry again and check that it is still not on hold, download and verify,
   `pre-install.sh`, the strategy's upgrade action, `post-install.sh`, write the registry, delete the old version
   (`strategy_commit`) and the download. The upgrade action is the install, unless the strategy needs another one
   (D126).
7. Correct the recorded version of modules that were upgraded without `mp` (D122). Print the summary; exit non-zero when
   any module failed.

## Remove flow

1. Resolve arguments to IDs; a recorded ID wins over an alias (D64). An unknown argument stops the run with exit 2. Skip
   modules that are not recorded.
2. Load every target and build the plan: what the strategy recorded, the other packages that APT would remove, the
   remove hooks and, with `--purge`, the matching purge paths. A module on hold fails (D119). When a target failed up to
   here, stop: nothing is removed (D90).
3. Print the plan and confirm; `--purge` asks for the word `PURGE` (`-y` skips either). The plan lists the programs that
   run from an install folder, and the question says so (D135).
4. Take the lock (D14). Cache sudo, when a recorded strategy or a remove hook needs it (D102).
5. For each module: check again that it is not on hold, `pre-remove.sh`, strategy, the purge paths that were confirmed
   (D93), `post-remove.sh`, delete the registry files. A failed module keeps them, so a second run can finish it.
6. Print the summary; exit non-zero when any module failed. No `apt-get update` follows (D97).

## Milestones

Each milestone is a phase with its own spec in `docs/specs/` (see `docs/specs/README.md`).

1. Core: conf parser, logging, args, test harness, contract tests, `mp list`, `mp info`.
2. APT family: `native`, `ppa`, `apt` sources; `package` strategy; questions and answers; `mp install`, `plan`,
   `remove`.
3. Downloads: `github` and `gitlab` sources; `deb`, `binary`, `archive` strategies; `outdated`, `upgrade`.
4. `external` with `resolve.sh`, the jetbrains and hashicorp resolvers; hook records; `venv`, `git` strategies.
5. Port the v1 catalog in batches by strategy, each batch with its contract tests green.
6. `mp-ui`, `gen-catalog`, `doctor`, completion, `install.sh`; cut over `main`.

## Open questions

- Whether the answers file should also hold global options such as `-y` defaults.
