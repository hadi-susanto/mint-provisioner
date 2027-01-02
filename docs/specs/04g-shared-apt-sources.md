# 04g: Shared APT Sources

Status: Implemented. Branch: `v2/04g-shared-apt-sources`. Depends on 04f and batch 5d. Comes before batch 5e.

## Goal

Modules with the same APT repository share one source file, as in v1. The file stays until the last of them is removed,
which v1 did not do.

Today each module writes its own file (D85). APT accepts that, but warns when two files have the same component.
Measured in a VM with Linux Mint 22.3, for each `apt-get update`:

| Files of one repository | Warnings |
|---|---|
| Two, with the same component (`brave-browser`, `brave-origin`) | 16 |
| Two, with overlapping components | 16 |
| Two, with different components (`mysql`, `mysql-tools`) | 0 |
| One | 0 |

With 16 lines for each further file, all 18 ArtCraft apps would give about 270.

## Scope

In scope:

- `APT_SOURCE_NAME`, an optional key of `SOURCE=apt`.
- `lib/pkg/apt-repo.sh` and `lib/strategy/package.sh`: write, keep and delete a shared file.
- One update of the package lists for all modules of a command that share a repository.
- The three `brave-origin` modules, which are the first to use it.

Out of scope:

- `mysql` and `mysql-tools`. They have different components and get no warnings, so they keep two files with one key
  path (D85).
- PPAs. No two modules use the same one.
- The modules of 5e and 5f, which set the key when they are written.

## Design

### The key

`APT_SOURCE_NAME` names the files of the repository: `mp-<name>.sources` and `mp-<name>.gpg`. Without it, the name is
the module ID, as today. It has the format of a module ID.

```text
# modules/brave-origin/module.conf
APT_SOURCE_NAME=brave-browser
```

| Modules | `APT_SOURCE_NAME` |
|---|---|
| `brave-origin`, `brave-origin-beta`, `brave-origin-nightly` | `brave-browser`, `brave-browser-beta`, `brave-browser-nightly` |
| `mkvtoolnix-gui` (5e) | `mkvtoolnix` |
| `pgadmin-web` (5e) | `pgadmin-desktop` |
| All 18 ArtCraft apps (5f) | `artcraft` |

The name may be the ID of another module, which then needs no change itself. That module does not have to be installed.

Modules with the same file name must have the same `REPO_KEY_URL`, `REPO_URL`, `REPO_SUITE` and `REPO_COMPONENT`.
Otherwise one would overwrite the repository of the other. A contract test checks it over the whole catalog; `mp` does
not check it again.

### Install

`apt_repo_add` uses the name instead of the module ID for both files. Everything else stays: a repository of the user is
used as it is (D84), an existing file of `mp` is replaced, and a failure puts the old file back. Each module records the
same `APT_SOURCE` and `APT_KEY`.

When the new source file and key equal those on disk, and this run has updated the package lists already, nothing is
written and the lists do not become stale. Otherwise one command with the 18 ArtCraft apps would run `apt-get update` 18
times. A separate command still updates them once: an older list may name packages that the repository no longer has.

### Remove

The registry tells who uses a file, as it already does for packages and keys:

- `__package_find_owners` also collects `APT_SOURCE`.
- When another recorded module has the same `APT_SOURCE`, `package_remove` keeps the source and the key, and logs who
  uses them.
- Otherwise `apt_repo_remove` deletes the source, and the key unless another source file uses it (D85).
- `apt_repo_remove` accepts every `mp-<name>.sources` with a valid name, not only that of the module.

`mp remove brave-browser` with `brave-origin` still installed shows:

```text
brave-browser  keep source  /etc/apt/sources.list.d/mp-brave-browser.sources (used by brave-origin)
brave-browser  keep key     /etc/apt/keyrings/mp-brave-browser.gpg (used by brave-origin)
```

When one command removes both, the plan shows `source` and `key`, and the last module deletes them.

### A name that changes

A module that gets another name later writes a new file in its next reinstall, and nothing would record the old one any
more. `mp` does not handle that. v2 has no release yet, and afterwards a new module takes the name of the existing one,
which stays as it is.

## Tests

| File | Covers |
|---|---|
| `test_apt_repo.sh` | The name is that of both files; undo puts shared files back; equal files need no second update in the same run, but a renewed key does, and so does a new run; an invalid path is refused |
| `test_package.sh` | The first removal keeps both files and names the other module, the last deletes them; the rows of the plan, also with both modules in one command |
| `test_install.sh` | Two modules in one command: one file, one `apt-get update`, both record it; then both are removed one by one |
| `test_module.sh`, `test_schema.sh` | An invalid name; only `SOURCE=apt` has the key |
| `test_contract.sh` | Modules with one file name and a different repository are refused |

In the VM: both Brave browsers of one channel give no warning. After one is removed, the other still gets its updates
from `mp outdated`. After the second, no file is left.

## Decisions

- **D184:** Modules name their shared repository with `APT_SOURCE_NAME`. `REPO_NAME` would read like the name of a Git
  repository, and `APT_SOURCE_FILENAME` like a whole file name. It replaces D85 for modules with the same component;
  D85 stays for different components. Other ways that were considered:
  - `mp` finds an existing file with the same repository by itself. Nobody would see in `module.conf` that two modules
    belong together, and the file would be named after whichever module came first.
  - One file with the components of all modules, as v1 did for MySQL. Every install and removal would edit a file of
    other modules, to solve something that gives no warnings.
- **D185:** A repository that has not changed does not make the package lists stale when this run has updated them.

## Design changes

Applied to `docs/v2-design.md`: `APT_SOURCE_NAME` in the keys of `SOURCE=apt`. Also to `docs/schema.md` (the key),
`docs/commands.md` (the row `keep source` of `mp remove`) and `05-catalog-port.md` (the names for 5e and 5f).

## Open questions

None.
