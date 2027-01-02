# specs

One implementation spec per phase of the v2 rewrite. `docs/v2-design.md` is the overview and holds the decisions
that cut across phases; a spec details only its own phase. These are contributor documents, not user docs.

## Phases

| Phase | Spec | Scope (from the design milestones) | Status |
|---|---|---|---|
| 1a | `01a-router.md` | `mp` entrypoint, router, `mp help`, colors and `log_error`, test runner and harness, `tools/check` | Implemented |
| 1b | `01b-conf.md` | `KEY=value` parser, categories | Implemented |
| 1c | `01c-modules.md` | `module.conf` schema, module loading, resolver, contract tests | Implemented |
| 1d | `01d-list-info.md` | `mp list`, `mp info`, tables, fixture catalogs | Implemented |
| 2a | `02a-registry.md` | Directories, system paths, registry; replying mocks | Implemented |
| 2b | `02b-answers.md` | Hook runner, `questions.json`, answers without prompting | Implemented |
| 2c | `02c-questions.md` | `mp questions` | Implemented |
| 2d | `02d-plan.md` | Detection, `mp plan`, `mp list --installed` | Implemented |
| 2e | `02e-interactive.md` | Prompts, lock, sudo | Implemented |
| 2f | `02f-apt.md` | APT, PPAs, third-party repositories | Implemented |
| 2g | `02g-install.md` | `mp install` for the `package` strategy; variables between hooks | Implemented |
| 2h | `02h-remove.md` | `mp remove`, `--purge` | Implemented |
| 2i | `02i-answers-arrays.md` | Refactoring: `answers.sh` owns the answers of every module | Implemented |
| 3a | `03a-outdated.md` | Versions, `mp outdated` for APT sources | Implemented |
| 3b | `03b-upgrade.md` | `mp upgrade` for the `package` strategy | Implemented |
| 3c | `03c-hold.md` | `mp hold`, `mp unhold` | Implemented |
| 3d | `03d-releases.md` | `github`, `gitlab` sources; arm64 assets; tokens; parallel lookups | Implemented |
| 3e | `03e-deb.md` | Downloads, checksums; `deb` strategy | Implemented |
| 3f | `03f-binary.md` | Install folders with undo, links; `binary` strategy; sudo only when needed | Implemented |
| 3g | `03g-archive.md` | Desktop entries; `archive` strategy; running programs | Implemented |
| 3h | `03h-global.md` | `mp install --global` | Deferred to 7, maybe dropped |
| 4a | `04a-external.md` | `external` with `resolve.sh`, jetbrains and hashicorp resolvers | Implemented |
| 4b | `04b-hook-records.md` | `mp_record_file`; `BIN` and menu entries for every strategy with an install folder; no `script` strategy | Implemented |
| 4c | `04c-venv.md` | `pypi` and `git` sources; `venv` strategy for Python applications; `REQUIRES_PACKAGE` | Implemented |
| 4d | `04d-git.md` | `git` strategy | Implemented |
| 4e | `04e-port-gaps.md` | `.zip` with a `.deb`; placeholders for the Ubuntu release; a `.deb` that APT upgraded | Implemented |
| 4f | `04f-notes.md` | `NOTES.txt` of a module, shown by `mp install` and `mp info` | Implemented |
| 4g | `04g-shared-apt-sources.md` | `APT_SOURCE_NAME`: modules with the same repository share one source file | Implemented |
| 5 | `05-catalog-port.md` | Port the v1 catalog in batches by source and strategy | In progress |
| 6 | `06-frontends.md` | `mp-ui`, `gen-catalog`, `doctor`, completion, `install.sh`; cut over `main` | Draft |

Update the Status column in the same change that changes a spec's status.

## Conventions

- **File names:** `NN-<topic>.md`, where `NN` is the phase number, so files sort in implementation order. A phase
  split into parts uses a letter: `03a-github.md`, `03b-archive.md`. A part adds at most three libraries and at most one
  command, unless a split would leave a part that cannot be tested.
- **Status line:** every spec starts with `Status: Draft | Accepted | In progress | Implemented`, and the branch that
  implements it.
- **Decisions:** numbered `D1`, `D2`, … across all specs, never per file. Take the next free number; never renumber or
  reuse one. A decision that is replaced stays in place, marked `Superseded by D42`. Code comments, tests and later
  specs cite decisions by number.
- **One source of truth:** a spec that changes something `docs/v2-design.md` says lists it under "Design changes".
  Those changes are applied to the design doc on `main-v2` once the spec is accepted, and the section then says so.
  A spec never silently contradicts the design doc.
- **Planning, not reference:** once a phase is implemented, the code, `CLAUDE.md` and the user docs are authoritative.
  Implemented specs are kept as history and are not updated for later changes.

## Template

```markdown
# NN: <Title>

Status: Draft. Branch: `v2/NN-<topic>`.

## Goal

What this phase delivers, in a few sentences.

## Scope

In scope, and explicitly out of scope (with the phase that covers it).

## Design

Files to add or change, public functions and their contracts, data formats, command behavior, exit codes.

## Tests

The test files and cases that must exist and pass, including contract tests and fixtures.

## Decisions

- **D<n>:** decision. Why.

## Design changes

What `docs/v2-design.md` must change once this spec is accepted.

## Open questions

Questions to settle before the status becomes Accepted.
```
