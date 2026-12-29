# 03b: `mp upgrade`

Status: Implemented. Branch: `v2/03b-upgrade`. Depends on 03a.

## Goal

Upgrade outdated modules with their recorded answers, first for the `package` strategy.

## Scope

In scope:

- `cmd/upgrade.sh`, its router line and help section; `docs/commands.md`; upgrades in `docs/hooks.md`.
- `strategy.sh`: `strategy_upgrade`; `package.sh`: `package_upgrade`, and `package_version` for a missing first package;
  `apt.sh`: `apt_upgrade`.
- `source.sh`: `source_needs_refresh`, `source_refresh` (D120).
- `answers.sh`: `answers_resolve --strict` (D121).
- `plan.sh`: refuse a changed strategy (D98).

Out of scope: upgrades of downloaded files (03e to 03g); sudo only when needed (03f). Every strategy of this part needs
sudo, so nothing could test a run without it.

## Design

### `mp upgrade`

`mp upgrade [<id|alias>...] [-y] [--non-interactive] [-h]`

1. Refuse root and resolve the targets; without arguments, every recorded module (`resolve_recorded`, 03a). An unknown
   module is exit 2.
2. When the package lists are old, update them (see "Old package lists").
3. Check all targets with one `source_find_states` (03a), then load the questions and resolve the answers of the
   outdated modules (see "Answers").
4. When a target has a problem: with named targets, stop with exit 1 and change nothing, as `mp install` does (D89).
   Without arguments, report it as `FAILED` and go on with the others (D99). Problems are:
   - the state `error`;
   - the state `missing` of a named module, with the text of `source_explain_missing` (03a);
   - an answer that is missing or not valid any more.
5. When nothing is outdated, say so and exit 0, also without `-y`; exit 1 when a module failed in step 4. Recorded
   versions are corrected first (see "Recorded version").
6. Print the installed and latest version of each outdated module, and confirm with `[y/N]`; `-y` skips the question.
   Without a terminal, or with `--non-interactive`, a missing `-y` is exit 2. Answering no, or cancelling, is exit 1.
   When stdout is not a terminal, the list is also shown on `/dev/tty` (D81).
7. Take the lock, then start sudo, unless step 2 did. `--non-interactive` gives the same warning as in `mp install`
   (D82), before the first sudo.
8. For each module: read its registry entry again, `pre-install.sh` with `MP_ACTION=upgrade`, `strategy_upgrade`,
   `post-install.sh`, then write the registry.
9. Correct the recorded versions, print the summary, and exit 1 when a module failed.

| State | Without arguments | Named | In the summary |
|---|---|---|---|
| `outdated` | Upgraded | Upgraded | `OK` or `FAILED` |
| `up-to-date` | Nothing to do | Nothing to do | No |
| `held` | Skipped; `source_find_states` has logged how to end the hold (D116) | The same | `SKIPPED  on hold` |
| `missing` | Skipped with a warning, with the text of `source_explain_missing` | A problem | No |
| `error` | Goes on with the others | A problem | `FAILED` |

A module that left the catalog is skipped with a warning.

### Old package lists

`source_find_states` compares with the package lists on disk. With old lists, `mp upgrade` would find nothing, or show
one version in the confirmation and install another. So it updates them before the lookup, but only when they are more
than 7 days old and a target has an APT source (D120):

- `source_needs_refresh <ids_name>` returns 1 when no recorded target has an APT source, or the lists are not old
  (`apt_lists_old`, 03a). The command names no source itself.
- When it returns 0: take the lock, start sudo, and call `source_refresh`, which runs `apt_update_if_needed`. The
  lock and the password then come before the confirmation. Otherwise the confirmation comes first.
- A failed update is a warning, as in `mp install`: the lookup uses the lists that APT has, and warns that they are old.
- Without `-y` and with nobody to ask, the lists are not updated, because the run cannot upgrade anything. The lookup
  warns that they are old.

`mp outdated` stays as it is: it never uses sudo, and only warns.

### Registry

- The entry is read again after the lock is taken, because another `mp` can change it while the confirmation waits. A
  module whose entry is gone is `SKIPPED  not installed any more`, and is not recorded again. When the strategy differs
  now, the module fails with the hint of D98.
- The new entry starts as a copy of the old one. `VERSION`, `INSTALLED_AT` and `PURGE_PATH` are written again, and so is
  what the strategy recorded; everything else is kept.
- `PURGE_PATH` comes from the current `module.conf` (D65), with `answers_substitute --only PURGE_PATH`. The other keys
  are not used, so a placeholder without an answer in one of them does not matter.
- `registry_write` deletes the answers of a module when it is given none, so the upgrade always passes those of
  `answers_record`: the answers that the hooks ran with.

### Recorded version

- `package_version` returns the version of the first recorded package that is installed, not of the first one, as
  `source_find_states` does (03a). They differ only for a module with an `installed.sh`. `VERSION` is what it returns
  after the upgrade.
- After an `apt upgrade` outside `mp`, the recorded `VERSION` is old and `mp info` warns until the next install. The
  same happens when an upgrade ended before it was recorded. `mp upgrade` corrects it for every `package` target that is
  `up-to-date` (D122): under the lock, with the unchanged answers, without sudo, hooks or a question. `INSTALLED_AT`
  stays. When there is nothing to correct and nothing to upgrade, no lock is taken.
- A failure to write it is a warning and does not fail the run.

### Failures

A module that fails keeps its registry entry, `strategy_undo` puts back what can be put back, and the others continue
(D24). The `EXIT` and `INT` traps are those of `mp install` (02g).

