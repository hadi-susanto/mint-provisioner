# 01c: Modules, Schema and Resolver

Status: Draft. Branch: `v2/01c-modules`. Depends on 01b.

## Goal

Load and validate every `module.conf` against the schema, resolve command arguments to module IDs, and add the
contract tests over the real catalog. The catalog is still empty, so the contract tests pass now and guard every
module that phase 05 ports. No command uses these libraries yet.

## Scope

In scope:

- `lib/core/`: `id.sh`, `schema.sh`, `module.sh`, `resolver.sh`; `category.sh` switched to `id.sh` and gains
  `category_exists <id>` (valid ID, regular file, no symlink; the file is not parsed).
- `docs/schema.md`: the `module.conf` keys per source and strategy, with meaning and status, for module authors.
- Harness: `MP_MODULES` points to an empty `$SANDBOX/modules` by default.
- `tests/lib/contract.sh`; `test_id.sh`, `test_schema.sh`, `test_module.sh`, `test_resolver.sh`, `test_contract.sh`.

Out of scope:

| Item | Spec |
|---|---|
| `mp` exporting `MP_MODULES` (D2), `mp list`, `mp info` | 01d |
| `questions.json`, placeholder (`{NAME}`) validation | 02 |
| Value checks of keys whose source or strategy arrives later (`SHALLOW`, `RELEASE_TYPE`, `RESOLVER`, ...) | 03, 04 |
| Rules that depend on hooks or `RESOLVER` values (`resolve.sh`, `PRODUCT_CODE`, the `script` strategy's hooks) | 04 |

## Design

### IDs: `id.sh`

`id_is_valid <text>` returns 0 when the text matches the ID format `^[a-z0-9][a-z0-9-]*$`, with `local LC_ALL=C`. It is
the only place that holds the pattern: `category.sh`, `schema.sh` and `module.sh` call it.

### Schema: `schema.sh`

Holds, as `readonly` arrays, the keys `module.conf` allows, which of them repeat and which are required, per source and
strategy. All sources and strategies of the design are listed now, even those implemented in later phases, so the
contract tests cover the whole catalog from the start.

Common keys, in this order:

| Key | Required | Repeatable |
|---|---|---|
| `NAME`, `DESCRIPTION`, `CATEGORY` | yes | |
| `TAG` | | yes |
| `VENDOR`, `HOMEPAGE` | | |
| `ALIAS` | | yes |
| `CLI` | | |
| `SOURCE`, `STRATEGY` | yes | |
| `UPDATE` | | |
| `PURGE_PATH` | | yes |

Source keys:

| `SOURCE` | Required | Optional | Repeatable |
|---|---|---|---|
| `native` | `PACKAGE` | | `PACKAGE` |
| `ppa` | `PPA`, `PACKAGE` | | `PACKAGE` |
| `apt` | `REPO_KEY_URL`, `REPO_URL`, `REPO_SUITE`, `REPO_COMPONENT`, `PACKAGE` | | `PACKAGE` |
| `github` | `REPOSITORY`, `ASSET` | `SHA256_ASSET`, `ASSET_EXTRA` | `ASSET_EXTRA` |
| `gitlab` | `REPOSITORY`, `ASSET` | `SHA256_ASSET` | |
| `external` | | `RESOLVER`, `PRODUCT_CODE`, `RELEASE_TYPE`, `PRODUCT` | |
| `pypi` | | | |
| `git` | `REPOSITORY_URL` | `BRANCH`, `SHALLOW` | |

Strategy keys and valid sources:

| `STRATEGY` | Valid sources | Required | Optional | Repeatable |
|---|---|---|---|---|
| `package` | `native`, `ppa`, `apt` | | | |
| `deb` | `github`, `gitlab`, `external` | `DEB_PACKAGE` | | |
| `archive` | `github`, `gitlab`, `external` | | `ARCHIVE_ROOT`, `BIN`, `DESKTOP_EXEC`, `DESKTOP_ICON`, `DESKTOP_CATEGORIES`, `DESKTOP_WM_CLASS`, `KEEP_PATH` | `BIN`, `KEEP_PATH` |
| `binary` | `github`, `gitlab`, `external` | `BIN_NAME` | | |
| `pipx` | `pypi`, `github` | `PIPX_PACKAGE` | `PIPX_INJECT`, `PIPX_PYTHON` | `PIPX_INJECT` |
| `git` | `git` | | | |
| `script` | any | | | |

`PIPX_PACKAGE` is the pipx package name, required by the `pipx` strategy (D49): `pipx uninstall` and `pipx inject`
need it whatever the source. With `SOURCE=pypi` it is also the name looked up on PyPI; with `SOURCE=github` the install
spec comes from `REPOSITORY` and the release tag (04). The `pypi` source has no keys of its own.

`schema_keys <source> <strategy>` fills the library-owned arrays `SCHEMA_ALLOWED`, `SCHEMA_REPEATABLE` and
`SCHEMA_REQUIRED` (the `AGENTS.md` exception for three or more results), reset at each call, in the order above:
common keys, then source keys, then strategy keys. `mp info` shows keys in that order. It returns 1 when the source,
the strategy or their pair is invalid. `schema_all_keys <keys_name> <repeatable_name>` lists every key the schema
knows and every key that repeats somewhere, for the first read of a module; the lists are built once and cached. `schema_has_source` and
`schema_has_strategy` check a value, and `SCHEMA_SOURCES`/`SCHEMA_STRATEGIES` list the valid ones for messages.

`docs/schema.md` documents the same schema for module authors: format rules, common keys, each source and strategy
with its keys, meaning and status (the phase from which it installs), the pair matrix and examples. It is hand-written,
and `test_schema.sh` fails when it and `schema.sh` disagree.

Value checks done in this phase:

- `SOURCE`, `STRATEGY` and their pair are valid; required keys are present ("required" means present, D47).
- `ALIAS`, `TAG`, `VENDOR` and `CATEGORY` pass `id_is_valid` (D5).
- `UPDATE`, when present, is `none`; `HOMEPAGE`, when present, starts with `https://`. `HOMEPAGE` is optional.
- No value contains a tab, so every value is safe in porcelain output.

### Modules: `module.sh`

The functions read the directory from `MP_MODULES` when called, and log `MP_MODULES is not set` and return 1 when it
is unset or empty, as `category.sh` does with `MP_CATEGORIES`. Pattern matching and sorting use `local LC_ALL=C`.

- `module_ids <result_name>`: directories in `MP_MODULES` whose name passes `id_is_valid`, in byte order. Symlinks and
  other entries are ignored, whatever the caller's glob options.
- `module_load <id> <result_name>`:
  1. Checks the ID (`invalid module ID: <id>`) and that `modules/<id>/` is a directory and `module.conf` a regular file,
     neither a symlink (`[<id>] module not found`).
  2. Reads `module.conf` once with `conf_read`, allowing every key the schema knows and treating every repeatable key
     as repeatable. Typos and malformed lines get the parser's `file:line` errors.
  3. Reports a missing `SOURCE` or `STRATEGY` as a missing required key, and an invalid value or pair as
     `[<id>] invalid SOURCE/STRATEGY pair: native/deb`; the key checks below are then skipped.
  4. Calls `schema_keys` and reports each key that is valid in the schema but not for this pair, without a line
     number (D50): `[<id>] module.conf: key ASSET is not valid with SOURCE=native STRATEGY=package (allowed: ...)`.
     Repeats need no check here: a key that repeats anywhere repeats wherever it is allowed (a schema rule
     `test_schema.sh` checks), and the parser already rejects repeats of every other key.
  5. Runs the value checks and checks `CATEGORY` with `category_exists` (`[<id>] unknown category: <id>`).

  All errors other than the parser's start with `[<id>]`. Returns 1 when the module is missing or invalid.
- `module_load_all <ids_name> <errors_name>`: loads every module. `ids_name` receives the valid IDs, `errors_name` the
  invalid ones, both in byte order. Every invalid module's errors are logged. It then checks aliases across the
  catalog:
  - An alias equal to any module folder's ID (valid or not) makes the module with the alias invalid:
    `[a] alias code is also the ID of module code`.
  - An alias shared by two or more modules makes all of them invalid: `[a] alias code is also used by module b`.
  - A module made invalid this way moves from `ids_name` to `errors_name`.

  It publishes library-owned result arrays keyed by ID, reset at the start of each call, for valid modules only:
  `MODULE_NAME`, `MODULE_DESCRIPTION`, `MODULE_CATEGORY`, `MODULE_VENDOR`, `MODULE_TAGS`, `MODULE_ALIASES`
  (newline-joined), `MODULE_SOURCE`, `MODULE_STRATEGY`. The category check is a file test per module, cheaper than
  listing the folder.

### Resolver: `resolver.sh`

`resolve_targets <ids_name> <invalid_name> <arg>...`

- Calls `module_load_all`; the `MODULE_*` arrays stay filled for the caller. Any command that resolves arguments
  therefore reports every invalid module in the catalog; the contract tests keep the shipped catalog free of them.
- Each argument is a module ID or an alias of a valid module, matched exactly: `VSCode` is not `vscode`. An ID
  resolves even when its module is invalid; `invalid_name` then lists it, so the command does not have to find out
  by loading it again, which succeeds for an alias collision. Anything else, a category name
  included, logs `module not found: <arg>` (D7). Every argument is checked before returning, then it returns 2 if any
  failed.
- Results keep the order of the arguments, without duplicates: `code vscode` resolves once, to `vscode`. An empty
  argument list is the caller's usage error.

### Contract tests: `tests/lib/contract.sh`, `test_contract.sh`

`tests/lib/contract.sh` holds the contract checks as functions that take a catalog folder (`modules/` and
`categories/` inside it), so they can run on the real catalog and on sandbox catalogs:

- Every entry in `modules/` other than `README.md` is a module folder with a valid ID, and every entry in
  `categories/` other than `README.md` is a valid `<id>.conf`. A folder such as `VSCode/` is never skipped silently.
- `module_load_all` finds no invalid module (this covers parsing, keys, values, categories and aliases).
- Every category file loads and is used by at least one module.
- Every `*.sh` file under `modules/`, except `modules/<id>/lib.sh` (sourced, so it may not set shell options), has
  `#!/usr/bin/env bash` on line 1 and exactly `set -euo pipefail` on line 2.

`test_contract.sh` runs them on the real catalog, which passes while empty, and on sandbox catalogs that are empty,
valid and broken. ShellCheck runs through `tools/check`. The `questions.json` and placeholder checks join in 02, the
`script` hook check in 04, and `tools/gen-catalog --check` in 06.

## Tests

| File | Covers |
|---|---|
| `test_id.sh` | Valid and invalid IDs, including uppercase, `_`, leading `-`, empty, and a UTF-8 locale |
| `test_schema.sh` | `schema_keys` arrays and their order for each source and strategy, invalid values and pairs, reset between calls, `schema_all_keys`; every repeatable key repeats wherever it is allowed; every table lists exactly the sources or strategies; `docs/schema.md` lists exactly the schema's sources, strategies, keys, required and repeatable marks and valid sources |
| `test_module.sh` | Discovery rules (symlinks, invalid names, glob options); every value check; missing `SOURCE`/`STRATEGY`; invalid pair; a key valid elsewhere but not for the pair, also when repeated; unknown category; alias collisions (with an ID, shared by two and three modules, with an invalid module's ID); `module_load_all` result arrays, reset and error list; `MP_MODULES` unset; callers' variable names |
| `test_resolver.sh` | ID, alias, invalid module's ID and the invalid list (alias collision included), category name rejected, case mismatch, unknown, order and duplicates, exit 2 after all errors, result arrays filled; callers' variable names (`ids`, `targets`) for the nameref |
| `test_contract.sh` | The real catalog; sandbox catalogs that are empty (pass), valid (pass), and broken in each rule (fail), including `lib.sh` exempt and a stray folder |
| `test_category.sh` | Still passes after the switch to `id.sh`; `category_exists` |

## Decisions

- **D5:** `ALIAS`, `TAG`, `VENDOR` and `CATEGORY` use the ID format. Porcelain output can then join them with commas,
  and they are safe in file names and completion.
- **D7:** Commands that take modules accept only IDs and aliases; an unknown argument fails the whole command with
  exit 2 before any work. Listing commands skip an invalid module, log it, and exit 1 at the end, so one broken
  module never hides the rest.
- **D49:** `PIPX_PACKAGE` belongs to the `pipx` strategy and is the pipx package name, required whatever the source.
  Removal and injection always need it; only `SOURCE=pypi` also uses it as the PyPI name.
- **D50:** A module is read once, with every schema key allowed. A key that is valid in the schema but not for the
  module's source and strategy is reported with the module and key but without a line number. Catalog modules are
  curated, so this error is rare, and a second read only to find its line is not worth it.

## Design changes

To apply to `docs/v2-design.md` on `main-v2` once this spec is accepted:

- Sources table: `pypi` has no extra keys; strategies table: `pipx` requires `PIPX_PACKAGE`, the pipx package name
  (D49).
- `HOMEPAGE` stays optional (closes the 01 open question).
- Strategies table: the `archive` key `KEEP` is renamed `KEEP_PATH`, pairing with `PURGE_PATH`: a path relative to
  the install folder, copied from the old tree into the new one on upgrade.

## Open questions

None.
