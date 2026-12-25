# 02e: Prompts, Lock and Sudo

Status: Implemented. Branch: `v2/02e-interactive`. Depends on 02a.

## Goal

Add what a command that changes the system needs around its work: asking the user, keeping a second run out, and
holding sudo. No command uses these libraries yet; `mp install` (02g) is the first.

## Scope

In scope:

- `lib/core/`: `prompt.sh`, `lock.sh`, `sudo.sh`.
- Harness: `run_dialog`, which types a reply only after its prompt is shown; its row in `tests/README.md`.
- The `lib/core/` line of the layout in `CLAUDE.md` and `docs/v2-design.md`; the status in `docs/specs/README.md`.

Out of scope: asking module questions, which joins these prompts to the answers (02g).

This spec and 02f do not depend on each other and may be implemented in either order.

## Design

### Prompts: `prompt.sh`

The only code that reads user input (D17). It reads from the terminal on stdin and prints its prompts, lists
and hints, such as that two secrets differ, to `/dev/tty`, so they are visible wherever stdout and stderr go (D81).
Required parameters are positional, the rest are flags (D56):

| Function | Behavior |
|---|---|
| `ask_text <prompt> <result_name> [--default <text>]` | Line editor, pre-filled with the default |
| `ask_choice <prompt> <result_name> --choice <value> <label>... [--default <value>]` | Numbered list; Enter takes the default |
| `ask_multi <prompt> <result_name> --choice <value> <label>... [--default <values>]` | Numbered list; numbers separated by spaces, in a line editor pre-filled with the numbers of the defaults |
| `ask_secret <prompt> <result_name>` | No echo; asked twice until both match |
| `ask_confirm <prompt> <result_name> [--default <1\|0>]` | `[Y/n]`, `[y/N]`, or `[y/n]` without a default; the result is `1` or `0` |
| `ask_word <prompt> <word>` | 0 only when the exact word is typed |

```bash
ask_text "Port" port --default 3306
ask_choice "Channel" channel --default code --choice code "Stable" --choice code-insiders "Insiders"
ask_confirm "Continue?" confirmed --default 0
```

- `--choice` is the one required flag: it repeats and takes two words, which avoids a `value:label` format that breaks
  on values with a colon.
- Returns 0 with the answer, 1 when cancelled (for `ask_word` also when another word is typed), and 2 when stdin is not
  a terminal or `/dev/tty` cannot be opened, without printing anything. "No" is an answer, not a cancel (D78). The
  result variable is set only with status 0.
- Ctrl-D cancels on an empty line. In the line editor of `ask_text` and `ask_multi` it is an editing key while the line
  has text, such as a pre-filled default. Ctrl-C always ends the command.
- The functions check only what they need to understand the reply, and ask again otherwise: the number of a listed
  choice, or yes or no. Limits, patterns and empty replies belong to the question and are checked by the caller (D79).
  A `number` question is asked with `ask_text`.
- Without a default, Enter asks again in `ask_choice` and `ask_confirm`. An empty `--default`
  means none.
- `ask_multi` joins the values with commas in the order of the list; a number typed twice counts once. An empty line
  means nothing chosen, so defaults can be cleared.
- An unknown flag, a missing flag value, no `--choice`, or a `--default` that is not among the choices is a programming
  error: logged to stderr, status 2.

### Lock: `lock.sh`

`lock_acquire` opens `$(mp_state_dir)/mp.lock` (creating the directory), takes an exclusive `flock -n` and writes its
PID into the file. When another run holds it, it logs `another mp run is in progress (PID 1234)` and returns 1 at once
(D14).

- The file is opened without truncating it, so a failed attempt does not erase the holder's PID. It is emptied only once
  the lock is held; otherwise digits of a longer, older PID would remain.
- The holder may not have written its PID yet. The message then leaves out the part in parentheses.
- Any other failure, of the directory, the file or `flock` itself, is logged as such and returns 1. Only the status that
  `flock` gives for a held lock is reported as another run.
- The lock ends with the process; the file stays. A crash needs no cleanup.
- Children inherit open descriptors, so a program that a hook leaves running would keep the lock. `lock_release_child`,
  called in a child before it starts anything, closes the descriptor there; 02g uses it for hooks, and the sudo refresh
  uses it too. It does nothing when no lock is held, because read-only commands run hooks as well.

