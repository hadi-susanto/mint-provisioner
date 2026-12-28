# 03a: Versions and `mp outdated`

Status: Implemented. Branch: `v2/03a-outdated`. Depends on 02h.

## Goal

Tell which installed modules have a newer version, first for the `package` strategy. Later parts add their sources
inside the same function, so the commands that call it do not change.

## Scope

In scope:

- `lib/dispatch/source.sh`: every choice by `SOURCE`, as `strategy.sh` does for `STRATEGY`.
- `lib/dispatch/detect.sh`: `plan_detect` moves here as `detect_module`. `source.sh` needs it, and `plan.sh` will need
  `source.sh` (03d), so it cannot stay in `plan.sh`.
- `apt.sh`: `apt_candidates`, and `apt_lists_old`, public now. `dpkg.sh`: `dpkg_load`, `dpkg_forget`,
  `dpkg_held` and `dpkg_newer`.
- `strategy.sh`: `strategy_check_change` (D98). `resolver.sh`: `resolve_recorded`.
- The key `UPDATE` of `module.conf` goes (D117).
- `cmd/outdated.sh`, its router line and help section; `mp info --latest`; `docs/commands.md`.

Out of scope: `mp upgrade` (03b); releases, parallel workers and `--jobs` (03d); `external`, `pypi` and `git` (04).

## Design

### Finding the states: `lib/dispatch/source.sh`

Finding a version needs `lib/pkg/` and later `lib/fetch/`, which `lib/core/` may not use, so this library belongs to
`dispatch`. A new source adds its library and one line in each `case`.

| Function | Behavior |
|---|---|
| `source_check <id> <source>` | 1 with an error when the source is not supported yet |
| `source_find_states <ids_name>` | Fills the three arrays below for all modules at once; 1 when a module has the state `error` |

It takes all modules in one call, never one at a time, so that it can choose how to look them up: APT modules together
in this part, network sources in parallel from 03d on (D113). Results are library-owned and keyed by module ID:

| Array | Content |
|---|---|
| `SOURCE_STATE` | `up-to-date`, `outdated`, `held`, `missing` or `error` |
| `SOURCE_INSTALLED` | The installed version, or empty |
| `SOURCE_LATEST` | The latest version, or empty |

| State | When |
|---|---|
| `held` | There is a newer version, but a package that has one is on hold (D116). A message names `sudo apt-mark unhold <package>` |
| `missing` | The module is not recorded, or recorded but not installed any more |
| `error` | The registry entry does not load, the recorded `STRATEGY` differs from the catalog (with the hint of D98), detection failed, or the latest version was not found. Always logged; the other modules go on |

The modules must be valid: the resolver has already logged those with a broken `module.conf`, and the commands show them
as `error` without passing them on.

Steps, all in the main process:

1. Load the registry entry of every module, and check the strategy.
2. `dpkg_load` with the recorded packages of all modules, then `detect_module` for each. `installed.sh` hooks run here
   and never in a subshell, because `hook_env` creates a directory that only the `EXIT` trap of the command deletes.
3. `apt_candidates` with the recorded packages of all modules that are left, then compare.
4. `dpkg_forget`, so that nothing that installs packages later reads old data.

### APT sources (`native`, `ppa`, `apt`)

- A module is outdated when any recorded package has a newer candidate. `SOURCE_INSTALLED` and `SOURCE_LATEST` are then
  both those of the first such package, or of the first one on hold; otherwise both are those of the first package.
- A recorded package that is not installed is ignored, which only happens to a module with an `installed.sh`. When none
  is installed, the state is `error`.
- The comparison is that of `dpkg --compare-versions`, called only when the two versions differ as text.
- `apt_candidates <result_name> <package>...` fills an associative array from one `LC_ALL=C apt-cache policy` call. APT
  leaves out a package that it does not know, without an error, and prints `(none)` when there is no candidate. Neither
  gets a key, and the module has the state `error`.
- `dpkg_load <package>...` reads all packages with one `dpkg-query`, and `dpkg_version`, `dpkg_installed` and
  `dpkg_removable` use what it kept until `dpkg_forget`. Status 1 means that some packages are unknown; the rows of the
  others are still valid.
