# CLAUDE.md

Mint Provisioner v2 (`mp`): a pure-Bash framework that installs, upgrades and removes software on Linux Mint and
Ubuntu. Each module is a folder `modules/<id>/` with a `module.conf` that picks a `SOURCE` (where the version and
artifact come from) and a `STRATEGY` (how it is installed), plus optional hooks. There is no build step. Tests are
plain Bash under `tests/` and run with `tests/run.sh`.

Read `AGENTS.md` first. It holds the binding Bash rules (strict mode, `main "$@"`, guard clauses, blank line before
`return`/`exit`, function docs, `1`/`0` booleans, namerefs, safety, validation). Do not duplicate them here.

## Status

Rewrite in progress on the orphan branch `main-v2`; v1 lives on `main`. v2 is a breaking release: nothing from v1
(IDs, registry, state, options, modules) is read or migrated, and no v1 code is copied without being rewritten to
these rules.

`docs/v2-design.md` is the overview spec, and `docs/specs/NN-<topic>.md` details each phase. Until a part exists
they are authoritative; once it is implemented the source is authoritative: update the design doc, this file and the
user docs whenever behavior changes. Implemented specs stay as history.

## Doc Map

| File | Scope |
|---|---|
| `AGENTS.md` | Global Bash rules, safety, validation |
| `docs/v2-design.md` | v2 spec: IDs, `module.conf`, sources, strategies, hooks, questions, downloads, commands, `mp-ui`, `install.sh`, tests, milestones, open questions |
| `README.md` | User docs landing page and repository layout |
| `<dir>/README.md` | What belongs in each top-level folder |
| `docs/specs/` | One spec per phase (`NN-<topic>.md`), decisions numbered `D1`… across all specs; conventions and template in its `README.md` |
| `docs/hooks.md` | Module hooks: when they run, environment, `mp_set` |
| `docs/catalog/` | Generated module catalog (`tools/gen-catalog`); never edit by hand |

## Key Rules

- **Flat IDs.** A module ID is its folder name under `modules/`. Category, vendor and tags are `module.conf` fields;
  nothing else (paths, registry, docs) may depend on them.
- **Modules resolve by ID or alias only.** Any other argument, a category name included, is "module not found"
  (exit 2) before any work starts. Only `mp remove`, `mp hold` and `mp unhold` also accept a recorded ID that left the
  catalog.
- **Config is data.** `module.conf`, `categories/*.conf` and `registry/<id>.conf` are parsed line by line
  against an allowlist of keys. Never `source` or `eval` them. Errors are reported as `file:line`.
- **One prompt backend.** Only `lib/core/prompt.sh` reads input, and only `mp` decides when to ask. Every answer is
  resolved before sudo is cached and before any download. `ui/mp-ui` never sources `lib/`: it reads
  `--porcelain` and `mp questions --json` output and `exec`s `mp`.
- **`--porcelain` is a contract.** Tab-separated rows on stdout, logs on stderr, never prompts, columns only appended.
  Every porcelain output has a test.
- **JSON only for questions and answers.** `modules/<id>/questions.json`, `registry/<id>.answers.json` and `--answers`
  files are read with `jq`, only for the modules a command targets. All other metadata stays in `KEY=value` files read
  by the pure-Bash parser. Repeatable keys (`TAG`, `ALIAS`) repeat the line; never put comma lists in one value.
- **Generated docs.** `docs/catalog/` comes from `tools/gen-catalog`; no document holds a hand-written module count.
- **Two download tools, no fallback.** `aria2c` downloads artifacts; `curl -fsSL` reads text (APIs, checksums, keys).
  `mp` verifies SHA256 and SHA512 itself. A missing tool is an error only for modules that need it. There is no SourceForge source.
- **Tokens stay in `lib/fetch/http.sh`.** It is the only code that reads the tokens for GitHub and GitLab, and sends
  each only to the API of its own host, never as an argument or into a log (D115).
- **`install.sh` is standalone.** It sources no `lib/`, clones to `--dir`/`MP_DIR`/`~/.local/share/mint-provisioner`,
  links `mp` and `mp-ui` into `~/.local/bin` without sudo, never edits rc files, and uses sudo only to install its
  missing dependencies. `mp self-update` fast-forwards the clone.
