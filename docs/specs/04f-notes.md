# 04f: Notes of a Module

Status: Implemented. Branch: `v2/04f-notes`. Depends on 04e.

## Goal

Tell the user what to do after an install, such as the DNS steps of `dnscrypt-proxy` or the login of `onedrive`. 42
modules of v1 show a message, and 33 of them have a text of their own; 05 had no rule for it.

## Scope

In scope:

- `lib/core/notes.sh`: prints `modules/<id>/NOTES.txt`.
- `cmd/install.sh`, `cmd/info.sh`: show it.
- `tests/lib/contract.sh`: the rules for the file.

Out of scope: the texts themselves (05), and the catalog pages that show them too (06).

## Design

`modules/<id>/NOTES.txt` is optional and holds plain text. It replaces the `NOTES.md` that the design planned for the
catalog only.

- `notes_print <id>...` prints a blank line, `Notes for <id>:` and the text, indented by two spaces, for each module
  that has the file. A link is ignored.
- `mp install` calls it after the summary, for the modules that this run installed: also with `--force`, but not for a
  skipped or a failed one. The exit status stays that of the summary.
- `mp info` prints it below the block of the module, installed or not. `--porcelain` has no row for it, because a value
  there is one line.
- `mp upgrade` does not show it: the user has done these steps already.

```text
ID              RESULT  DETAIL
dnscrypt-proxy  OK      2.1.5

Notes for dnscrypt-proxy:
  Point your network connection at the proxy before you use it:
```

The contract tests refuse a `NOTES.txt` that is empty or a link, has a tab or another control character, or a line of
more than 100 characters, and every other `NOTES.*`, which nobody would ever see.

The text is fixed. A module whose message depends on an answer or a path prints that line in its `post-install.sh`, if
it has one anyway.

## Tests

| File | Covers |
|---|---|
| `test_install.sh` | The notes follow the summary; none for a failed or a skipped module; shown again with `--force` |
| `test_info.sh` | At the end of the block, with a blank line and a last line without a newline; not in `--porcelain` |
| `test_contract.sh` | A line of 100 characters that are not all ASCII; a longer one, a tab, an empty file, and a `NOTES.md` |

## Decisions

- **D177:** Notes are one plain text file for the terminal and the catalog. A terminal does not render Markdown, and two
  versions of one text would soon differ; the catalog shows the file in a code block. Printing it from `post-install.sh`
  instead would start `sudo` for modules that do not need it (D102), and download a `.deb` again that APT upgraded
  (D170).

## Design changes

Applied to `docs/v2-design.md`: `NOTES.txt` instead of `NOTES.md` in the generated catalog, and the last step of
`mp install` (D177).

## Open questions

None.