- `apt-cache policy` reads the package lists on disk, and `mp outdated` never uses sudo to update them. When they are
  over 7 days old and an APT module is checked, `source_find_states` warns once in a run that newer versions may be
  missing, and names `sudo apt-get update`.

### `mp outdated`

`mp outdated [<id|alias>...] [--porcelain] [-h]`

- Without arguments, checks every recorded module, with `resolve_recorded <ids_name> <invalid_name>`. One that left the
  catalog is skipped with a warning, as in `mp upgrade`. When nothing is recorded, it says so on stderr and exits 0.
- A module with the state `missing`, named or not, is skipped with a warning that names `mp install`. This is not a
  failure.
- Table, in input order: `ID`, `INSTALLED`, `LATEST`, `STATE`; an unknown version is `-` (D51). `--porcelain` rows for
  outdated modules only: `id<TAB>installed<TAB>latest`. Never prompts.
- Exit 0 even when modules are outdated; 1 when a module has the state `error`; 2 for an unknown module.

### `mp info --latest`

Adds the latest version to the last line, and the row `LATEST_VERSION` to `--porcelain` (D9). Each target is looked
up on its own, once its installed state is known: `mp info` is for few modules, and one call for all would detect them
and report their problems twice. Without the option, `mp info` does not look it up.

For a module that is not installed, nothing is added: the repository of a module that is not installed
is not configured, so APT does not know its version. A failed lookup still shows the module, and the exit status is 1.

## Tests

| File | Covers |
|---|---|
| `test_source.sh` | Every state; a package on hold with and without a newer version; the error of each source that does not exist yet; several packages with only the second outdated, and its versions shown; a broken registry entry beside a good one; exactly one `apt-cache` and one `dpkg-query` call for several modules; results of an earlier call gone |
| `test_detect.sh` | The cases of `plan_detect`, moved |
| `test_resolver.sh` | New cases: every recorded module, one that left the catalog, no catalog |
| `test_schema.sh`, `test_module.sh` | Without `UPDATE` |
| `test_strategy.sh` | New cases: changed strategy |
| `test_apt.sh` | New cases: candidates, unknown package, `(none)`, age of the lists |
| `test_dpkg.sh` | New cases: kept rows, an unknown package among known ones, a new query after `dpkg_forget`, holds, comparing versions |
| `test_outdated.sh` | Order, porcelain, errors, exit codes, old lists, nothing recorded, left the catalog, not installed any more, named but never installed, changed strategy |
| `test_info.sh` | New cases: `--latest`, not installed, and no lookup without it |

## Decisions

- **D29:** For a source with releases, "outdated" means the latest release version differs from the recorded one, not
  that it is greater, so a re-tag or a withdrawn release is offered too (03d). A missing registry `VERSION` counts as
  outdated. APT sources compare versions, because APT itself never offers an older candidate.
- **D98:** A module whose strategy changed in the catalog is not upgraded or reinstalled in place; the user removes it
  first. Converting between any two strategies would need code for each pair.
- **D113:** APT modules are looked up with one `apt-cache policy` and one `dpkg-query` for all of them, not by parallel
  workers. For 100 packages, `apt-cache policy` took 9.2 s one by one, 1.8 s with 6 workers and 0.3 s as one call;
  `dpkg-query` took 2.6 s one by one and 0.03 s as one call. Workers are only for network sources (D32, 03d).
- **D116:** A module with a newer version of a package on hold (`apt-mark hold`) has the state `held`, not `outdated`.
  `apt-get install -y --only-upgrade` refuses the whole module then ("Held packages were changed and -y was used without
  --allow-change-held-packages"), so it would fail in every `mp upgrade`. It is in the table but not in `--porcelain`,
  and `mp upgrade` skips it (03b). `mp` never overrides a hold, because the user set it on purpose. The state
  is for every module: for packages it is the hold of APT, and 03c adds a hold for the other strategies.
- **D117:** `module.conf` has no `UPDATE`, which 01c took over from v1 (`UPDATE_MODE="none"`). Only `nerd-font` and
  `cudatext` used it there: the first can be compared by its recorded release, and the second is not ported. Not
  upgrading a module is the choice of the user (D116), not of its author.

## Design changes

Applied to `docs/v2-design.md`: `detect` and `source` in the list of `lib/dispatch/`; the states of `mp outdated`; no
`UPDATE` (D117).

## Open questions

None.