Only `mp install`, `mp remove` and later `mp upgrade` take the lock.

### Sudo: `sudo.sh`

| Function | Behavior |
|---|---|
| `sudo_refuse_root` | Returns 1 with an error when `id -u` prints 0 |
| `sudo_start [--interval <seconds>]` | Gets sudo once, then refreshes it with `sudo -n -v` in the background, every 60 seconds by default; 1 with an error when sudo is refused |
| `sudo_stop` | Ends the refresh; safe to call twice or without a start |

- `sudo_start` runs `sudo -n true` first, and `sudo -v`, which may ask for the password, only when that fails (D80).
  The message of a failed `sudo -n true` is hidden, because the password prompt follows.
- It runs after all answers and the confirmation, and only when a planned module needs root. Every `package` module does
  (D18).
- The first refresh comes after one interval. `--interval` exists for the tests, which stop after 10 seconds.
- The refresh stops by itself, without a message, when the command is gone or when `sudo -n -v` fails. It outlives a
  killed run by one interval at most.
- The refresh has stdin, stdout and stderr on `/dev/null`, and `sudo_stop` also ends its `sleep`. Otherwise that `sleep`
  would keep a pipe open, and `mp install | tee log` would end up to a minute late.
- Commands call `sudo_stop` from their `EXIT` trap; the library sets no trap.

### Harness: `run_dialog`

`run_dialog <steps_name> <command> [arg...]` runs a command on a pseudo-terminal like `run_tty`, with the same results.
`steps` is an indexed array of pairs: a text to wait for in the new output, and the keys to type then. `run_tty` types
everything at once, before a prompt turns the echo off, so it shows a secret even when `ask_secret` is right. A text
that does not come within 2 seconds ends the command and fails the test, naming the text.

## Tests

| File | Covers |
|---|---|
| `test_prompt.sh` | On a pseudo-terminal: every function, with and without defaults, asking again, "no" and cancel told apart, Ctrl-D on an empty and on a pre-filled line, Ctrl-C, defaults of `ask_multi` cleared, numbers typed twice and out of order, secrets not echoed and mismatch, choices with colons and spaces; prompts shown, and nothing written to the files, when stdout and stderr are redirected; no terminal gives 2 and no output; every programming error |
| `test_lock.sh` | Second run refused with the first PID, PID kept after a refused attempt, a shorter PID after a longer one, held without a PID, directory that cannot be created, free after exit and after `kill -9`, not held by a child that called `lock_release_child`, which does nothing without a lock |
| `test_sudo.sh` | No `sudo -v` when `sudo -n true` works, else once; both refused returns 1; with a short interval: refresh running and stopped, stops when the parent dies and when `sudo -n -v` fails; a pipe on stdout closes as soon as the command ends; root refused |
| `test_harness.sh` | New cases: `run_dialog` types after the text is shown, passes the status, and fails when a text never comes |

`EUID` cannot be set in Bash, so `sudo_refuse_root` reads `id -u`, which the test mocks.

## Decisions

- **D14:** One `install`, `remove` or `upgrade` at a time, enforced with `flock` on the state directory.
- **D18:** sudo is cached once, after all answers and the confirmation, and refreshed in the background until the run
  ends.
- **D78:** `ask_confirm` gives its answer in a variable, and its status only tells whether there is one. "No" is a valid
  answer to a `confirm` question, while Ctrl-D ends the command.
- **D79:** `prompt.sh` does not check limits, and has no function for numbers. `questions_check_answer` already checks
  every answer, whatever its source, so a second copy of the rules could only differ from it.
- **D80:** `sudo -n true` comes before `sudo -v`. By default `sudo -v` asks for a password unless all sudoers entries of
  the user are `NOPASSWD`, so `mp install -y` without a terminal could fail although its commands need no password.
- **D81:** Prompts go to `/dev/tty`, not stderr. With `mp install vscode 2>log`, stdin is still a terminal, so `mp`
  asks, and a prompt in the file would look like a command that hangs. Log lines stay on stderr.

## Design changes

Applied to `docs/v2-design.md` and `CLAUDE.md`: `lock` and `sudo` in the `lib/core/` line of the layout.

## Open questions

None.
