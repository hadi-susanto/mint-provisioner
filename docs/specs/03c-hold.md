# 03c: `mp hold` and `mp unhold`

Status: Implemented. Branch: `v2/03c-hold`. Depends on 03b.

## Goal

Keep any installed module at its version, whatever its strategy. Packages use APT's own hold, so `apt upgrade` respects
it too; for everything else `mp` records the hold itself.

## Scope

In scope:

- `cmd/hold.sh` for both commands, their router lines and help sections; `docs/commands.md`.
- `strategy.sh`: `strategy_hold`, `strategy_unhold`, `strategy_held`, `strategy_check_held`, `strategy_check_install`,
  `strategy_needs_sudo`; `package.sh`: `package_hold`, `package_unhold`, `package_held`, `package_check_install`;
  `apt.sh`: `apt_hold`, `apt_unhold`.
- The registry key `HOLD`.
- `source.sh`: the state `held` for every source, with one rule for all of them (D123); `mp info`: shows a hold.
- `mp install`, `mp plan` and `mp remove`: refuse to change a module on hold (D119); `mp upgrade`: checks the hold again
  after the confirmation.
- The texts that name `apt-mark` or list the mocks (see "Other files").

Out of scope: choosing a version, or going back to an older one.

## Design

### Commands

`mp hold <id|alias>... [-h]` and `mp unhold <id|alias>... [-h]`

1. Refuse root and resolve the targets with `--recorded`, so a module that left the catalog works too. An unknown module
   is exit 2. A broken `module.conf` is logged but is no problem here: both commands use only the registry entry, and
   `mp hold` also `installed.sh`.
2. Check every target. One problem stops the run with exit 1, and nothing is changed (D89):

   | Problem | `mp hold` | `mp unhold` |
   |---|---|---|
   | Not recorded | Yes, with the text of `source_explain_missing` (03a) | The same |
   | Registry entry broken | Yes | Yes |
   | Recorded, but not installed any more | Yes, with the same text | No (D124) |

3. Leave out the modules that are already in the wanted state (`strategy_held`), with a message. When none is left, exit
   0.
4. Take the lock, and start sudo only when the recorded strategy of a target needs it. `strategy_needs_sudo <strategy>`
   returns 1 when it does not. These commands run no other hook than `installed.sh`, so nothing else matters here;
   `mp install`, `mp upgrade` and `mp remove` start sudo in every run until 03f (D102).
5. For each module: read its registry entry again, because another `mp` can have changed it before the lock was taken,
   then change it. A module whose entry is gone fails. Print the summary. A module that fails does not stop the others;
   exit 1 when one failed.

There is no confirmation: the command says exactly what it does, and the other one takes it back. So there is no `-y`
and no `--non-interactive` either; only sudo may ask for the password.

Both commands share `cmd/hold.sh`, which gets the action as its first argument from the router. They differ only in that
word and in the last row of the table.

### Where a hold is kept

| Recorded strategy | Hold | sudo |
|---|---|---|
| `package`, `deb` | `sudo apt-mark hold <package>...` for every recorded package that is installed | Yes |
| `archive`, `binary`, `pipx`, `git`, `script` | `HOLD=1` in the registry entry | No |

- For packages, the registry gets no copy: APT is the only place that knows, so a hold set or ended with `apt-mark` is
  the same as one of `mp` (D118).
- `HOLD` is absent without a hold; `1` is its only valid value. `registry_load` and `registry_write` refuse any other.
  The entry is written with `registry_write`, together with its unchanged answers, so a module with recorded answers
  needs `jq`.
- `HOLD` is the branch for every strategy that does not use APT, also for one that `strategy_check` still refuses.

### When a module is on hold

`strategy_held <registry_name>` returns 1 when the module is not on hold. It is on hold when its entry has `HOLD=1`
or, for packages, when **any** recorded package is on hold (D123). Every command uses this one rule.

- `mp hold` leaves a module alone when only some of its packages are on hold: it is on hold already. `apt upgrade` can
  still upgrade the other packages; `mp unhold` and then `mp hold` puts all of them on hold.
- `mp unhold` ends the hold of every recorded package that has one.
- A package that two modules recorded is on hold for both, and `mp unhold` of one ends it for both. Nothing handles this
  specially, because few modules share packages.

### What a hold does

| Command | A module on hold |
|---|---|
| `mp outdated` | `held` when there is a newer version, which is still looked up and shown; else `up-to-date` |
| `mp upgrade` | Skipped, with the message of `source_find_states` (03b) |
| `mp install` | Skipped as already installed, which changes nothing; when it would not be skipped, a problem (D119) |
| `mp plan` | As `mp install` |
| `mp remove` | A problem (D119) |
| `mp info` | `Installed: yes (3.3.0, on hold, 2026-12-22)`; the row `HELD` in `--porcelain` |

- Every hint names `mp unhold <id>`, also the message of `source_find_states`, which named `apt-mark` (03a).
- `source_find_states` first compares the versions as before, without looking at holds. A module that is `outdated` then
  becomes `held` when `strategy_held` says so. The versions shown are those of the first outdated package, also when
  another one is on hold. The check runs before `dpkg_forget`, so it needs no further `dpkg-query` call.
- `mp info` shows a hold also without a newer version, which `mp outdated` does not. "on hold" comes after the recorded
  and latest versions and before the day. The row `HELD` (`1` or `0`) comes after `LATEST_VERSION`, because rows are
  only appended (D9). Like `INSTALLED_AT`, both exist only for a module that is recorded and installed.

### Refusing `mp install` and `mp remove`

Until this part, `mp install` and `mp remove` of a package on hold fail only after the confirmation: "Held packages were
changed and -y was used without --allow-change-held-packages". Both now find it before the confirmation, as a problem
that stops the run (D89), and the rule for recorded modules is the same for every strategy:

