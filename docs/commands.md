# Commands

The `mp` commands that work so far. `mp help <command>`, or `mp <command> --help`, prints the same options.

## Catalog folders

`mp` reads the modules and categories of its own clone. Two variables point it at other folders; an unset or empty one
means the clone's folder, and a value that is not a folder is an error.

| Variable | Default |
|---|---|
| `MP_MODULES` | `modules/` of the clone |
| `MP_CATEGORIES` | `categories/` of the clone |

## `mp list`

```
mp list [--category <id>] [--tag <tag>] [--vendor <vendor>] [--porcelain]
```

Lists the modules, sorted by ID. Filters combine, and each may be given once. A value is the next word:
`--category dev`, not `--category=dev`.

```
ID            NAME                CATEGORY
apache-maven  Apache Maven        dev
htop          htop                tui
vscode        Visual Studio Code  dev
```

An unknown tag or vendor matches nothing; an unknown category is an error.

`--porcelain` prints one tab-separated row per module without a header. The columns are `id`, `category`, `name`,
`vendor`, `tags`, `aliases`, `source`, `strategy` and `description`. Tags and aliases are comma-joined, and an empty
`vendor`, `tags` or `aliases` is `-`. New columns are only ever added at the end.

## `mp info`

```
mp info <id|alias>... [--porcelain]
```

Shows each module in the order given, once, separated by a blank line.

```
ID:          apache-maven
Name:        Apache Maven
Description: Build tool for Java projects.
Category:    Development (dev)
Tags:        java
Source:      github
Strategy:    archive
```

The keys of the module's source and strategy follow, under their `module.conf` names (see [`schema.md`](schema.md)).

`--porcelain` prints one `id<TAB>key<TAB>value` row per value, with the keys as in `module.conf`. A repeatable key
gives one row per value, and an absent key gives none.

## Exit status

| Status | `mp list` | `mp info` |
|---|---|---|
| 0 | Success | Every module asked for was shown |
| 1 | A module of the catalog is invalid (the valid ones are still listed), or a catalog folder is wrong | A module asked for is invalid (the others are still shown), its category file is broken, or a catalog folder is wrong |
| 2 | Usage error or unknown category | Usage error, or a module that is not found (nothing is shown) |

Errors go to stderr. `mp info` also logs other invalid modules of the catalog, without changing its exit status.
