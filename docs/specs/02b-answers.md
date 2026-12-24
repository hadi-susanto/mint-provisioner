# 02b: Hooks, Questions and Answers

Status: Implemented. Branch: `v2/02b-answers`. Depends on 02a.

## Goal

Read a module's `questions.json`, and find the answer to every question without prompting: from the command line, an
answers file, the registry or the default. The hook runner comes first, because `choices.sh` is a hook. No command
uses these libraries yet.

## Scope

In scope:

- `lib/core/`: `hooks.sh`, `questions.sh`, `answers.sh`.
- Contract checks over every `questions.json` and placeholder.
- `docs/questions.md`: the `questions.json` fields for module authors, and its row in `docs/README.md`.

Out of scope:

| Item | Spec |
|---|---|
| Command options, `mp questions` | 02c |
| Prompting for answers | 02e (prompts), 02g (`answers_resolve --ask`) |
| Variables from hook to hook | 02g |
| Starting value of a question that `when` skips now | 06 (`mp-ui` is its only user) |
| `resolve.sh` and the `script` strategy's hooks | 04 |

## Design

### Hooks: `hooks.sh`

| Function | Behavior |
|---|---|
| `hook_exists <id> <hook>` | 0 when `modules/<id>/<hook>` is a regular file |
| `hook_env <id> <action> <env_name> [--purge]` | Fills an associative array with the variables below |
| `hook_run <id> <hook> <env_name> [--timeout <seconds>] [arg...]` | Runs the hook with those variables; its exit status is returned, 124 after a timeout |
| `hook_cleanup` | Deletes every work directory of this run; called from the command's `EXIT` trap |

- The hook runs as `bash <MP_MODULE_DIR>/<hook>`, as the user, with stdin from `/dev/null` (modules never prompt, D17)
  and its output unchanged. A missing hook is success; callers that need to know use `hook_exists`.
- The current directory is the module's work directory: a private `mktemp -d` folder, created by the
  module's first `hook_env`, shared by all its hooks in the run and deleted at the end, also after a failure (D58).
- Every path given to a hook is absolute, also when `MP_MODULES` is relative, because the hook starts in another
  directory. A module reads its own files through `MP_MODULE_DIR`.
- Variables are exported in a subshell, never passed as `env NAME=value` arguments, which `ps` would show.

| Variable | Value |
|---|---|
| `MP_ID` | Module ID |
| `MP_ACTION` | `install` or `remove`; `choices` for `choices.sh`, `detect` for `installed.sh` |
| `MP_PURGE` | `1` with `--purge`, else `0` |
| `MP_LIB` | Library folder |
| `MP_MODULE_DIR` | The module's folder, `modules/<id>` |
| `MP_WORK_DIR` | The work directory |
| `MP_INSTALL_DIR`, `MP_BIN_DIR` | The effective directories, always set |
| `MP_SYSTEM_ROOT` | Empty for users |
| `ANSWER_<NAME>` | One per question, added by `answers_env` |

`MP_VERSION` and `MP_DOWNLOAD_DIR` join in 03.

### Questions: `questions.sh`

`questions_load <id>` reads `modules/<id>/questions.json` with two `jq` calls (D16): `questions-check.jq` prints one
line per problem, and `questions-read.jq` prints the values of a valid file as NUL-separated records. It fills
library-owned arrays keyed by `<id>.<NAME>`: `QUESTION_TYPE`, `QUESTION_PROMPT`, `QUESTION_CHOICES` (`value<TAB>label`
lines), `QUESTION_DEFAULT` (key absent when there is no default), `QUESTION_WHEN` and `QUESTION_LIMITS`; and
`QUESTION_NAMES`, keyed by ID, with the names in file order. A module without the file has no questions and needs no
`jq`.

- Fields and types are those of the design's table. Errors read `[<id>] questions.json: <question>: <problem>`; all are
  reported before returning 1.
