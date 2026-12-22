# 01b: Config Parser and Categories

Status: Implemented. Branch: `v2/01b-conf`. Depends on 01a.

## Goal

Add the pure-Bash `KEY=value` parser that reads every configuration file of `mp` (categories and modules now, the
registry and answers files in 02), and the category library as its first user. No command uses them yet; they are
tested as libraries.

## Scope

In scope:

- `lib/core/`: `conf.sh`, `category.sh`.
- Harness: `MP_CATEGORIES` points to an empty `$SANDBOX/categories` by default.
- `test_conf.sh`, `test_category.sh`.

Out of scope:

| Item | Spec |
|---|---|
| `module.conf` schema, modules, resolver, contract tests | 01c |
| `mp` exporting `MP_CATEGORIES` and `MP_MODULES` (D2), commands that read categories (`mp list --category`, `mp info`) | 01d |
| The optional key pattern of `conf_read`, used by the answers file | 02 |

## Design

### Parser: `conf.sh`

`conf_read <file> <result_name> <allowed_name> <repeatable_name>`

- `allowed_name` names an indexed array of the allowed keys; `repeatable_name` names an indexed array of the keys that
  may repeat.
- Reads the file line by line in pure Bash; no external process (D3). A last line without a newline is read too. An
  empty file is valid and gives an empty result.
- Line forms (D48):
  - Blank: empty, or only spaces and tabs.
  - Comment: `#` in the first column, then anything.
  - Pair: `KEY=value`, `KEY="value"` or `KEY='value'`, starting in the first column, with nothing around `=`. `KEY`
    matches `^[A-Z][A-Z0-9_]*$`.
- Values:
  - An unquoted value may not contain whitespace, `"` or `'`. `KEY=value # note` is therefore an error, reported as
    "inline comments are not allowed".
  - A quoted value is everything between the opening quote and the last character of the line, which must be the
    same quote. That quote may not appear inside; the other one may (`KEY="it's"`). `KEY="a"b"` is an error.
  - There is no escape processing, no expansion and no inline comment.
  - A value is never empty: `KEY=`, `KEY=""` and `KEY=''` are errors for every key, repeatable or not (D47). A key
    with nothing to say is left out.
- Errors, each logged as `file:line: message` with the path as given:
  - a key not in `allowed_name`, listing the allowed keys in their array order;
  - a duplicate of a non-repeatable key, naming the line of the first occurrence;
  - an empty value;
  - any other line.

  The parser reports every error in the file, then returns 1 (D6). Two cases report one error and stop: a file with a
  carriage return on any line, `file: CRLF line endings are not allowed`, and a missing or unreadable file,
  `file: cannot read`.
- `result_name` is an associative array, reset at the start of each call. Keys absent from the file are absent from
  the result. A repeatable key's values are joined with newlines, in file order (D4). After a failure the result must
  not be used.
- Required keys and value formats are the caller's checks, not the parser's. Since no value is empty, "required"
  means "present".
- Its three namerefs use `_ref` names, and it declares no generic locals (`config`, `result`, `allowed`, ...). Tests
  call it with the names real callers use.

### Categories: `category.sh`

- Both functions read the directory from `MP_CATEGORIES` when called. When it is unset or empty they log
  `MP_CATEGORIES is not set` and return 1; `mp` sets it from 01d on, and the harness sets it for tests.
- `category_ids <result_name>`: the regular files in `MP_CATEGORIES` named `<id>.conf`, where `<id>` matches the ID
  format `^[a-z0-9][a-z0-9-]*$`, sorted in byte order. Symlinks, other names and other suffixes are ignored. It does
  not depend on the caller's glob options: every match is checked to exist (`nullglob` off), and names starting with
  `.` are skipped (`dotglob` on).
- `category_load <id> <result_name>`: parses `categories/<id>.conf` with the keys `NAME`, `DESCRIPTION`, `ICON`, none
  repeatable. It checks first that `<id>` matches the ID format (`invalid category ID: <id>`), so no argument can name
  a path outside the directory. A missing file, or one that is not a regular file or is a symlink, is
  `unknown category: <id>`. `NAME` and `DESCRIPTION` are required: `file: missing required key <KEY>`. Returns 1 on
  any error.

### Locale

Functions that match patterns or depend on sort order (`conf_read`, `category_ids`, `category_load`) declare
`local LC_ALL=C`. `[A-Z]` then means ASCII uppercase in every user locale, and glob results come in byte order without
a `sort` process. The harness pins `LC_ALL=C`, so tests run these functions under a UTF-8 locale to prove the local
setting does the work: `en_US.UTF-8` for sorting when it is installed (it sorts `a1` before `a-b`; `C.UTF-8` sorts in
byte order, so it cannot show a difference), otherwise `C.UTF-8`.

## Tests

| File | Covers |
|---|---|
| `test_conf.sh` | Every line form; blank lines of spaces and tabs; indented comment, indented key and spaces around `=` rejected; quoting rules, including the same quote inside and the other quote allowed; inline comment message; empty value rejected for normal and repeatable keys, unquoted and quoted; unknown key listing the allowed keys; duplicate key naming the first line; repeatable keys and their order; `file:line` reports; all errors listed; CRLF reported once; missing file; empty file; last line without newline; result reset between calls; real caller variable names; `C.UTF-8` locale, restored after the call |
| `test_category.sh` | Discovery rules (symlinks, other names and suffixes, dotfiles with `dotglob`, no match with `nullglob` off); byte-order sorting under `en_US.UTF-8`; required keys; `ICON` optional; unknown category; invalid ID such as `../x`; symlinked file refused; `MP_CATEGORIES` unset |

## Decisions

- **D3:** The parser starts no external process, so reading every module for `mp list` costs no fork per file.
- **D4:** Repeatable keys come back newline-joined. Values cannot contain newlines, so the join is lossless, and
  callers split with `mapfile`.
- **D6:** The parser reports every error in a file before failing, so a module author fixes them in one pass.
- **D47:** No configuration value is ever empty; `KEY=` is an error for every key. An absent key and an empty one can
  then never mean different things, repeatable values stay lossless, and "required" simply means "present".
- **D48:** The format is strict: keys and comments start in the first column, nothing surrounds `=`, and only blank
  lines may hold just whitespace. Every file has one spelling, and a stray space is reported instead of guessed at.

## Design changes

To apply to `docs/v2-design.md` on `main-v2` once this spec is accepted:

- `module.conf` format: keys and comments start in the first column, no whitespace around `=` (D48); a value is never
  empty, and an optional key with nothing to say is left out (D47).

## Open questions

None.
