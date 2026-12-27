# docs

| Path | Content |
|---|---|
| `v2-design.md` | v2 design spec; authoritative until the code exists |
| `commands.md` | How to use the implemented `mp` commands: options, output, exit codes |
| `schema.md` | The `module.conf` keys per source and strategy, with status; `tests/test_schema.sh` keeps it in step with `lib/core/schema.sh` |
| `questions.md` | The `questions.json` fields for module authors, and how `module.conf` and hooks use the answers |
| `hooks.md` | The scripts a module may ship: when they run, their environment, and how they share data |
| `answers.md` | How the questions get their answers: options, answers files, recorded answers and defaults |
| [`specs/`](specs/README.md) | One implementation spec per phase, numbered decisions (`D1`, `D2`, …), template and conventions. For contributors. |
| `catalog/` | Generated module catalog: `README.md` and one page per category. Written by `tools/gen-catalog`; never edit by hand. |

User documentation (configuration, commands, writing a module) is added here as each part is implemented.