- An unknown field, a field that the type does not use, and a `pattern` that is not a valid Bash regular expression
  (`[[ =~ ]]` returns 2) are errors.
- Defaults are kept as text: `multi` comma-joined, `confirm` `1` or `0`.
- A choice value is not empty and holds no comma, tab or newline.
- `when` names only questions earlier in the file, and no `secret`: it is not recorded, so an upgrade could not match
  it.
- Every text is one line without control characters.
- A default must pass its own question's rules. With `choices.sh`, its choice is not checked (D66).
- The rules are checked in Bash, not `jq`, whose regular expressions differ: a default and an answer pass the same code.
- `VERSION` is not a valid question name: `{VERSION}` belongs to the asset keys of 03.

`questions_check_answer <id> <NAME> <value> <problem_name> [--recorded]` checks one answer, for `answers.sh` now and
the prompts of 02g later.

`questions_choices <id> <NAME>` makes sure `QUESTION_CHOICES` holds the choices of a `choice` or `multi` question,
running `choices.sh <NAME>` once when the file has none. The hook prints `value<TAB>label` lines; a non-zero exit, no
line or a malformed line is an error, and so is running longer than 10 seconds. It may use the network, and always runs
before sudo.

`questions_check_placeholders <id> <config_name>` checks that every `{NAME}` in a `module.conf` value names a question
of the module that is not a `secret` or a `multi`: a comma list is never one package or path. Placeholders are allowed
in the source and strategy keys and `PURGE_PATH`, not in the other common keys, which `mp list` shows without answers.
`{` has no other use, except `{VERSION}` in the asset keys (03).

### Answers: `answers.sh`

For each target and question, in file order, the first source with a value wins:

1. `--set <id>.<name>=<value>`; for a `secret`, `--set-file <id>.<name>=<path>`.
2. `--answers <file>`.
3. A prompt, only in `mp install` (02g); it starts from the value of 4 or 5 (D63).
4. The registry's `<id>.answers.json`.
5. The question's `default`.

Commands parse the options and hand them over; `<id>` may be an alias and `<name>` is case-insensitive:

| Function | Behavior |
|---|---|
| `answers_read_file <file> <targets_name> <given_name>` | Adds the file's answers |
| `answers_read_set <text> <targets_name> <given_name>` | Adds one `--set`; called after the file, so it wins |
| `answers_read_secret <text> <targets_name> <given_name>` | Adds one `--set-file`: the first line of the file |
| `answers_resolve <id> <given_name> <answers_name> <missing_name>` | Fills the answers keyed by question name, and lists the questions that have none |
| `answers_record <id> <answers_name> <recorded_name>` | Fills the answers to store in the registry: no secrets, and no question without an answer |
| `answers_substitute <id> <config_name> <answers_name>` | Replaces `{NAME}` in the loaded `module.conf` values, literally |
| `answers_env <id> <answers_name> <env_name>` | Adds `ANSWER_<NAME>` to a hook environment |

An `--answers` file is one JSON object, read with one `jq` call (D55):

```json
{
  "vscode": { "CHANNEL": "code-insiders" },
  "mysql-server": { "CUSTOM_PORT": true, "PORT": 3307, "TOOLS": ["shell"] }
}
```

- Values may use the JSON type of the question or the text form that the registry stores, so the content of an
  `<id>.answers.json` can be pasted under its ID.
- Entries of an `--answers` file for modules that are not targets are skipped, so one file can serve many commands.
- `--set` or `--set-file` for a module that is not a target, an unknown question of a target, or a `secret` in `--set`
  or `--answers` is a usage error (exit 2). So is `--set-file` for a question that is not a `secret`.
- When the same `--set` or `--set-file` is given twice, the last one wins.
- Every value is checked against its question. An invalid value from the command line or file is exit 2. An invalid
  registry value is logged as a warning and the next source is used.
- `choices.sh` runs to check a value only when it comes from the command line or file. A recorded answer or a default
  is trusted, so a reinstall without prompts or an upgrade does not depend on it (D66).
