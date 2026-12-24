# 02c: `mp questions`

Status: Implemented. Branch: `v2/02c-questions`. Depends on 02b.

## Goal

Add the first command of the phase, `mp questions`: what `mp install` would ask, with the current defaults. `mp-ui`
builds its dialogs from its JSON output. No new library.

## Scope

In scope:

- `cmd/questions.sh`, its router line and help section.
- Questions in `mp info`.
- A fixture catalog `questions` with a module for every question type, `when`, and a `choices.sh`.
- `docs/commands.md`; the status lines of `docs/questions.md` and `docs/answers.md`; the fixture list in
  `tests/README.md`; the status in `docs/specs/README.md`.

Out of scope: prompting (02e, 02g); `mp-ui` (06).

## Design

### `mp questions`

`mp questions <id|alias>... [--json] [--set <id>.<name>=<value>]... [--answers <file>] [-h]`

Read-only: it never prompts, uses no sudo and takes no lock. It runs `choices.sh`, which may use the network,
only for `--json`, or to check a value from `--set` or `--answers` (D68).

1. Resolve the targets. No argument, or an unknown one, is exit 2 before any output (D7). With `--json`, a missing `jq`
   is exit 1 here, also when no target has questions.
2. Load each target's `module.conf` and questions, and check its placeholders with `questions_check_placeholders`, so
   `mp-ui` does not ask everything for a module that `mp install` then refuses.
3. Read `--answers`, then each `--set`. A failure ends the command before any output, with the status of the
   `answers_read_*` function: 2 for a wrong answer, 1 when it cannot be checked, such as when `choices.sh` failed.
4. With `--json`, get the choices of every `choice` and `multi` question, also of those that `when` skips now. This
   comes after step 3, so a failing `choices.sh` does not run twice.
5. Resolve the answers with `answers_resolve`.
6. Print each question with its current default: the answer `mp install` would use if the user only pressed Enter.
   `--json` also prints its resolved choices.

A target that fails in step 2, 4 or 5 (`module.conf`, a placeholder, `questions.json`, `choices.sh` or the recorded
answers) is logged and left out; the others are printed, then the command exits 1 (as D54). Entries of the `--answers`
file for a target that failed in step 2 are skipped, but a `--set` that names it is exit 2 (D70).

Without `--json`, a table of `ID`, `QUESTION`, `TYPE`, `DEFAULT` and `PROMPT`, in argument and file order. `DEFAULT` is
`-` when there is none, always so for a `secret`. Modules without questions give no row. The table does not
show choices; the help points to `--json` for the values that `--set` accepts.

- A default is shown in its text form: `1` or `0` for a `confirm`, comma-joined for a `multi`, and `-` for a `multi`
  with nothing chosen.
- A control character in a default, such as a tab from `--set`, is shown as a space, because a tab would shift the
  columns.
- When no target has questions, only the header is printed.

`--json` prints one document, as fixed in the design:

```json
{
  "modules": [
    {
      "id": "vscode",
      "questions": [
        {
          "name": "CHANNEL",
          "type": "choice",
          "prompt": "Which Visual Studio Code channel do you want to install?",
          "choices": [
            { "value": "code", "label": "Stable (code, recommended)" },
            { "value": "code-insiders", "label": "Insiders (code-insiders)" }
          ],
          "default": "code-insiders"
        }
      ]
    }
  ]
}
```

- Each question is as written in `questions.json`, plus `choices` when `choices.sh` provided them, and `default`
  replaced by the current one in the question's JSON type. `default` is absent when there is none.
- A recorded answer or default that is not among the choices `choices.sh` printed is a warning, and `default` is left
  out (D69). For a `multi`, one missing choice is enough.
- `when` is passed through, not evaluated: the frontend evaluates it as the user answers. For a question that `when`
  skips now, `default` is its own default. 06 decides whether `mp-ui` needs the recorded answer there.
- A module without questions is listed with an empty array.
- One `jq` call builds each module's entry from its `questions.json`, and one joins them (D71).
- When every target fails, the document is `{ "modules": [] }` and the exit status 1.

`--set` and `--answers` follow the parsing rules of 01d (the value is the next word), but `--set` may repeat. An empty
`--set` value (`--set foo.tools=`) means nothing chosen for a `multi`; for any other type it is an error (D67). An
`EXIT` trap calls `hook_cleanup`.

`--set-file` is refused (exit 2) with its own message, because `mp questions` never shows secrets.

### `mp info`

A target with questions gains a `Questions` line, such as `CHANNEL (choice), PORT (number)`. `--porcelain` gains one
`id<TAB>QUESTION<TAB><NAME>` row per question, after the existing rows. A `questions.json` that does not load makes the
target invalid (exit 1).

## Tests

| File | Covers |
|---|---|
| `test_questions_cmd.sh` | Table and JSON for every type (JSON checked with `jq`), defaults from `--set`, `--answers` and the registry, native types, resolved `choices.sh`, `choices.sh` not run for the table unless a value is checked, `when` passed through, no questions, secrets without default, `--set-file` refused with its own message, defaults that `choices.sh` no longer lists (`choice` and `multi`), a tab in a default, an empty `multi`, each kind of failing target exit 1 with the others printed, every target failing, `--set` and `--answers` for a broken target, `choices.sh` failing for a `--set` runs once and exits 1, no `jq`, usage errors exit 2, never prompts on a terminal |
| `test_info.sh` | New cases: `Questions` line, `QUESTION` rows, broken `questions.json` |
| `test_router.sh` | Routing and help |

## Decisions

- **D68:** `mp questions` runs `choices.sh` only when its choices are printed (`--json`) or needed to check a given
  value. The table does not show them, so it stays fast and works offline.
- **D69:** `mp questions --json` leaves out a `default` that `choices.sh` no longer lists, with a warning, so a frontend
  never preselects a choice that does not exist. D66 still holds: `mp install` without prompts and `mp upgrade` trust
  it.
- **D70:** `--set` for a target that did not load is exit 2, although other broken targets only give exit 1. The answer
  cannot be checked, and the real error is logged just before it.
- **D71:** `mp questions --json` runs `jq` on each `questions.json` a third time, an exception to D16. The output keeps
  the question as written, while the `QUESTION_*` arrays hold only text.

Uses D7, D54, D55, D61, D66 and D67.

## Design changes

Applied to `docs/v2-design.md`: `mp questions` prints a table without `--json`; `default` is absent when `choices.sh` no
longer lists it (D69).

## Open questions

None.