- **Modules install to `MP_INSTALL_DIR/<id>`** (default `~/.local/opt/<id>`), independent of the clone location, and
  link into `MP_BIN_DIR`. A menu entry is `mp-<id>.desktop` in `~/.local/share/applications`. An installed module stays
  in its recorded folder (D130), and files that `mp` did not record are never replaced. The folder of an `archive` module
  is not replaced while its program runs, unless it has `UPGRADE_WHILE_RUNNING=1` (D133, D134).
- **Hooks are processes.** They pass variables to later hooks with `mp_set` (file descriptor 3) and files through
  `MP_WORK_DIR`. There is no run state directory. A hook calls `mp_record_file` before it creates a file outside the
  install folder (D150). `module.conf` names links and menu entries, also for files that `post-install.sh` creates
  (D149).

## Layout

```
mp                      entrypoint: exports MP_ROOT, MP_CMD, MP_LIB, MP_MODULES, MP_CATEGORIES; execs cmd/main.sh
install.sh              curl | bash installer, standalone (sources no lib)
cmd/                    one script per command; cmd/main.sh routes explicitly
lib/core/               log, jq, conf parser, module loader, resolver, registry, questions, answers, prompt, hooks,
                        hook API, files of hooks, lock, sudo, report, notes, purge
lib/jq/                 jq programs, run with jq -f
lib/fetch/              download (aria2c), text fetch (curl), checksums, github, gitlab, pypi
lib/pkg/                apt, ppa, apt repositories, dpkg, git, extract (unpacks archives)
lib/integrate/          desktop entries, symlinks, install folders
lib/strategy/           package, deb, archive, binary, venv, git; entries (BIN and DESKTOP_* for those with an install
                        folder)
lib/vendor/             SOURCE=external: shared resolvers (jetbrains, hashicorp), resolve.sh of a module
lib/dispatch/           picks the strategy or source of a module: strategy (calls its functions), detect (is it
                        installed), source (installed and latest version), plan (install plan)
categories/             one <category-id>.conf per category: NAME, DESCRIPTION, ICON
modules/<id>/           module.conf, optional hooks and NOTES.txt
ui/mp-ui                whiptail frontend over mp
tools/gen-catalog       writes docs/catalog/; --check fails when stale
tools/shellcheck-all    shellcheck -x on every Bash file
tools/check             shellcheck-all, then tests/run.sh; the single developer and CI check
.github/workflows/ci.yml tools/check on push and pull request
tests/                  run.sh, lib/harness.sh, mocks/, fixtures/, test_<area>.sh
completion/             bash and zsh completion shims
docs/                   design, specs/ (one per phase), user docs, generated catalog
```

Library dependency direction: `core` ← `fetch`, `pkg`, `integrate` ← `strategy`, `vendor` ← `dispatch`. A library never
sources a library of a later group, and `fetch`, `pkg` and `integrate` do not source each other; a strategy passes
results between them.

## Safety

The general rules are in `AGENTS.md`. Specific to this project:

- Never run `mp install|upgrade|remove`, `install.sh` or a module hook against the real system to validate a
  change. Use `tests/run.sh`.
- Every test runs in a sandbox: a temporary `HOME` with `XDG_*` unset, `MP_*_DIR` inside it, and mock `sudo`,
  `apt-get`, `apt-cache`, `apt-mark`, `dpkg`, `dpkg-query`, `curl`, `aria2c`, `git`, `gpg` and
  `xdg-desktop-menu` first on `PATH`. The Python of `STRATEGY=venv` is a mock in `MP_SYSTEM_ROOT`.

## Validation

Follow the checklist in `AGENTS.md`. In addition:

- Run `tools/check`: `tools/shellcheck-all`, then `tests/run.sh`, stopping at the first failure. It must pass. CI
  (`.github/workflows/ci.yml`) runs it with ShellCheck 0.11.0 on every push to `main` or `main-v2` and every pull
  request. The tests include the contract tests over every module, and later `tools/gen-catalog --check`.
- Check `README.md`, `docs/` and this file against the change.

## Implementation Order

Follow the milestones in `docs/v2-design.md`, one phase at a time, each with its spec in `docs/specs/`: core and test
harness first, then the APT family, downloads, external resolvers and remaining strategies, then the catalog port, and
finally `mp-ui`, `gen-catalog`, `doctor`, completion and `install.sh`.