When `post-install.sh` fails, APT has installed the new version already. The next `mp upgrade` finds the module
`up-to-date` and does not run the hook again, so the error names `mp install --force <id>`, which does. A failure in an
earlier step leaves the module outdated, and the next `mp upgrade` tries again.

After Ctrl-C from the start of the package upgrade to the end of `post-install.sh`, a module with that hook gets the
same hint. It says "if the new version is installed already", because Ctrl-C can arrive just when APT is done.

### Answers

Answers come from the registry, else the question's default; `mp upgrade` never asks (D33). They are resolved before the
confirmation and only for outdated modules, so a question that the catalog added does not matter for a module without a
newer version.

- `answers_resolve <id> --strict` returns 1 with an error when a recorded answer is not valid any more, instead of
  using the default with a warning. The hooks would otherwise get another answer than the one that the recorded packages
  were installed with (D121). As before, `choices.sh` does not run for recorded answers (D66). `--strict` and `--ask`
  exclude each other.
- A required question without a recorded answer or a default, such as one that the catalog added after the install, is a
  problem of that module too.
- Both name `mp install --force <id>`, which asks again.
- Secrets are never recorded. `answers_resolve` lists a required one in `ANSWERS_MISSING`; the command ignores it there,
  and `ANSWER_<NAME>` is empty (D100). A hook that needs a secret must check `MP_ACTION`; `docs/hooks.md` says so.

### Changed strategy

When the catalog moved a module to another strategy, such as `archive` to `deb`, installing over it would replace the
record of the old files, and `mp` could never remove them. `strategy_check_change` (03a) refuses it with the hint to run
`mp remove <id>` and then `mp install <id>` (D98). `mp remove` uses the recorded strategy, so it works.

- `mp upgrade`: 03a gives such a module the state `error`.
- `mp install` and `mp plan`: `plan_build` checks every recorded module that it does not skip. That is `--force`, but
  also a plain install of a module that is recorded and not detected any more, for example because its link was deleted.

A changed `SOURCE` with the same strategy is allowed; for `package`, 02g already keeps the old source file in the
record.

### Strategy: `package_upgrade <id> <registry_name> <work_dir> <record_name>`

`sudo apt-get install -y --only-upgrade <package>...` with the recorded packages that are installed, and with the same
lock timeout, terminal, failure hint and use of `apt-fast` as `apt_install` (02f, 02g, D82, D88). Then `VERSION` is
recorded again.

- It does not update the package lists. Step 2 has done so when they were old, and another update after the confirmation
  could install a version that was not shown.
- It uses the recorded packages and the repository as installed: a new `PACKAGE` or `REPO_URL` in the catalog needs
  `mp install --force`.

### `docs/hooks.md`

- `pre-install.sh` and `post-install.sh` run in an upgrade too, with `MP_ACTION=upgrade`; secrets are empty then.
- They do not run when APT or the Update Manager upgrades a package without `mp`.
- A hook cannot run `mp upgrade`, as it cannot run `mp install`, because `mp` holds the lock.

## Tests

| File | Covers |
|---|---|
| `test_upgrade.sh` | Full flow and order; one lookup for all targets; `missing` and `held`, named and not; a named module that `mp` did not install; confirmation, `-y`, `--non-interactive`, no terminal, list on the terminal when stdout is a file; nothing outdated; a problem with named targets and without arguments; one failure among several; left the catalog; Ctrl-C |
| | Old lists: updated before the lookup and the confirmation, and only once; not updated when they are fresh, without an APT target, or with nobody to ask; a failed update |
| | Answers: no prompts; question added after the install, with and without a default, for an outdated and an up-to-date module; recorded answer not valid any more; secret empty; answers still recorded afterwards |
| | Registry: current `PURGE_PATH`; other keys kept; entry deleted or changed during the confirmation; `VERSION` corrected for an up-to-date module, with and without another module to upgrade, answers unchanged; `mp install --force` named when `post-install.sh` fails |
| `test_strategy.sh` | New cases: upgrade |
| `test_package.sh` | New cases: upgrade of every recorded package that is installed, version recorded again, first package not installed, failure |
| `test_apt.sh` | New cases: `--only-upgrade`, with and without `apt-fast` |
| `test_source.sh` | New cases: old lists with and without an APT target |
| `test_answers.sh` | New cases: `--strict` with a valid and an invalid recorded answer, and with `--ask` |
| `test_plan.sh`, `test_install.sh`, `test_remove.sh` | New cases: changed strategy refused with `--force` and for a recorded module that is not detected, not for a skipped one, and still removable |

## Decisions

- **D33:** Upgrades reuse recorded answers and never prompt.
- **D99:** `mp upgrade` with named targets stops when one has a problem, like the other commands. Without arguments it
  covers everything installed, so one broken module or one server without an answer must not block the rest.
- **D100:** A missing secret does not stop an upgrade. It was used to set the software up, and recording it is not an
  option.
- **D120:** `mp upgrade` updates package lists that are more than 7 days old before it looks up versions, although the
  lock and the password then come before the confirmation. The confirmation has to show the versions that will be
  installed. Lists that are not old are used as they are, so most runs still ask first.
- **D121:** A recorded answer that is not valid any more stops the upgrade of its module. `mp install` can use the
  default because it shows the plan with the answers, or asks; an upgrade does neither.
- **D122:** `mp upgrade` corrects the recorded version of a package that was upgraded without `mp`. It only records what
  is installed, so it asks nothing.

## Design changes

Applied to `docs/v2-design.md`: an "Upgrade flow" (D99, D100, D120, D121, D122) instead of the sentence about
`mp upgrade` in "Install flow"; the check for a changed strategy in "Install flow" (D98).

## Open questions

None.
