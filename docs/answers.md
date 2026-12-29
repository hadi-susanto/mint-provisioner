# Answers

How `mp` finds the answer to each question of a module. The questions are declared in `questions.json`, described in
[`questions.md`](questions.md).

**Status:** used by `mp questions`, `mp plan` and `mp install`.

## Where an answer comes from

For each question, the first of these that has an answer wins:

| Order | Source | Example |
|---|---|---|
| 1 | `--set`, or `--set-file` for a `secret` | `--set mysql.port=3307`, `--set-file mysql.root_password=pw.txt` |
| 2 | `--answers <file>` | A JSON file, see [Sample](#sample) |
| 3 | A prompt, only in `mp install` on a terminal | It starts from the value of 4 or 5 |
| 4 | The answer recorded by the last install | `~/.local/state/mint-provisioner/registry/mysql.answers.json` |
| 5 | The `default` of the question | `"default": 3306` |

- The module is an ID or an alias, and the question name may be in any case: `mysql.port` is `mysql.PORT`.
- When the same `--set` is given twice, the last one wins.
- `--set-file` reads the first line of the file. A `secret` is accepted only this way, because `ps` shows the text of
  `--set` to every user. `/dev/fd/N` works, so the secret need not be stored in a file.

## Sample

An answers file for the [`mysql` sample](questions.md#sample):

```json
{
  "mysql": { "CUSTOM_PORT": true, "PORT": 3307, "TOOLS": ["shell"] },
  "vscode": { "CHANNEL": "code-insiders" }
}
```

A command for `mysql` only skips `vscode`, so one file can serve many commands. With this file, a first install finds:

| Question | Answer | From |
|---|---|---|
| `CHANNEL` | `lts` | Default |
| `CUSTOM_PORT` | `1` | File |
| `PORT` | `3307` | File |
| `DATA_DIR` | `/var/lib/mysql` | Default |
| `TOOLS` | `shell` | File |
| `ROOT_PASSWORD` | | Missing: it needs `--set-file` or a prompt |

## Rules

- An answer is one line and not empty; only a `multi` may have nothing chosen (`--set mysql.tools=`), unless `min`
  forbids it (D67).
- In an answers file, a value has the JSON type of its question, or is the text that the registry stores. So `true` and
  `"1"` both work for a `confirm`, and the number `1` does not.
- A `confirm` accepts `yes`/`no`, `true`/`false` and `1`/`0`. A `multi` in `--set` is a comma-separated list.
- Every answer from the command line or the file is checked. A wrong one is refused with the reason, and never replaced
  by the default:

  ```text
  [ERR ] --set: [mysql] PORT must be at least 1024
  ```

- `--set` for a module that the command does not target is an error; in an answers file it is skipped. A question that
  the module does not have is an error in both.

### Skipped questions

A question that `when` skips takes its `default`, or has no answer without one. A given answer that differs is not used,
with a warning. A recorded one is ignored silently.

```text
[WARN] [mysql] the answer given for PORT is not used: the other answers skip this question
```

### Prompts

`mp install` on a terminal asks every question that no option or answers file answers, also in a reinstall (D63).
`--non-interactive` turns that off; a question that still has no answer is then an error.

- The prompt starts from the recorded answer, else from the default. Enter takes it.
- A refused reply shows the reason, and the prompt starts again from that reply.
- Ctrl-D cancels. Nothing has been installed yet.

### Recorded answers

- Every answer is recorded, except those of `secret` questions and questions without an answer.
- A recorded answer that is no longer valid gives a warning, and the default is used. `mp upgrade` does not upgrade the
  module then, because it neither asks nor shows the answers (D121).
- Choices that come from `choices.sh` are not checked again for a recorded answer or a default, so an upgrade does not
  depend on the network for them (D66).
- A broken `<id>.answers.json` is an error. It is never read as "no answers".

## How it works

This part is for contributors. The code is in `lib/core/answers.sh`. The comment above each function lists its
parameters and return values.

### Flow

```text
--answers            --set               --set-file
  |                    |                    |
  |  answers_read_file |  answers_read_set  |  answers_read_secret
  |                    |                    |
  |    each checks its answers, and runs choices.sh when a question needs it
  v                    v                    v
__ANSWERS_GIVEN
  |
  |  answers_resolve [--ask | --strict]
  |    per question, in file order: does `when` ask it?
  |      yes: given, else the prompt with --ask, else recorded, else default, else missing
  |      no:  default, else no answer
  v
ANSWERS_VALUE, ANSWERS_MISSING
  |
  +--> answers_substitute   {NAME} in module.conf
  +--> answers_env          ANSWER_<NAME> for the hooks
  +--> answers_record       what the registry stores, without secrets
```

Only `answers_resolve --ask` prompts, through `prompt.sh`. The read-only commands show a missing answer as
missing (D61). `mp remove` uses `answers_load_recorded` instead, which takes the recorded answers alone (D111).

### Arrays

The library owns these arrays and keeps the answers of every module of the command in them (D109). Commands read the
first two and never change them:

| Array | Key | Example |
|---|---|---|
| `ANSWERS_VALUE` | `<id>.<NAME>` | `[mysql.PORT]=3307` |
| `ANSWERS_MISSING` | `<id>`; the names are newline-joined | `[mysql]=ROOT_PASSWORD` |
| `__ANSWERS_GIVEN` (private) | `<id>.<NAME>` | `[mysql.PORT]=3307` |

Answers are text everywhere: a `multi` is comma-joined and a `confirm` is `1` or `0`. A question without an answer is
absent from `ANSWERS_VALUE`. A module without an entry in `ANSWERS_MISSING` was not resolved, and using its answers is an
error (D112).

The prefix is `ANSWERS_` because hooks get `ANSWER_<NAME>`: a global array of that name would hide the variable from the
hook.

### Functions

| Function | Purpose |
|---|---|
| `answers_read_file <file> <targets_name>` | Adds the answers of an `--answers` file |
| `answers_read_set <text> <targets_name>` | Adds one `--set`; called after the file, so it wins |
| `answers_read_secret <text> <targets_name>` | Adds one `--set-file` |
| `answers_has_given <id>` | Whether any answer was given for a module |
| `answers_resolve <id> [--ask \| --strict]` | Finds the answer to each question of one module; `--strict` refuses a recorded answer that is not valid any more, for `mp upgrade` |
| `answers_load_recorded <id>` | Takes the answers of one module from the registry alone |
| `answers_drop_unlisted <id>` | Deletes the answers that `choices.sh` does not list now |
| `answers_substitute <id> <config_name> [--only <key>]` | Replaces `{NAME}` in a loaded `module.conf` |
| `answers_env <id> <env_name>` | Adds `ANSWER_<NAME>` to a hook environment |
| `answers_record <id> <recorded_name>` | Selects the answers to store in the registry |

The modules must be loaded with `questions_load` first. The `answers_read_*` functions return 2 for a wrong answer,
which is a usage error, and 1 when an answer cannot be checked, for example because `choices.sh` failed.

Finding the answers:

```bash
targets=(mysql)

questions_load mysql
answers_read_set mysql.custom_port=yes targets
answers_read_set mysql.port=3307 targets
answers_resolve mysql

printf '%s\n' "${ANSWERS_VALUE[mysql.PORT]}"    # 3307
printf '%s\n' "${ANSWERS_MISSING[mysql]}"       # ROOT_PASSWORD
```

Using them:

```bash
declare -A config=(
    [NAME]="MySQL" [DESCRIPTION]="Database" [CATEGORY]="database" [SOURCE]="native" [STRATEGY]="package"
    [PACKAGE]="mysql-{CHANNEL}" [PURGE_PATH]=".mysql/{CHANNEL}"
)
declare -A env=() recorded=()

answers_substitute mysql config
answers_env mysql env
answers_record mysql recorded

printf '%s\n' "${config[PACKAGE]}"               # mysql-lts
printf '%s\n' "${config[PURGE_PATH]}"            # .mysql/lts
printf '%s\n' "${env[ANSWER_PORT]}"              # 3307
printf '%s\n' "${env[ANSWER_ROOT_PASSWORD]}"     # empty: no answer yet
printf '%s\n' "${recorded[PORT]}"                # 3307
```

`answers_substitute` leaves out a line whose placeholder has no answer. Otherwise `PURGE_PATH=".config/foo/{NAME}"`
would become `.config/foo/`, and `--purge` would delete the whole folder. It is an error when a required key has no line
left. `mp remove` passes `--only PURGE_PATH`, which changes this key alone and requires nothing: a question that the
catalog added after the install has no answer, and must not block a removal.

### Reading an answers file

`answers_read_file` reads the file with one `jq` call. The program, `lib/jq/answers-read.jq`, prints four items per
answer: module, question name, JSON type and text. For this file:

```json
{
  "mysql": { "CUSTOM_PORT": true, "PORT": 3307, "TOOLS": ["shell", "router"], "DATA_DIR": "/data" },
  "vscode": { "CHANNEL": "code" }
}
```

| Module | Name | JSON type | Text |
|---|---|---|---|
| `mysql` | `CUSTOM_PORT` | `boolean` | `true` |
| `mysql` | `PORT` | `number` | `3307` |
| `mysql` | `TOOLS` | `array` | `shell,router` |
| `mysql` | `DATA_DIR` | `string` | `/data` |
| `vscode` | `CHANNEL` | `string` | `code` |

The output is one stream with a NUL after each item, which `jq_records` (`lib/core/jq.sh`) puts in an array. With only
`PORT` in the file, and `|` for NUL:

```text
mysql|PORT|number|3307|
```

A value that no question accepts is marked, not refused here:

```json
{ "vscode": 5, "mysql": { "TOOLS": [], "PORT": null, "DATA_DIR": { "a": 1 }, "X": ["a,b"] } }
```

| Module | Name | JSON type | Text | Why |
|---|---|---|---|---|
| `vscode` | | `not-an-object` | | A module must hold `NAME: value` pairs |
| `mysql` | `TOOLS` | `array` | | Valid: nothing chosen |
| `mysql` | `PORT` | `invalid` | | `null` is not an answer |
| `mysql` | `DATA_DIR` | `invalid` | | An object is not an answer |
| `mysql` | `X` | `invalid` | | `a,b` in one item would look like two choices |

A file that is not one JSON object, such as `[]` or unfinished JSON, makes `jq` fail. Then `answers_read_file`
logs `must be one JSON object of module IDs`.

The program does not know the questions. `answers_read_file` skips the modules that are not targets, and
`__answers_add` compares the type with the question, turns `true` into `1` and checks the value. So `1` for a `confirm`
arrives as `number` and is refused, while `"1"` arrives as `string` and is accepted.
