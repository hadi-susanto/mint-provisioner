# 02f: APT, PPAs and Repositories

Status: Implemented. Branch: `v2/02f-apt`. Depends on 02a.

## Goal

Wrap every APT operation of the `native`, `ppa` and `apt` sources: update, install, remove, and adding or removing a PPA
or a third-party repository. All of it is tested against mocks; `mp install` (02g) is the first user.

## Scope

In scope:

- `lib/pkg/`: `apt.sh`, `apt-repo.sh`, `ppa.sh`.
- `system.sh`: `ubuntu_codename`.
- `registry.sh`: the key `PPA` goes, because a PPA is recorded like any other repository (D83).
- `schema.sh` and `docs/schema.md`: `REPO_COMPONENT` becomes optional, for flat repositories.

Out of scope: `apt-cache policy` and upgrades (03); installing a `.deb` file (03); placeholders for the Ubuntu release
(05).

This spec and 02e do not depend on each other and may be implemented in either order.

## Design

Every function that acts for a module takes the module ID first, for its messages. A function that creates something
adds it to the caller's `<record_name>`, an associative array that later goes to `registry_write`.

### Packages: `apt.sh`

| Function | Behavior |
|---|---|
| `apt_install <id> <package>...` | `sudo apt-get install -y` |
| `apt_remove <id> [--purge] <package>...` | `sudo apt-get remove -y`, or `purge` |
| `apt_remove_preview <id> <result_name> <package>...` | Fills the packages that APT would remove besides the given ones |
| `apt_require <id> <command>...` | 1 with an install hint when a command is missing (D37) |
| `apt_mark_stale` | Notes that the configured sources changed |
| `apt_update_if_needed` | Runs `sudo apt-get update` when needed (D19) |

- An update is needed when the sources changed since the last update of this run, or when no update ran yet and the
  lists are older than 7 days. Several modules that each add a repository therefore each get their update.
- The age is that of `/var/lib/apt/lists/partial`, found with `mp_system_path` (D13). `apt-get update` changes this
  folder on every run, but not always `lists` itself. A missing folder counts as old.
- A failed update is a warning and never an error: a broken source of the user's own must not block a module.
  `apt_repo_check` decides whether the module's own repository was downloaded (D86).
- `apt-get` keeps the stdin, stdout and stderr of `mp`. `-y` answers only APT's own question, which the confirmed plan
  already covers; `debconf` and `dpkg` may still ask (D82).
- When an install or removal fails and stdin is not a terminal, the error also suggests `sudo dpkg --configure -a` from
  a terminal: a question that nobody could answer leaves the package half-installed.
- Install and remove pass `-o DPkg::Lock::Timeout=120`. Otherwise `apt-get` fails at once while the Update Manager or
  `unattended-upgrades` holds the lock.
- `apt_remove_preview` reads the `Remv` and `Purg` lines of `apt-get -s remove`, which needs no sudo. `-y` would
  otherwise remove packages that depend on the module's without a word; `mp remove` shows them in its plan (02h).
- `apt-get autoremove` is never run: it could remove packages that `mp` did not install.

### Repositories: `apt-repo.sh`

| Function | Behavior |
|---|---|
| `apt_repo_add <id> <config_name> <work_dir> <record_name>` | Adds the repository of the module, and records `APT_SOURCE` and `APT_KEY` |
| `apt_repo_check <id> <source_path>` | 1 with an error when APT has not downloaded the package list of this source file |
| `apt_repo_undo <id> <work_dir>` | Puts back what `apt_repo_add` changed; does nothing when it changed nothing |
| `apt_repo_remove <id> <source_path> <key_path>` | Deletes the recorded files |

`apt_repo_add` reads `REPO_KEY_URL`, `REPO_URL`, `REPO_SUITE` and `REPO_COMPONENT` from the loaded `module.conf` (D56:
easily swapped strings are better passed by name), after placeholders are replaced. Temporary files and the copies for
`apt_repo_undo` go into `<work_dir>`, the module's work directory, which `hook_cleanup` deletes.

1. Find out whether the repository is already configured (below). When the user's own source serves it, stop here.
2. Download the key with `curl -fsSL` and pass it through `gpg --dearmor`, which also accepts a binary key. It accepts
   some other binary files too, so `gpg --show-keys` must find a key in the result.
