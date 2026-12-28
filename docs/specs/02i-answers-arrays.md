# 02i: Answers as library-owned arrays

Status: Implemented. Branch: `v2/02i-answers-arrays`. Depends on 02h; comes before 03b, which adds another command that
resolves answers.

## Goal

`answers.sh` keeps the answers of every module itself, as `questions.sh` keeps the questions. Commands stop declaring,
passing and copying answer arrays. This is a refactoring: no command changes its behavior or output, except for the
order of one kind of warning (see `answers_drop_unlisted`).

Today the answers are copied into a global of another library and back:

```text
answers_resolve -> found_answers -> PLAN_ANSWERS -> plan_answers -> steps_answers -> answers_env, answers_substitute, answers_record
                   (local)          (plan.sh)       (copy back)     (local)
```

## Scope

In scope:

- `lib/core/answers.sh`: the arrays below and the new signatures.
- `lib/dispatch/plan.sh`: `PLAN_ANSWERS`, `PLAN_MISSING` and `plan_answers` are removed.
- `cmd/install.sh`, `cmd/plan.sh`, `cmd/questions.sh`, `cmd/remove.sh`: use them.
- `AGENTS.md`: the rule for arrays keyed by module ID.
- `docs/answers.md`, the part for contributors: the diagram, "Arrays" (the library owns them, not the command), the
  function table and the examples.

Out of scope:

- `registry_answers` and `registry_write`, which keep their array parameters (D110).
- The arrays `config` and `env`, which belong to one step of one module and stay namerefs.
- `mp upgrade` (03b).

## Design

### Flow

```text
__ANSWERS_GIVEN     --set, --set-file, --answers  --+
recorded (local)    registry                        +--> answers_resolve --> ANSWERS_VALUE    --> env, substitute, record
QUESTION_DEFAULT    questions.json                --+    (may prompt)        ANSWERS_MISSING
```

Everything on the left is input. Everything after `answers_resolve` reads only `ANSWERS_VALUE`.

### Arrays

| Array | Key | Value |
|---|---|---|
| `ANSWERS_VALUE` | `<id>.<NAME>` | The answer as text, secrets included; absent when the question has none |
| `ANSWERS_MISSING` | `<id>` | The questions that need an answer and have none, newline-joined; empty without any. Absent when the module was not resolved (D112) |
| `__ANSWERS_GIVEN` | `<id>.<NAME>` | The answers of the command line and the `--answers` file; private |

- `answers_resolve` and `answers_load_recorded` first delete every entry of their module, and leave other modules alone.
  They delete by the prefix `<id>.`, not by `QUESTION_NAMES`: the registry may hold a question that the catalog dropped.
  An ID has no dot, so the prefix matches one module only.
- Both set `ANSWERS_MISSING[<id>]` last, and only when they succeed: also for a module without questions, and always
  empty in `answers_load_recorded`. After a failure the entry is absent, and the values of the module must not be used.
- `__ANSWERS_GIVEN` is filled over several calls and never reset, because one process runs one command.
- Callers read the arrays and never change them. No array is exported, so a hook gets answers only through
  `answers_env`.
- A function that fills an array must not run in a subshell, which would lose the result.

### Functions of `answers.sh`

| Now | After |
|---|---|
| `answers_read_file <file> <targets_name> <given_name>` | `answers_read_file <file> <targets_name>` |
| `answers_read_set <text> <targets_name> <given_name>` | `answers_read_set <text> <targets_name>` |
| `answers_read_secret <text> <targets_name> <given_name>` | `answers_read_secret <text> <targets_name>` |
| `answers_resolve <id> <given_name> <answers_name> <missing_name> [--ask]` | `answers_resolve <id> [--ask]` |
| `answers_substitute <id> <config_name> <answers_name> [--only <key>]` | `answers_substitute <id> <config_name> [--only <key>]` |
| `answers_env <id> <answers_name> <env_name>` | `answers_env <id> <env_name>` |
| `answers_record <id> <answers_name> <recorded_name>` | `answers_record <id> <recorded_name>` |
| `answers_is_listed <id> <NAME> <value>` | Private: `__answers_is_listed`, used by the prompt and `answers_drop_unlisted` |

New:

| Function | Behavior |
|---|---|
| `answers_load_recorded <id>` | Fills `ANSWERS_VALUE` from the registry alone: no given answer, no default, no check against the question (D111). Returns 1 when the recorded answers cannot be read |
| `answers_drop_unlisted <id>` | Deletes each answer that `choices.sh` does not list any more (D69), with a warning, in the order of the questions; until now the order was that of Bash's hash. Replaces `__drop_unlisted` of `cmd/questions.sh`, which would change the library's array |
| `answers_has_given <id>` | Returns 1 when no answer was given for the module. For the warning of `plan_build` about a module that is already installed; the text stays in `plan.sh` |

