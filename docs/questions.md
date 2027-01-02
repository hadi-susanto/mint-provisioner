# questions.json

A module that needs input declares its questions in `modules/<id>/questions.json`. `mp` finds the answers before it
starts any work; a module and its hooks never prompt. A module without questions has no such file.

**Status:** the format is checked by the contract tests. `mp questions` and `mp info` show the questions, and `mp plan`
the answers; `mp install` asks them.

## Format

```json
{
  "questions": [
    { "name": "CUSTOM_PORT", "type": "confirm", "prompt": "Use a port other than 3306?", "default": false },
    { "name": "PORT", "type": "number", "prompt": "Port", "min": 1024, "max": 65535, "default": 3306,
      "when": { "CUSTOM_PORT": true } }
  ]
}
```

One object with one list, `questions`, asked in this order. An unknown field, also one that the type does not use, is an
error, so a misspelled `default` is found. Texts are one line and never empty. The keys of a question may be in any
order. [Sample](#sample) shows every type.

| Field | Types | Meaning |
|---|---|---|
| `name` | all, required | Capital letters, digits and `_`, starting with a letter; unique in the file. `VERSION`, `UBUNTU_CODENAME` and `UBUNTU_VERSION` are reserved. |
| `type` | all, required | See below |
| `prompt` | all, required | Question text |
| `choices` | `choice`, `multi` | List of `{ "value", "label" }`. A value is unique and has no comma. Without it, `choices.sh` provides them. |
| `default` | all but `secret` | Must be a valid answer, in the JSON type below |
| `min`, `max` | `number`, `multi`, `text`, `secret` | Bounds, inclusive: the number itself, how many choices, or how many characters |
| `pattern` | `text` | Bash extended regular expression that the answer must match; add `^` and `$` to match all of it |
| `when` | all | Ask only when every earlier answer matches; see below |

| Type | Answer | JSON type | As text |
|---|---|---|---|
| `choice` | One of the choices | string | The value |
| `multi` | Any number of the choices | list of strings | Comma-separated values |
| `text` | One line | string | The text |
| `number` | A whole number of at most 18 digits, without leading zeros | number | The number |
| `confirm` | Yes or no | `true`, `false` | `1`, `0` |
| `secret` | One line, never recorded or shown | | The text |

## Sample

A made-up `modules/mysql/questions.json` with every type:

```json
{
  "questions": [
    {
      "name": "CHANNEL",
      "type": "choice",
      "prompt": "Which MySQL version?",
      "choices": [
        { "value": "lts", "label": "LTS (recommended)" },
        { "value": "innovation", "label": "Innovation" }
      ],
      "default": "lts"
    },
    {
      "name": "CUSTOM_PORT",
      "type": "confirm",
      "prompt": "Use a port other than 3306?",
      "default": false
    },
    {
      "name": "PORT",
      "type": "number",
      "prompt": "Port",
      "min": 1024,
      "max": 65535,
      "default": 3306,
      "when": { "CUSTOM_PORT": true }
    },
    {
      "name": "DATA_DIR",
      "type": "text",
      "prompt": "Data directory",
      "pattern": "^/",
      "default": "/var/lib/mysql"
    },
    {
      "name": "TOOLS",
      "type": "multi",
      "prompt": "Extra tools",
      "choices": [
        { "value": "shell", "label": "MySQL Shell" },
        { "value": "router", "label": "MySQL Router" }
      ],
      "default": []
    },
    {
      "name": "ROOT_PASSWORD",
      "type": "secret",
      "prompt": "Root password",
      "min": 12
    }
  ]
}
```

`ROOT_PASSWORD` has no default, as no `secret` may have one, so it always needs an answer. The other questions can be
answered in an `--answers` file:

```json
{
  "mysql": { "CUSTOM_PORT": true, "PORT": 3307, "TOOLS": ["shell"] }
}
```

With that file and a password, the hooks of the module get:

```text
ANSWER_CHANNEL=lts
ANSWER_CUSTOM_PORT=1
ANSWER_PORT=3307
ANSWER_DATA_DIR=/var/lib/mysql
ANSWER_TOOLS=shell
ANSWER_ROOT_PASSWORD=<the password>
```

## Answers

- Every question that is asked needs an answer that is not empty; only a `multi` may have nothing chosen, unless `min`
  forbids it (D67). For something optional, ask a `confirm` first and use `when`.
- A default is not used silently in place of a wrong answer: every answer given is checked, and refused with the reason.
- The answers are recorded and reused by upgrades, except those of `secret` questions.
- [`answers.md`](answers.md) describes how answers are given, and which one wins.

### `when`

An object of `NAME: value` pairs that name questions earlier in the file. All must match; a `multi` matches when the
value is among the chosen ones. The value has the JSON type of the other question, one string for a `multi`. A `secret`
cannot be used.

A question that is skipped takes its `default`. Without one it has no answer and is not recorded.

## Using the answers

- **In `module.conf`:** `{NAME}` in a source or strategy key or `PURGE_PATH` is replaced with the answer, literally, as
  in `PACKAGE="{CHANNEL}"`. A `secret` or `multi` cannot be used. A line whose placeholder has no answer is left out; it
  is an error when a required key has no line left.
- **In hooks:** `ANSWER_<NAME>` holds the answer as text. It is always set, and empty without an answer.
  [`hooks.md`](hooks.md) describes the hooks.

## `choices.sh`

A `choice` or `multi` question without `choices` needs `modules/<id>/choices.sh`. It gets the question name as its
argument and prints one `value<TAB>label` line per choice:

```bash
#!/usr/bin/env bash
set -euo pipefail

# One family per line in a file of the module, used as value and label.
awk '{ print $0 "\t" $0 }' "$MP_MODULE_DIR/families.txt"
```

- It may use the network, never `sudo`, and is stopped after 10 seconds.
- It starts in a temporary work directory. Files of the module are in `MP_MODULE_DIR`.
- It runs to show the choices or to check an answer from the command line or an answers file, but not for a recorded
  answer or a default (D66).

## How it works

This part is for contributors. The code is in `lib/core/questions.sh`: the file and its rules. Its `jq` programs are in
`lib/jq/`. Finding the answers is the job of `lib/core/answers.sh`, described in [`answers.md`](answers.md). The comment
above each function lists its parameters and return values.

### Flow

```text
questions.json
  |
  |  questions_load
  |    1. questions-check.jq        one line per problem; any problem stops here
  |    2. questions-read.jq         the values, as tag and value pairs
  |    3. __questions_store         fills the QUESTION_* arrays
  |    4. __questions_check_rules   checks patterns and defaults in Bash
  v
QUESTION_* arrays
  |
  +--> questions_choices              runs choices.sh when the file has no choices
  +--> questions_check_answer         checks one answer
  +--> questions_check_placeholders   checks {NAME} in module.conf
  +--> answers.sh                     finds the answers, see answers.md
```

The file is read only by `questions_load`; every later step uses the arrays. Nothing here prompts: that is the
job of `answers.sh`.

### Arrays

`questions_load` fills these arrays. All but `QUESTION_NAMES` are keyed by `<id>.<NAME>`, and a key is absent when the
question does not have the field. Lists hold one item per line. The values are those of the sample:

| Array | Example key | Value |
|---|---|---|
| `QUESTION_NAMES` | `mysql` | `CHANNEL`, `CUSTOM_PORT`, … in file order |
| `QUESTION_TYPE` | `mysql.PORT` | `number` |
| `QUESTION_PROMPT` | `mysql.PORT` | `Port` |
| `QUESTION_CHOICES` | `mysql.TOOLS` | `shell<TAB>MySQL Shell`, `router<TAB>MySQL Router` |
| `QUESTION_DEFAULT` | `mysql.CUSTOM_PORT` | `0` |
| `QUESTION_WHEN` | `mysql.PORT` | `CUSTOM_PORT<TAB>1` |
| `QUESTION_LIMITS` | `mysql.PORT` | `min<TAB>1024`, `max<TAB>65535` |

### Functions

| Function | Purpose |
|---|---|
| `questions_load <id>` | Validates the file and fills the arrays |
| `questions_choices <id> <NAME>` | Makes sure `QUESTION_CHOICES` is filled, running `choices.sh` once when the file has no choices |
| `questions_check_answer <id> <NAME> <value> <problem_name> [--recorded]` | Checks one answer and gives the reason when it is refused |
| `questions_check_placeholders <id> <config_name>` | Checks every `{NAME}` in a loaded `module.conf` |

```bash
questions_load mysql

questions_check_answer mysql PORT 3307 problem      # returns 0
questions_check_answer mysql PORT 80 problem        # returns 1; problem="must be at least 1024"
questions_check_answer mysql TOOLS shell,x problem
# returns 1; problem="must be a comma-separated list of: shell, router"
```
