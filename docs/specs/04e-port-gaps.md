# 04e: Library Changes for the Port

Status: Implemented. Branch: `v2/04e-port-gaps`. Depends on 04d.

## Goal

Close the gaps that a comparison of v1's modules with the sources and strategies of v2 found, so that every batch of 05
adds only modules.

## Scope

In scope:

- `lib/pkg/extract.sh`: unpacking an archive, moved out of `archive.sh`.
- `lib/strategy/deb.sh`: a `.zip` that holds a `.deb`; `deb_has_version`.
- `lib/core/system.sh`, `lib/core/answers.sh`, `lib/core/questions.sh`, `lib/core/module.sh`,
  `lib/jq/questions-check.jq`, `lib/dispatch/plan.sh`: the placeholders `{UBUNTU_CODENAME}` and `{UBUNTU_VERSION}`.
- `lib/dispatch/strategy.sh`, `lib/dispatch/source.sh`, `cmd/upgrade.sh`: a `deb` module that APT upgraded without `mp`.

Out of scope: a `multi` answer as a placeholder (the splits of 05 need none); the modules (05).

## Design

### A `.deb` inside a `.zip`

`flameshot` publishes its packages only as `.zip` files, each with one `.deb` and its checksum file.

- `extract_require <id> <name>` checks that `unzip` is installed when the name ends in `.zip`. This is
  `archive_check_file` of today.
- `extract_archive <id> <file> <folder>` unpacks a file into a new folder. This is `__archive_extract` of today, with
  the same rules: `unzip` for `.zip`, `tar` for the rest, and an empty result is an error.
- `archive.sh` uses both: `archive_check_file` only calls `extract_require`. Its behavior does not change.
- `deb_check_file` accepts a name that ends in `.deb` or `.zip`, and calls `extract_require`. So a missing `unzip` is
  found before the confirmation.
- `deb_install` unpacks a `.zip` into the work folder of the module and looks for files that end in `.deb`, also in
  subfolders. A link is not one. There has to be exactly one: none or several are an error that names them. From there
  the steps are those of today, with that file: its package must be `DEB_PACKAGE`, and APT installs it.
- The checksum is that of the `.zip`, verified before it is unpacked.

`module.conf` has no new key: the name of the asset tells which case it is.

### Placeholders for the Ubuntu release

| Placeholder | Example | Value |
|---|---|---|
| `{UBUNTU_CODENAME}` | `noble` | `ubuntu_codename` (02f) |
| `{UBUNTU_VERSION}` | `24.04` | `ubuntu_version <result_name>`, new in `system.sh` |

- Both are those of the Ubuntu release, also on Linux Mint. `ubuntu_version` reads `DISTRIB_RELEASE` in
  `/etc/upstream-release/lsb-release`, which Mint has. Without it, it takes `VERSION_ID` in `/etc/os-release`, but only
  with `ID=ubuntu`, because Mint has its own version there. It reads both files as data.
- They are allowed in `REPO_URL`, `REPO_KEY_URL`, `REPO_SUITE`, `ASSET`, `ASSET_ARM64`, `SHA256_ASSET`,
  `SHA256_ASSET_ARM64` and `ASSET_EXTRA`. In any other key they are an error of the contract tests.
- `answers_substitute` replaces them before the answers, so an answer that contains such text stays as it is. The
  release is looked up only when a value that is replaced has one of them: with `--only PURGE_PATH`, as in `mp remove`
  and for a `package` module in `mp upgrade`, it never is. When it cannot be found, the module fails; its line is not
  left out, as it is for a question without an answer.
- `plan_build` calls `answers_substitute` also for a module without questions, as most of those with one of the
  placeholders are. So an unknown release stops `mp install` before the confirmation (D89).
- `module_load` checks `REPO_COMPONENT` also when `REPO_SUITE` has one of the two: neither value contains a `/`, so the
  text around them tells whether the repository is flat.
- A question cannot have one of the two names, as with `VERSION`.
- The latest version is still looked up without them, so `mp outdated` does not need the Ubuntu release.

```ini
REPO_SUITE="{UBUNTU_CODENAME}"
REPO_URL="https://download.opensuse.org/repositories/home:/jstaf/xUbuntu_{UBUNTU_VERSION}/"
ASSET="lapce.ubuntu.{UBUNTU_CODENAME}.amd64.deb"
```

After an upgrade to another Ubuntu release, the source file of a `package` module still names the old one, as that of a
PPA does today. `mp install --force` writes it again. A `deb` module takes the file for the new release with its next
upgrade.

### A `.deb` that APT upgraded