3. Copy the files that will be replaced into `<work_dir>`.
4. Write the key with `system_write`, then `/etc/apt/sources.list.d/mp-<id>.sources`:

   ```
   Types: deb
   URIs: https://packages.microsoft.com/repos/code
   Suites: stable
   Components: main
   Architectures: amd64
   Signed-By: /etc/apt/keyrings/mp-vscode.gpg
   ```

5. Read the configured sources again. One bad file makes APT refuse every source, so when they cannot be read any more,
   the change is undone and the module fails.
6. Record `APT_SOURCE` and `APT_KEY`, and mark the lists stale.

- A failure in any step undoes the earlier ones, so no key or source stays behind without a record.
- `Architectures` is `dpkg --print-architecture`, which avoids warnings on systems with `i386` enabled.
- `REPO_COMPONENT` may hold several components separated by spaces.
- **Flat repositories**, such as those of the openSUSE Build Service, have a suite that ends in `/` and no component.
  APT refuses a file that has both, and one without a component for any other suite. Both mistakes are errors when the
  module is loaded, unless the suite holds a placeholder, and always in `apt_repo_add`.
- `curl` is called directly: `pkg` may not source `fetch`. A missing `curl` or `gpg` fails the module and names the
  package to install (D37).

#### Repositories that are already configured

APT refuses all sources when two of them have the same URL and suite but another `Signed-By`. `apt_repo_add` therefore
asks APT first (D84):

```bash
apt-get indextargets --no-release-info \
    --format '$(REPO_URI)|$(RELEASE)|$(COMPONENT)|$(SOURCESENTRY)' 'Created-By: Packages'
```

This needs no sudo and no earlier update, reads `.list` and `.sources` files, and leaves out disabled entries. URLs are
compared without the scheme and a trailing slash, and `ppa.launchpad.net` equals `ppa.launchpadcontent.net`. A flat
repository has no component; APT then prints the text `$(COMPONENT)`.

The first row that applies counts:

| Found | Action |
|---|---|
| `mp-<id>.sources` | Replaced and recorded, whatever its URL: only `mp` uses this name (D20). With the same URL and suite it keeps its key path, which may be a shared one (D85) |
| `mp-<other>.sources` with the same URL and suite | The module gets its own source file, with the key path of the other one (D85) |
| Another file, with every component | Used as it is; nothing is written or recorded, so `mp remove` leaves it alone (D15) |
| Another file, without one of the components | The module fails and names the file and the missing component |
| Nothing | Both files are written |

- `mp` knows only its own files. Whether the user, v1 or a package wrote another file makes no difference.
- A key path taken from another module does not stop the key from being downloaded again, so a renewed key arrives.
- When APT cannot read the sources before the change, the module fails with APT's message.
- An entry that the user disabled is not seen. Enabling it again later can conflict with the file of `mp`.
- A package may write its own source while it is installed, as Chrome does. Its module prevents that in a hook (05).

#### Check after the update

`apt-get update` returns 0 when a server cannot be reached, and an error when an unrelated source is broken. Its status
therefore says nothing about the module. Ignoring it is not safe either: many PPAs offer a newer version of a package
that Ubuntu has too, and APT would silently install the old one.

`apt_repo_check` runs the same `indextargets` command without `--no-release-info`, which lists only downloaded sources,
and looks for the URL, suite and every component of the file. The file name would not do: when two modules use the same
component, APT lists only one of the files. It is called only for a source that `mp` recorded.

#### Removing

`apt_repo_remove` deletes the source first, then the key, and marks the lists stale. The key stays while another
`mp-*.sources` file names it in `Signed-By`. Files that are already gone are not an error. It refuses a source other
than `mp-<id>.sources`, and a key that is not `/etc/apt/keyrings/mp-<module ID>.gpg`.

### PPAs: `ppa.sh`

`ppa_add <id> <ppa> <work_dir> <record_name>` turns a PPA (`owner/name`) into an APT repository. `add-apt-repository`
is not used (D83).

1. Read `signing_key_fingerprint` with `curl` and `jq` from
   `https://api.launchpad.net/1.0/~<owner>/+archive/ubuntu/<name>`. Not found, private, or without a key is an error.
2. Check that `https://ppa.launchpadcontent.net/<owner>/<name>/ubuntu/dists/<codename>/InRelease` exists. Otherwise the
   PPA does not support this Ubuntu release, and the error says so.