- An answer is never empty, except a `multi` with nothing chosen, when `min` allows it (D67).
- An answer is one line: a newline or carriage return is refused, because it could add a value to a repeatable key.
- `number` accepts whole numbers only: an optional `-`, then at most 18 digits without leading zeros. `3306.0`, `1e3`
  and `3.5` are refused, also as `default`, `min` and `max`.
- `confirm` accepts `yes`/`no`, `true`/`false` and `1`/`0`.
- `when` is evaluated on the answers already resolved, and never matches a question without an answer.
- A question that `when` skips takes its `default`; without one it has no answer, is not listed as missing and is not
  recorded. A different value from the command line or file is ignored with a warning; a recorded one, silently.
- `answers_substitute` leaves out a line whose placeholder has no answer. When a required key has no line left, it
  reports the key and returns 1.
- `ANSWER_<NAME>` is set for every question, empty when it has no answer, so hooks can use `set -u`.
- Answers are text: `multi` comma-joined, `confirm` `1` or `0`.
- Secrets are never written to the registry and never logged. They reach hooks only as `ANSWER_<NAME>`.
- `answers_resolve` does not fail for a missing answer. The command decides: `mp install` asks or fails (02g),
  read-only commands show it (D61).

### Contract tests

`tests/lib/contract.sh` also checks, for every module, that `questions.json` loads, every placeholder is valid, and a
`choice` or `multi` question without `choices` has a `choices.sh`. A `choices.sh` without such a question fails too.

## Tests

| File | Covers |
|---|---|
| `test_hooks.sh` | Every variable, arguments, exit status, stdin empty, output unchanged, missing hook, relative `MP_MODULES`, timeout, secrets not in arguments, one work directory per module, cleanup after success and failure |
| `test_questions.sh` | Every field and type, every schema error (unknown field, broken `pattern`, fractional number), all errors reported, `when` order, reserved name, placeholders (valid, unknown, `secret`, `multi`, in `NAME`), `choices.sh` replies, failures and timeout, no `jq` without the file |
| `test_answers.sh` | Precedence, native and text values, validation per source, alias and case in `--set`, untargeted module (skipped in a file, refused in `--set`), unknown question, repeated `--set`, empty and multi-line values, `choices.sh` not run for recorded answers and defaults, secrets refused, never recorded and never logged, `when` (default used, warning, not recorded), missing list, substitution, lines left out, required key without a line |
| `test_contract.sh` | New cases: broken `questions.json`, bad placeholder, missing and unused `choices.sh` |

## Decisions

- **D16:** `jq` runs a fixed number of times per JSON file a command reads, at most twice, never once per question, and
  never for the plain `mp list`. Checking and reading `questions.json` are separate programs, because one program that
  does both is hard to read.
- **D17:** `prompt.sh` is the only code that reads user input. Modules and hooks never prompt; hooks get no stdin.
- **D58:** There is no run state directory. Hooks that share files use a private temporary work directory, and
  variables travel as D57 describes. Nothing of a run is left under `MP_STATE_DIR`.
- **D61:** A read-only command shows a question without an answer instead of failing, because `mp install` could still
  ask it.
- **D66:** Recorded answers and defaults are not checked against `choices.sh`. They were valid at install, and an
  upgrade must not fail because the list cannot be fetched. A choice that has disappeared fails at download instead.
- **D67:** Every question that is asked needs a non-empty answer, except a `multi` with nothing chosen. Something
  optional is a `confirm` or `choice` plus a question with `when`, so an empty text never has a hidden meaning.

## Design changes

Applied to `docs/v2-design.md`: answer rules (D66, D67), whole numbers, one-line answers, skipped questions,
`MP_MODULE_DIR`, no placeholder for a `multi`, the 10-second limit. Earlier: the JSON answers file (D55), `MP_WORK_DIR`
replacing `MP_STATE` (D58), `{VERSION}` as a reserved placeholder, and no placeholder for a `secret`.

## Open questions

None.