`answers_substitute`, `answers_env` and `answers_record` need an earlier `answers_resolve` or `answers_load_recorded`
for the module. Their parameters no longer show this, so each comment block says it, and all three fail when
`ANSWERS_MISSING[<id>]` is absent (D112): a private helper logs `[<id>] the answers were not resolved`, and they
return 1. `answers_env` and `answers_record` could not fail before, so their callers add `|| return 1`.

Other results, exit codes and messages stay as they are.

### Callers

| File | Change |
|---|---|
| `plan.sh` | `plan_build <ids_name> [--force] [--ask]`. `__plan_find_answers` resolves and checks the required keys, without copying. A skipped module gets no entry. `__plan_records` reads `ANSWERS_VALUE` and `ANSWERS_MISSING`, and accepts the absent entry of a skipped module, which `set -u` would otherwise turn into a crash of `mp plan` |
| `cmd/install.sh` | No `given` and no `steps_answers`. `__check_missing` reads `ANSWERS_MISSING` and accepts an absent entry: a skipped module is planned but never resolved |
| `cmd/plan.sh` | No `given` |
| `cmd/questions.sh` | No `given`, `answers` or `missing`; its helpers take the module ID |
| `cmd/remove.sh` | `answers_load_recorded` for the plan, and again under the lock, where it replaces the first result |

Functions that no longer receive a variable name lose the leading underscore of their locals, such as `answers_resolve`
and `__answers_is_asked`. `test_naming.sh` checks this.

### Rule in `AGENTS.md`

"Exception: Library Result Sets" allows globals for three or more output arrays that are reset by each call. It does not
describe `QUESTION_*`, where a call replaces the entries of one module. Added below its list:

> The same applies to data that a library keeps for each module during the whole run, whatever the number of arrays,
> such as `QUESTION_*` and `ANSWERS_*`. Key it by `<id>` or `<id>.<NAME>`. A call that fills it replaces the entries of
> its module and keeps those of the others. Input that several calls collect is private to the library
> (`__ANSWERS_GIVEN`) and is not reset.

## Tests

| File | Covers |
|---|---|
| `test_answers.sh` | Every existing case with the new signatures. New cases: two modules with the same question name stay apart; resolving a module again leaves nothing of the first result and keeps other modules; `answers_load_recorded` uses no default and no given answer, and a second call drops an answer that left the registry; `answers_drop_unlisted`; `answers_has_given`, also for an ID that is the start of another (`demo`, `demo-hooks`); `answers_substitute`, `answers_env` and `answers_record` fail for a module that was not resolved or whose `answers_resolve` failed, and work for one without questions |
| `test_plan.sh` | Existing cases with the new signatures; a skipped module with questions is printed without answers, as a table and with `--porcelain` |
| `test_install.sh`, `test_plan.sh`, `test_questions_cmd.sh`, `test_remove.sh` | Every case that runs a command passes without a changed expectation |
| `test_naming.sh` | Passes |

`test_answers.sh` may read and reset `__ANSWERS_GIVEN`, although it is private: its cases check what the
`answers_read_*` functions collected, and one test often checks several inputs. No public function exists only for tests.

A changed expected output or exit code of a command is a bug of this change, not of the test.

The signatures and their callers change together, so this is one commit; an intermediate one would not pass
`tools/check`.

## Decisions

- **D109:** `answers.sh` owns the answers of the run, keyed by `<id>.<NAME>`. There is one set of answers for each
  module and command, and several steps need it, so it is shared state and not a parameter saved. The prefix is
  `ANSWERS_`: hooks get `ANSWER_<NAME>`, and a global array `ANSWER_GIVEN` would hide the answer to a question named
  `GIVEN`, because Bash does not export arrays.
- **D110:** Recorded answers get no array of their own. They are raw: `answers_resolve` refuses one that no longer fits
  its question, and code that read them directly would skip that check. The registry library only reads and writes
  files, so it knows nothing of `ANSWERS_*`.
- **D111:** `mp remove` uses the recorded answers alone, without defaults. A default in place of an answer that was
  never recorded could make `PURGE_PATH` name something that the user did not install.
- **D112:** Using the answers of a module that was not resolved is an error. Otherwise a forgotten call would give hooks
  empty `ANSWER_<NAME>` variables and drop lines such as `PURGE_PATH`, without a message.

## Design changes

None. `docs/v2-design.md` does not name these arrays or functions.

## Open questions

None.