3. Call `apt_repo_add` with an array of its own:

| Key | Value |
|---|---|
| `REPO_URL` | `https://ppa.launchpadcontent.net/<owner>/<name>/ubuntu` |
| `REPO_SUITE` | The codename |
| `REPO_COMPONENT` | `main` |
| `REPO_KEY_URL` | `https://keyserver.ubuntu.com/pks/lookup?op=get&options=mr&search=0x<fingerprint>` |
| `REPO_KEY_FINGERPRINT` | The fingerprint |

`REPO_KEY_FINGERPRINT` is not a `module.conf` key. When it is set, `gpg --show-keys --with-colons` must show exactly one
primary key, with this fingerprint. APT trusts every key in the file, so one more next to the right key is refused.
`gpg` gets a `--homedir` inside `<work_dir>`, because it would otherwise create files in `~/.gnupg`.

A PPA is checked, undone and removed with the functions of `apt-repo.sh`; there is no `ppa_remove`.

`ubuntu_codename <result_name>` in `system.sh` reads `UBUNTU_CODENAME` from `/etc/os-release` as data, never with
`source`. On Linux Mint `VERSION_CODENAME` is Mint's own name (`zena`), which no PPA has. A missing key is an error.

## Tests

| File | Covers |
|---|---|
| `test_apt.sh` | Update policy (fresh, old, missing folder, stale, again after a second source, not twice without a change), failed update is a warning, install, remove, purge, lock timeout, hint after a failure without a terminal, stdin passed on, preview with and without other packages |
| `test_apt_repo.sh` | Both files and their content under `MP_SYSTEM_ROOT`; bad key, failed download, missing `curl` and `gpg`; flat repository, several components; every row of the table above, in both file formats, with another scheme, trailing slash and PPA host, and not for a longer name that starts the same; sources unreadable before and after the change; undo of new and replaced files and after each failing step; check downloaded and not; removal, shared key kept and then removed, foreign paths refused |
| `test_ppa.sh` | Files and record, not found, private, no key, wrong fingerprint, release not supported, PPA that the user has, malformed `owner/name` |
| `test_system.sh` | New cases: codename on Mint and Ubuntu, missing key and file |
| `test_schema.sh`, `test_module.sh` | New cases: `REPO_COMPONENT` optional, required for a normal suite, refused for a flat one |
| `test_registry.sh` | `PPA` is an unknown key |

## Decisions

- **D19:** `apt-get update` runs only when needed: when the lists are over 7 days old, and after sources changed since
  the last update of the run.
- **D20:** Third-party repositories use deb822 `.sources` files and keys in `/etc/apt/keyrings/`, both named `mp-<id>`,
  so `mp` only ever removes its own files.
- **D82:** `--non-interactive` covers only the questions of `mp`. APT, `debconf` and `dpkg` behave as they always do and
  may still ask; `mp` warns about it. Silencing them needs different switches for each, and would decide about the
  user's edited configuration files. A hook can answer `debconf` questions in advance, and a user who needs unattended
  runs can set `force-confdef` and `force-confold` in `/etc/dpkg/dpkg.cfg.d/`.
- **D83:** `mp` writes the source of a PPA itself. Linux Mint has its own `add-apt-repository`: it has no `--no-update`,
  and reports success when the key import or a removal failed. Launchpad gives the fingerprint of the key, so
  `module.conf` needs only `owner/name`.
- **D84:** A repository that is already configured under another file name is used and not recorded. A second file with
  another key path would make APT refuse every source, and `mp` removes only what it created (D15).
- **D85:** Modules that share a repository each have their own source file and one key path. APT accepts that, each file
  can have its own components (`mysql`, `mysql-tools`), and no module edits the file of another one.
- **D86:** After an update, `mp` checks that the module's own source was downloaded, instead of relying on the status of
  `apt-get update`.

## Design changes

Applied to `docs/v2-design.md`: `REPO_COMPONENT` optional, PPAs recorded as `APT_SOURCE` and `APT_KEY` (D83), and the
meaning of `--non-interactive` (D82).

## Open questions

None. The placeholders `{UBUNTU_CODENAME}` and `{UBUNTU_VERSION}` are added in 05, with the first module that needs
them.