| Checked | When | Function | Hint |
|---|---|---|---|
| The recorded module | `mp remove`; `mp install` of every recorded module that it does not skip | `strategy_check_held` | `mp unhold <id>` |
| The packages that `mp install` would install | Every module that it does not skip, once all its answers are known | `strategy_check_install` | `sudo apt-mark unhold <package>`, because `mp unhold` needs a recorded module |

- The first row does not depend on `--force`. A recorded module that is not detected any more, for example because its
  folder was deleted, is installed without `--force`, and the new registry entry would not have its `HOLD`. As with a
  changed strategy (D98), `plan_build` checks every recorded module that it does not skip.
- The second row covers a package that the user froze without `mp`, and one that a changed answer of a recorded module
  adds. It is a problem only when APT would change the package: it is not installed, or `apt_candidates` has a newer
  version. A package on hold at the newest version is adopted as before (D22). `apt-cache` runs only when a package is
  on hold.
- The second row uses the package lists on disk. When a repository that the module adds, or an update of old lists,
  brings a newer version, APT still refuses it after the confirmation, and the module fails.
- The checks are in `plan_build` and `strategy_remove_plan`, so `mp plan` reports them too.

`mp install`, `mp upgrade` and `mp remove` call `strategy_check_held` again for each recorded module after they took the
lock, before its first hook. A hold that was set while the confirmation waited makes the module fail with the same hint.
APT would refuse a package anyway, but nothing else respects `HOLD`.

### Other files

- `CLAUDE.md`: `mp hold` and `mp unhold` also accept a recorded ID that left the catalog, of any strategy; `apt-mark` in
  the list of mocks.
- `docs/hooks.md`: a hook cannot run the two commands either, because `mp` holds the lock.
- `tests/lib/harness.sh`: the mock `apt-mark`; `mock_hold` and `mock_hold_at_sudo`, which put a package on hold for the
  tests of several commands.
- `cmd/help.sh` and `docs/commands.md`: the state `held` is not only for packages, and its command is `mp unhold`.

## Tests

New mock: `apt-mark`. The `sudo` mock already runs other mocks. `mp plan` and `mp install` now ask `dpkg-query` about
the packages of a module that is not installed, so more tests need a reply for it.

| File | Covers |
|---|---|
| `test_hold.sh` | Both commands for a package and for a module with `HOLD`; several packages, all put on hold; one of them on hold already, which changes nothing, and `mp unhold` ends only that one; already in the wanted state; not recorded, found by `installed.sh` only, unknown, left the catalog, broken `module.conf`, broken registry entry; not installed any more: refused by `mp hold`, accepted by `mp unhold`; one problem changes nothing; one failure among several; entry gone after the lock; sudo not started for `HOLD`; root refused; answers unchanged |
| `test_strategy.sh`, `test_package.sh`, `test_apt.sh` | New cases: hold, unhold and held of each kind; the check of a recorded module, also with `HOLD`; the check of packages to install: on hold with and without a newer version, on hold and not installed, no `apt-cache` call without a hold; which strategies need sudo; a failing `apt-mark` |
| `test_registry.sh` | New cases: `HOLD` written and read, any other value refused by both |
| `test_source.sh` | `test_package_on_hold` changes: `held` with the versions of the first outdated package, also when the package on hold has no newer version; the hint; still one `dpkg-query` call |
| `test_outdated.sh`, `test_upgrade.sh` | Changed: the hint names `mp unhold`. New case: a hold set during the confirmation of `mp upgrade` |
| `test_info.sh` | New cases: on hold, as text and `--porcelain`, for a package and with `HOLD`; no `HELD` row for a module that is not installed or not recorded |
| `test_install.sh`, `test_plan.sh`, `test_remove.sh` | New cases: refused before the confirmation, nothing changed; a package on hold of a module that is not recorded, with and without a newer version; an installed module is still skipped without `--force`; a hold set during the confirmation |
| `test_router.sh` | Both commands in the overview; `hold` is not the example of an unknown command any more |

A fixture module with an `installed.sh` stands for a strategy with `HOLD` in `test_hold.sh` and `test_info.sh`. The
other commands refuse such a strategy or its source until they exist, so these cases come later: `HOLD` with and without
a newer version in `test_source.sh` with 03d; `HOLD` in `mp install`, `mp upgrade` and `mp remove`, also for a module
that is not detected any more, with 03f.

## Decisions

- **D118:** Packages use APT's hold, everything else `HOLD=1` in the registry. A second record for packages could differ
  from APT's, and `apt upgrade` would ignore it.
- **D119:** `mp install` and `mp remove` refuse to change a module on hold, with or without `--force`, instead of ending
  the hold or passing `--allow-change-held-packages`. The user froze it on purpose, and one more command makes the
  change of mind explicit. An installed module that `mp install` only skips is not refused, because nothing changes.
- **D123:** A module is on hold when any of its recorded packages is, also when only another one has a newer version.
  This widens D116, which looked only at packages with a newer version. APT would upgrade the other packages then, but
  the user froze a part of the module, and one rule for every command is easier to explain. It is rare: `mp hold` puts
  all packages on hold.
- **D124:** `mp unhold` needs only the registry entry, not an installed module. `mp remove` and `mp install` refuse a
  module on hold, so one whose files are gone could otherwise never be removed or installed again.

## Design changes

Applied to `docs/v2-design.md`: both commands in the list of commands; `held` there with D123; `HOLD` in the list of
registry keys; the check in "Install flow" and "Remove flow" (D119), and the one after the lock also in "Upgrade flow";
`apt-mark` in the list of mocks.

## Open questions

None.
