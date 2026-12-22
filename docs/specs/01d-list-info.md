# 01d: `mp list` and `mp info`

Status: Implemented. Branch: `v2/01d-list-info`. Depends on 01c.

## Goal

Add the first two working commands, both read-only: `mp list` and `mp info`, with table output and `--porcelain`.
Command tests get fixture catalogs. This completes phase 01.

## Scope

In scope:

- `mp` exports `MP_CATEGORIES` and `MP_MODULES`.
- `cmd/list.sh`, `cmd/info.sh`; their router lines and help sections.
- `lib/core/table.sh`; `color.sh` gains bold.
- `module.sh` and `category.sh` refuse a catalog folder that is not a folder (D52).
- Harness: `use_catalog`; `tests/fixtures/catalogs/`.
- `test_table.sh`, `test_list.sh`, `test_info.sh`, and new cases in `test_router.sh`, `test_module.sh` and
  `test_category.sh`.
- User docs: `docs/commands.md` for `mp list` and `mp info`, and its row in `docs/README.md`.
- Left over from 01c: apply its design changes (`KEEP_PATH`) to `docs/v2-design.md` and update its status.

Out of scope:

| Item | Spec |
|---|---|
| `mp list --installed`; registry data, installed state and questions in `mp info` | 02 |
| Latest version in `mp info` | 03 |
| Completion, `tools/gen-catalog` | 06 |

## Design

### `MP_CATEGORIES` and `MP_MODULES`

`mp` exports both, keeping a non-empty value that is already set and otherwise using `$MP_ROOT/categories` and
`$MP_ROOT/modules` (`${MP_MODULES:-...}`; D2). `list` and `info` are their first readers through `mp`; the libraries
have read them since 01b and 01c.

A non-empty value that is not a folder is an error, exit 1, never replaced by the default (D52):

| Value | Result |
|---|---|
| unset or empty | the clone's folder |
| a folder | used; with no modules in it, `mp list` prints only the header and exits 0 |
| a missing path, or a file | `MP_MODULES is not a folder: <value>`, exit 1 |

The same holds for `MP_CATEGORIES`, with its own name in the message. The check lives in the functions that already
report an unset variable (`__module_dir_set`, `__category_dir_set`), so later commands get it too; a library called
without `mp` still reports `MP_MODULES is not set`. Both commands list
the categories (`category_ids`) before loading modules, so a bad `MP_CATEGORIES` is one error, not one per module. The
two variables are independent.

### Router and help

The router's `case` gains `list` and `info`; `help.sh` gains their sections and lists them in the overview (D10).
Both scripts follow `__parse_args` → help → `__validate_options` → work, and end with `main "$@"`.

Each command parses its own options; there is no shared args library yet. An option takes its value as the next word
(`--category ide`); `--category=ide` is an unknown option. These are usage errors (exit 2): an unknown option, a value
that is missing, empty or starts with `-`, and a filter given twice.

### Tables: `table.sh`

`table_render <rows_name>` prints tab-separated rows on stdout as an aligned table. The first row is the header, bold
when `color_enabled 1`. Columns are separated by two spaces; the last column is not padded. Cells are split so that an
empty one keeps its column (not with `IFS=$'\t' read`, which merges consecutive tabs), and padded by characters, not
bytes. Nothing is truncated.

### `mp list`

`mp list [--category C] [--tag T] [--vendor V] [--porcelain] [-h]`

- Filters combine with AND. A `--category` with no category file is an error, `unknown category: <C>` (exit 2); an
  unknown tag or vendor just matches nothing.
- Table columns: `ID`, `NAME`, `CATEGORY` (the category ID). No description (D53). Rows sorted by ID. When nothing
  matches, the table prints only its header.
- `--porcelain` columns, tab-separated, no header, new columns only appended (D9): `id`, `category`, `name`, `vendor`,
  `tags` (comma-joined), `aliases` (comma-joined), `source`, `strategy`, `description`. An empty `vendor`, `tags` or
  `aliases` is `-` (D51). Nothing matches: no output.
- Invalid modules are logged and skipped; the command then exits 1 after printing the valid ones (D7), whether or not
  they would have matched the filters.

```
ID            NAME                CATEGORY
apache-maven  Apache Maven        dev
htop          htop                tui
vscode        Visual Studio Code  ide
```

### `mp info`

`mp info <id|alias>... [--porcelain] [-h]`

- No argument is a usage error (exit 2). An unknown argument fails the command with exit 2 before anything is printed
  (D7).
- A target that `resolve_targets` lists as invalid is not printed (its errors are already logged); the others are
  printed, then the command exits 1.
