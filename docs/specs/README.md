# specs

One implementation spec per phase of the v2 rewrite. `docs/v2-design.md` is the overview and holds the decisions
that cut across phases; a spec details only its own phase. These are contributor documents, not user docs.

## Phases

| Phase | Spec | Scope (from the design milestones) | Status |
|---|---|---|---|
| 1 | `01-core.md` | Conf parser, logging, args, test harness, contract tests, `mp list`, `mp info` | Not written |
| 2 | `02-apt.md` | `native`, `ppa`, `apt` sources; `package` strategy; questions and answers; `mp install`, `plan`, `remove` | Not written |
| 3 | `03-downloads.md` | `github`, `gitlab` sources; `deb`, `binary`, `archive` strategies; `outdated`, `upgrade` | Not written |
| 4 | `04-external.md` | `external` with `resolve.sh`, jetbrains and hashicorp resolvers; `pipx`, `git`, `script` strategies | Not written |
| 5 | `05-catalog-port.md` | Port the v1 catalog in batches by strategy | Not written |
| 6 | `06-frontends.md` | `mp-ui`, `gen-catalog`, `doctor`, completion, `install.sh`; cut over `main` | Not written |

Update the Status column in the same change that changes a spec's status.

## Conventions

- **File names:** `NN-<topic>.md`, where `NN` is the phase number, so files sort in implementation order. A phase
  split into parts uses a letter: `03a-github.md`, `03b-archive.md`.
- **Status line:** every spec starts with `Status: Draft | Accepted | In progress | Implemented`, and the branch that
  implements it.
- **Decisions:** numbered `D1`, `D2`, … across all specs, never per file. Take the next free number; never renumber or
  reuse one. A decision that is replaced stays in place, marked `Superseded by D42`. Code comments, tests and later
  specs cite decisions by number.
- **One source of truth:** when a spec changes something `docs/v2-design.md` says, update the design doc in the same
  change. A spec never silently contradicts it.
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

## Open questions

Questions to settle before the status becomes Accepted.
```
