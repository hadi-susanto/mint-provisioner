# Mint Provisioner Agent Guidelines

These rules apply to every Bash file in the repository: the `mp` entrypoint, the root `install.sh`, `cmd/*.sh`, `lib/**`,
module hooks, `ui/mp-ui`, `tools/*` and `tests/*`.

## General Guidelines

- Use Bash with `#!/usr/bin/env bash`.
- Every executable script (`mp`, root `install.sh`, `cmd/*.sh`, module hooks, `ui/mp-ui`, `tools/*`, `tests/*.sh`)
  must enable strict mode immediately after the shebang using `set -euo pipefail`.
- Sourced libraries (`lib/**/*.sh`) must not change the caller's shell options. They must remain compatible with
  `set -euo pipefail`.
- Libraries must have a load-once guard (`__MP_<AREA>_<NAME>_LOADED`, for example `__MP_CORE_CONF_LOADED`).
- Quote variable expansions unless word splitting or pathname expansion is intentional.
- Use `1` and `0` for internal Boolean variables and associative-array options.
  Use `true` and `false` strings only for Boolean values originating from
  environment variables.
- Use guard clauses and avoid unnecessary nesting.
- Prefer small, readable validation appropriate for this project.
- The only non-interactive switches are `-y`/`--yes` and `--non-interactive`. Do not add `NON_INTERACTIVE`-style
  environment overrides, and do not add module-specific environment variables that answer questions: answers come
  only from `--set`, `--set-file`, `--answers`, the registry or a prompt.
- Configuration files (`module.conf`, `categories/*.conf`, `registry/<id>.conf`, `mp.conf`) are parsed as data. Never
  `source` or `eval` them. `questions.json`, `registry/<id>.answers.json` and `--answers` files are read only through
  `jq`; never `eval` its output.
- Modules never prompt. They declare questions in `questions.json`; only `lib/core/prompt.sh` reads user input.
- Preserve unrelated user changes in the working tree.
- Prefer (( ... )) for arithmetic conditions and numeric boolean flags. Prefer [[ ... ]] for string comparisons,
  pattern matching, and filesystem tests.

## Safety

- Do not run `sudo` unless explicitly requested.
- Do not install packages, add APT repositories or PPAs, modify services, or write under `/etc`, `/usr`, `/opt`, or
  other system directories unless explicitly requested.
- Do not run `mp install`, `mp upgrade` or `mp remove` against the real system during validation, and never run a
  module hook outside the test sandbox.
- Do not touch the real `~/.local/state/mint-provisioner`, `~/.config/mint-provisioner` or
  `~/.cache/mint-provisioner`. Use the `MP_*_DIR` overrides and the test sandbox.
- Tests never reach the network. GitHub, GitLab and vendor responses come from `tests/fixtures/`.
- Prefer syntax checks, static analysis, mocks, temporary directories, and isolated test fixtures.
- Do not commit, push, merge, or modify unrelated files unless requested.

## Function Documentation

- Document public or reusable Bash functions with a concise comment block.
- Documentation should include, when applicable:
  - A short description
  - Parameters
  - Output written to stdout
  - Non-zero return behavior
- Do not document `return 0` when success is the function's only normal return behavior.
- Functions prefixed with `__` are private helpers.
- Private helpers do not require documentation when their purpose is clear from their name and implementation.
- Document a private helper when its behavior, parameters, output, or return codes are not obvious.

Example:

```bash
##
# module_conf_path <id>
#
# Builds the path of a module's module.conf.
#
# Parameters:
#   id    Module ID.
#
# Output:
#   Prints the absolute module.conf path.
#
# Returns:
#   1 when the module ID is invalid.
#
module_conf_path() {
    ...
}
```

## Variable Scope and Function Parameters

* Prefer passing values to functions as parameters instead of relying on global variables.
* Keep global variable usage to a minimum. Use globals only when the value genuinely represents shared script state.
* When a global variable is intended for internal use only, prefix its name with `__` to indicate that it is private.
* Do not use a global variable merely to avoid passing a parameter.
* Prefer `local` variables inside functions unless the variable intentionally needs to affect a broader scope.
* Required parameters are positional and come first. Optional parameters are `--flag value` pairs after them, parsed by
  the function's own `case` loop; an unknown flag is an error (status 2). Do not add optional positional parameters. A
  list of any length (`<package>...`) comes last, after the flags.
* A function that would need more than four required values takes the caller's associative array through a nameref.

Prefer:

```bash
install_module() {
    local id="$1"

    resolve_module "$id"
}
```

Instead of:

```bash
MODULE_ID="vscode"

install_module() {
    resolve_module "$MODULE_ID"
}
```

When internal shared state is unavoidable:

```bash
__cached_categories=""

list_categories() {
    if [[ -n "$__cached_categories" ]]; then
        printf '%s\n' "$__cached_categories"

        return 0
    fi

    ...
}
```

