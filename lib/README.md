# lib

Libraries sourced by commands, strategies and module hooks through `$MP_LIB`. They never run on their own, never
change shell options, have a `__MP_<AREA>_<NAME>_LOADED` guard and no side effects when sourced (see `AGENTS.md`).

| Folder | Owns |
|---|---|
| `core/` | Logging, running `jq`, the `KEY=value` conf parser, module loader and validation, ID and alias resolver, registry, questions and answers, hooks, the functions they use (`hook-api.sh`) and the files they create (`files.sh`), lock, sudo, the purge paths of `mp remove --purge`, the summary of a run, the notes of a module, and the only prompt library (`prompt.sh`) |
| `jq/` | The `jq` programs of the libraries and commands, one `<library>-<purpose>.jq` file each; not sourced |
| `fetch/` | Artifact downloads (aria2c), text and API fetches (curl), SHA256 and SHA512 checks, and release lookups for GitHub, GitLab and PyPI |
| `pkg/` | Package tools: APT, PPAs, third-party APT repositories and keys, dpkg, git clones, unpacking archives |
| `integrate/` | Desktop entries, symlinks, install folders with their undo |
| `strategy/` | One file per `STRATEGY` (`package`, `deb`, `archive`, `binary`, `venv`, `git`): install, upgrade, removal and detection. `entries.sh` has the commands and the menu entry (`BIN`, `DESKTOP_*`) for those with an install folder |
| `vendor/` | Finds releases for `SOURCE=external`: the shared `RESOLVER`s (`jetbrains`, `hashicorp`), and `resolve-hook.sh`, which runs the `resolve.sh` of a module |
| `dispatch/` | Libraries that pick the strategy or source of a module: `strategy.sh` calls the functions of its `STRATEGY`, `detect.sh` tells whether it is installed, `source.sh` finds its installed and latest version, and `plan.sh` plans an install |

Dependency direction: `core` ← `fetch`, `pkg`, `integrate` ← `strategy`, `vendor` ← `dispatch`. A library never sources
one from a later group, and `fetch`, `pkg` and `integrate` do not source each other.

A `jq` program longer than a few lines is a file in `jq/`, run with `-f "$MP_LIB/jq/<name>.jq"`. Its first comment says
what it reads and prints, how to run it, and shows a small example. A shorter one stays inline.

`native.jq` is not a program but a `jq` module that others include; they run with `-L "$MP_LIB/jq"`.

Helpers used by a single module do not belong here: they go in that module's folder.