Some packages bring their own APT source, such as `foldersync`. When APT or the Update Manager upgrades one, the record
of `mp` keeps the old version. Today `mp outdated` then shows the module as outdated, and `mp upgrade` downloads the
file again, 110 MB for `foldersync`, although nothing changes.

- `deb_has_version <registry_name> <version>` checks whether the installed package has the version of a release. It
  compares the version of dpkg without its epoch, and also without its Debian revision: for the release `2.0`, each of
  `2.0`, `2.0-1` and `1:2.0-1~ubuntu` matches. It asks for the first recorded package only, because others are left from
  an earlier `DEB_PACKAGE` (D77).
- `strategy_has_version <id> <registry_name> <version>` is true when the record has the version and, for a `deb` module
  without a `post-install.sh`, when `deb_has_version` is. With that hook, the record decides, as today: when the hook
  fails in an upgrade, dpkg has the new version and the record the old one, and the next `mp upgrade` must run the hook
  again. It also has to run when APT upgraded the package.
- `__source_compare_network`, which `source_find_states` calls, uses it instead of comparing with the recorded version.
  A match makes the module `up-to-date`, with the latest version as the installed one. dpkg is not asked again:
  `source_find_states` has loaded the versions by then.
- Any other version of dpkg changes nothing: the recorded version decides, as today. The versions of many packages do
  not follow the tags of their project, so a difference does not mean that the module is outdated.
- `source_find_states` also fills `SOURCE_RECORDED`, the version that was recorded at the lookup.
- `__correct_versions` in `cmd/upgrade.sh` (D122) writes `SOURCE_INSTALLED` into the record. It no longer calls
  `strategy_version`, which knows only the recorded version of a `deb`. An entry whose version is not `SOURCE_RECORDED`
  any more stays as it is: another run changed it, such as while the confirmation waited.
- `mp info` shows the recorded version, as for every `deb`. It is old until the next `mp upgrade` corrects it.

Such a module keeps `STRATEGY=deb`. Changing it to `package` after the first install is not possible (D98), and with
`SOURCE=apt` from the start, the source file of the package would name another key than that of `mp`, so APT would
refuse every source (D84).

## Tests

| File | Covers |
|---|---|
| `test_extract.sh` | The cases of `test_archive.sh` for unpacking move here: `.zip` and `tar`, no `unzip`, a broken and an empty archive, a folder without write permission. `test_archive.sh` keeps a broken archive, which must not change the old version |
| `test_deb.sh` | A `.zip` with one `.deb`, also in a subfolder; none, two, and a link; another package than `DEB_PACKAGE`; no `unzip`, before the confirmation; `deb_has_version` for the forms above, other versions and a package that is not installed |
| `test_system.sh` | `ubuntu_version` on Mint and on Ubuntu; neither file; Mint without the upstream file; a value that is not valid |
| `test_questions.sh`, `test_answers.sh`, `test_contract.sh` | Both placeholders in every allowed key and refused in another; the reserved names; beside an answer in the same value; an answer with such text; a release that cannot be found, which `--only` does not look up |
| `test_module.sh`, `test_plan.sh` | A suite with the codename and without a component; an unknown release stops a module without questions before the confirmation |
| `test_source.sh` | A `deb` whose record is old: up to date with a match, outdated without one or with a `post-install.sh`; dpkg is asked once for all modules |
| `test_install.sh`, `test_upgrade.sh` | A `.zip` with a `.deb` and the Ubuntu release in its name, from start to end; an old record is corrected without a download or `apt-get`; an entry that another run changed stays; a hook that failed runs again although dpkg has the new version |

## Decisions

- **D168:** `deb` takes a `.zip` that holds exactly one `.deb`. The alternative, a hook that unpacks it, would need a
  strategy that installs nothing by itself. `tar` archives are refused until a module needs them.
- **D169:** `{UBUNTU_CODENAME}` and `{UBUNTU_VERSION}` are reserved placeholders, in the keys for repositories and
  assets only. They are not answers: nobody has to confirm them, and they are not recorded, so they are right after an
  upgrade of the distribution.
- **D170:** A `deb` module without a `post-install.sh` is up to date when dpkg has the version of the latest release,
  whatever the record says. Only a match counts, because a version of dpkg that differs from the tag proves nothing. The
  hook makes the difference because nothing tells whether it has run for the new version.

## Design changes

Applied to `docs/v2-design.md`: the two placeholders (D169), and `.zip` for `deb` (D168).

With the implementation: `docs/schema.md` (`deb`, placeholders), `docs/questions.md` (reserved names),
`docs/commands.md` (a `.deb` that APT upgraded), and `lib/README.md` and `CLAUDE.md` for `extract.sh`.

## Open questions

None.