### Exception: Library Result Sets

A library function whose result needs three or more output arrays may publish them as library-owned globals
instead of taking one nameref parameter per array. One or two outputs still use nameref parameters.

* Declare the arrays at file scope with `declare -g`, after the load-once guard.
* Use a public, library-specific uppercase prefix (for example `INSTALL_PLAN_*`), because callers read them.
* Reset every array at the start of each call that fills them, so callers never see a previous result.
* Document each array in the filling function's comment block. Callers read them and must not modify them.

The same applies to data that a library keeps for each module during the whole run, whatever the number of arrays, such
as `QUESTION_*` and `ANSWERS_*`. Key it by `<id>` or `<id>.<NAME>`. A call that fills it replaces the entries of its
module and keeps those of the others. Input that several calls collect is private to the library (`__ANSWERS_GIVEN`)
and is not reset.

### Nameref Shadowing

A nameref resolves the caller's variable name inside the called function's scope. When that function (or anything it
calls) declares a local with the same name, the nameref binds to the local instead of the caller's array. An
associative array then silently becomes a string or an indexed array, and a key such as `[URL]` is evaluated
arithmetically, failing under `set -u` with `URL: unbound variable`.

Bash looks a variable up in the current function first, then in its callers, and a nameref holds only a name. The
prefix of a local therefore depends on whether the function **receives a variable name**: it has a `local -n`, or takes
a name only to pass it on.

| Variable | Name | Example |
|---|---|---|
| Global of a library | The library's prefix | `QUESTION_TYPE`, `__HOOKS_WORK_DIRS` |
| Local of a function that receives no variable name | Plain | `key`, `line`, `status` |
| Local of a function that receives a variable name | A leading underscore | `_key`, `_line`, `_status` |
| The same, when the local is itself passed on by name | At least two words, and no leading underscore | `plan_answers`, `target_id` |
| Nameref | What it holds, with a `_ref` suffix | `config_ref`, `answers_ref` |
| String holding a variable name to pass on | A `_name` suffix | `_given_name` |
| Module ID, in every function | `module_id` | |
| Category ID, in every function | `category_id` | |

* Never pass a variable by name that starts with `_`, ends in `_ref`, or is called `module_id` or `category_id`: the
  called function may have a local with that name. To pass on what a nameref points to, pass the original name (`"$2"`
  or `"$_given_name"`).
* An array that such a function passes on is named after the library or the function (`answers_recorded`), so it differs
  from the names its own callers use.
* Check every function between the caller and the function that dereferences the nameref; a nested helper that
  receives the same name can be shadowed by a local of an intermediate function.
* Test functions that fill a caller's array with the variable name real callers use, not only a convenient test name.
* `tests/test_naming.sh` checks these rules in `lib/`, `cmd/` and the tools. `tests/lib/harness.sh` keeps its
  `harness_` prefix, because its locals are visible in every test.

```bash
# Receives a variable name, so its locals start with an underscore.
category_names() {
    local -n names_ref="$1"

    local category_id
    local _file

    ...
}
```

## Return and Exit Statements

Functions, including `main`, end with `return`, never `exit`. `exit` is allowed only in top-level code outside any
function, such as the Bash version guard in the `mp` entrypoint, a guard in the root `install.sh` that runs before
`main`, or a module hook that defines no functions (see Shell Script Structure). The script's final `main "$@"`
turns `main`'s status into the exit status.

Place a blank line before standalone `return` and `exit` statements when they follow another statement in the same
block.

Correct:

```bash
if (( failed )); then
    log_error "Operation failed"

    return 1
fi
```

Incorrect:

```bash
if (( failed )); then
    log_error "Operation failed"
    return 1
fi
```

Compact guard expressions are allowed when they improve clarity:

```bash
module_load "$id" config || return $?
```

## Guard Clauses

Prefer guard clauses to reduce nesting and keep the main execution path easy to follow.

Use the || operator only for simple control-flow guard clauses that immediately execute return, continue, break, or
exit.

If additional work is required (for example logging, cleanup, notifications, or any other statements), use an
explicit if statement.

Allowed:

```bash
module_load "$id" config || return $?
[[ -f "$file" ]] || continue
__parse_args options args "$@" || return $?
mkdir -p -- "$dir" || return $?
```

Prefer:

```bash
if [[ -z "$strategy" ]]; then
    log_error "[$id] STRATEGY is required"

    return 1
fi

# Continue with the main logic.
```

Inside loops, prefer `continue` when it keeps the main processing path flat and clear:

```bash
for file in "${files[@]}"; do
    if [[ ! -f "$file" ]]; then
        continue
    fi

    parse_conf "$file"
    validate_module "$file"
    print_module "$file"
done
```

Do not introduce a guard clause when the conditional body contains only a single simple operation and the positive
condition is easier to read directly.

Prefer:

```bash
for file in "${files[@]}"; do
    if [[ -f "$file" ]]; then
        parse_conf "$file"
    fi
done
```