- Invalid modules that were not asked for are logged and do not change the exit code (D54).
- Per module, in argument order, one `Label: value` line each, with a blank line between modules:
  `ID`, `Name`, `Description`, `Category` (`<name> (<id>)`), `Vendor`, `Homepage`, `Aliases`, `Tags`, `CLI`, `Source`,
  `Strategy`, `Update`, `Purge paths`, then the source and strategy keys in schema order, labelled with their
  `module.conf` names. Labels are aligned within each module. Repeatable values are joined with `, `; absent optional
  keys are omitted; `{NAME}` placeholders print as written.
- A category file that does not load is logged; the line shows the category ID only, and the command exits 1.
- `--porcelain`: one `id<TAB>key<TAB>value` row per value, keys as in `module.conf`, in schema order; repeatable keys
  give one row per value; absent keys give no row.

```
ID:             vscode
Name:           Visual Studio Code
Description:    Microsoft's extensible source-code editor.
Category:       IDE (ide)
Vendor:         microsoft
Aliases:        code
Tags:           editor, java
Source:         apt
Strategy:       package
REPO_KEY_URL:   https://packages.microsoft.com/keys/microsoft.asc
REPO_URL:       https://packages.microsoft.com/repos/code
REPO_SUITE:     stable
REPO_COMPONENT: main
PACKAGE:        {CHANNEL}
```

### User docs

`docs/commands.md` describes both commands: options, output columns, porcelain columns, exit codes and the two folder
variables. `docs/README.md` gains its row, and `CLAUDE.md`'s layout line for `mp` gains `MP_CATEGORIES`.

### Fixture catalogs

`use_catalog <name>` sets `MP_MODULES` and `MP_CATEGORIES` to `tests/fixtures/catalogs/<name>/modules` and
`.../categories`. Catalogs:

- `basic`: valid modules in two categories, with aliases, several tags, vendors, and at least `native`, `apt` and
  `github` sources.
- `broken`: the `basic` modules plus one invalid module.
- `empty`: no modules and no categories. Each folder holds a `.gitkeep`, because git does not track empty folders.

## Tests

| File | Covers |
|---|---|
| `test_table.sh` | Alignment, last column not padded, empty cells keep their column, non-ASCII padding, header bold only with colors on stdout |
| `test_list.sh` | Table, every filter and their combination, unknown category exit 2, option errors exit 2, porcelain columns and `-` placeholders, empty result, invalid module skipped with exit 1 |
| `test_list.sh` (also) | `mp` keeps a preset `MP_CATEGORIES` and `MP_MODULES`, defaults to the clone's folders when unset or empty, and fails on a missing one |
| `test_info.sh` | Human and porcelain output, aliases resolved, repeatable keys, unknown module exit 2 with nothing printed, invalid target exit 1, unrelated invalid module exit 0, broken category file, no argument exit 2 |
| `test_module.sh`, `test_category.sh` (new cases) | A missing path or a file as the folder is an error |
| `test_router.sh` | Routing to `list` and `info`, `-h` and `--help` forms, overview lists both |

## Decisions

- **D2:** `mp` keeps a preset `MP_MODULES` and `MP_CATEGORIES`. Command tests then run against fixture catalogs, and
  a user can point `mp` at a local catalog. `MP_ROOT`, `MP_CMD` and `MP_LIB` are always computed, so code always runs
  from the clone.
- **D9:** Porcelain columns are only ever appended, never reordered or removed.
- **D51:** An empty porcelain column is `-`. Bash merges consecutive tabs, which would shift the later columns; `-` is
  never a valid ID, so it cannot be a real vendor, tag or alias.
- **D52:** A non-empty catalog folder value that is not a folder is an error, not a reason to use the default. A typo
  would otherwise look like an empty catalog. An empty value means the default, as `${VAR:-...}` does.
- **D53:** The `mp list` table has no description, so it fits 80 columns and stays one line per module. `mp info` and
  `--porcelain` have it.
- **D54:** `mp info` exits by its targets. `mp list` reports the whole catalog, so any invalid module makes it exit 1.

## Design changes

Already in `docs/v2-design.md`: `mp` exports `MP_CATEGORIES` too and keeps preset values (D2); the porcelain columns.

Applied to `docs/v2-design.md` with this spec:

- `mp list` porcelain writes `-` for an empty column (D51).
- A catalog folder value that is not a folder is an error (D52).
- `DESCRIPTION`, of a module or a category, is no longer shown by `mp list` (D53).

## Open questions

None. No timing warning or timing test for `mp list`: loading 141 test modules takes under a second, and a timing
test would be flaky in CI.