Instead of:

```bash
for file in "${files[@]}"; do
    if [[ ! -f "$file" ]]; then
        continue
    fi

    parse_conf "$file"
done
```

The same principle applies outside loops. Do not use an early `return` solely to avoid nesting a single simple
statement.

Prefer:

```bash
if (( force )); then
    args+=(--force)
fi
```

Instead of:

```bash
if (( ! force )); then
    return 0
fi

args+=(--force)
```

Use judgment based on readability rather than applying guard clauses mechanically.

## Error Handling

- Check failures from operations required for the command to succeed.
- Log a useful error before returning or exiting with a non-zero status.
- Do not log an error and then silently report success.
- Preserve meaningful exit codes: 0 success, 1 failure, 2 usage error (including a module that is not found) or a
  required confirmation without a terminal and without `-y`.
- Optional operations may log a warning and continue when their failure does not invalidate the result.

## Shell Script Structure

All executable-style shell scripts follow a consistent entry-point structure.

* Define a `main()` function as the primary entry point.
* End the script with an explicit `main "$@"` call.
* Scripts that accept or route command-line arguments should define a private `__parse_args()` function before
  `main()`.
* `__parse_args()` should use an associative array to store parsed commands and options, and an indexed array for
  remaining positional arguments when applicable.
* Store the selected command in the `CMD` key.
* A command must not be replaced once `CMD` has been set. If parsing attempts to select another command, log an
  error and return `2`.
* Keep command dispatch explicit using a `case` statement in `main()`. Do not dynamically derive executable script
  paths from arbitrary command input.
* Scripts that do not accept command-line options or perform command routing may omit `__parse_args()`, but should
  still use the `main()` entry-point pattern.
* Exception: a module hook that defines no functions may omit `main()` and run top to bottom, using `exit` instead of
  `return`. Once a hook defines a function, put its flow in `main()`.
* Exception: the `mp` entrypoint defines no functions. It runs top to bottom (strict mode, the Bash version guard,
  the exported paths) and ends with `exec bash "$MP_CMD/main.sh" "$@"`.
* Exception: test files (`tests/test_*.sh` and the test files under `tests/fixtures/`) define `test_*` functions and
  end with `run_tests` instead of `main "$@"`. `tests/lib/harness.sh` is sourced like a library but owns the test
  process: it may set traps and shell options.

Example structure:

```bash
__parse_args() {
    local -n options_ref="$1"
    local -n args_ref="$2"
    shift 2

    options_ref=(
        [CMD]=""
    )

    args_ref=()

    # Parse arguments...
}

main() {
    local -A options
    local -a args

    __parse_args options args "$@" || return $?

    case "${options[CMD]}" in
        # Explicit command handlers...
    esac
}

main "$@"
```

## Libraries

- At file scope a library holds only the load-once guard, `source` of its dependencies, `readonly` constants and
  function definitions. It never runs external commands, checks the environment, creates files or calls `exit` when
  sourced.
- Every directory comes from a function that honors its override variable (`MP_STATE_DIR`, `MP_CONFIG_DIR`,
  `MP_CACHE_DIR`, `MP_INSTALL_DIR`, `MP_BIN_DIR`), never from a `readonly` derived from the environment at source time.
- Libraries source dependencies through `$MP_LIB` (exported by `mp`).
- Every script and library sources each library it uses directly. Above each `source`, a library has
  `# shellcheck source=/dev/null`, and a command has the path of the library, such as
  `# shellcheck source=lib/core/log.sh`. `shellcheck -x` reads a library again for every path that leads to it, which
  took over 2 GB for one command; this way it reads each one once. So ShellCheck does not know the arrays of other
  libraries when it checks a library: a missing index is found only by a test. `tests/test_shellcheck.sh` checks the
  comments.
- Logs go to stderr. A function that returns structured data fills a nameref the caller passes; stdout is used only
  for documented output.
- Build command arguments as arrays. Never build a command string and split it.

## Validation

After modifying Bash files:

- Run `bash -n` on every changed Bash script.
- Run `tools/shellcheck-all` (`shellcheck -x` on every Bash file in parallel, from the repository root so `source` paths
  resolve).
  ShellCheck cannot follow namerefs: put `# shellcheck disable=SC2034,SC2178` with a reason directly above a function
  that writes through a nameref (or whose array is only used through one), adding `SC2153` when it misreads an option
  key as a misspelled variable, never as a file-wide or `.shellcheckrc` disable.
- Run `tests/run.sh` and add tests for new behavior. The runner's sandbox provides the mocks and temporary
  directories. `tools/check` runs ShellCheck and the tests in one step, as CI does.
- After a module or category change, run `tools/gen-catalog` and commit the generated docs; `tests/run.sh` fails
  when they are stale.
- Do not perform real package installation or system configuration as part of routine validation.
- Review the final diff for unrelated changes.
