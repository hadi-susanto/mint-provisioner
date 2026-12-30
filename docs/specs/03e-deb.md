# 03e: Downloads and `STRATEGY=deb`

Status: Implemented. Branch: `v2/03e-deb`. Depends on 03b and 03d.

## Goal

Download and verify release files, and install the first kind of them: `.deb` packages.

## Scope

In scope:

- `lib/fetch/`: `download.sh`; `checksum.sh` (03d): `checksum_verify`; `lib/strategy/deb.sh`.
- `plan.sh`: `plan_build --resolve`; `cmd/install.sh` and `cmd/upgrade.sh`: the lookup before the confirmation.
- `source.sh`: `source_resolve` keeps its result in `SOURCE_RELEASE`; `source_has_files`, `source_download` and
  `source_delete_download`. `apt.sh`: `apt_install_file`.
- `strategy.sh`: `strategy_upgrade` gets the parameters of `strategy_install` (D126); `strategy_check_file` and
  `strategy_records_version`. `package.sh`: `package_upgrade` reads the registry entry itself, and `__package_keep_old`
  becomes `package_keep_old`.
- `hooks.sh`: `MP_VERSION` and `MP_DOWNLOAD_DIR`.
- `docs/hooks.md`: both variables, and a failed `post-install.sh`. `docs/commands.md`: the same failure, the strategies
  that can be installed, and `mp install --force` for `deb` (D127). `docs/schema.md`: the status of `deb`, and that the
  name of its asset ends in `.deb`.
- `tests/mocks/mock`, `tests/lib/harness.sh`, `tests/README.md`: see "Tests".

Out of scope: archives and single binaries (03f, 03g); `strategy_commit` (03f), because `deb` keeps nothing for an undo.

## Design

### Resolving before the confirmation (D101)

- `mp install` passes `--resolve` to `plan_build`, which then calls `source_resolve` (03d) in a second loop, after the
  answers of all modules are known. `ASSET` may hold a placeholder, and the user does not wait for the network between
  two questions. A skipped module and one with a missing answer are not looked up.
- A failed lookup, an `ASSET` without exactly one match, or a module that is not available for this architecture (D125)
  stops the run (D89). Every module is looked up first, so that all problems are reported at once.
- `mp plan` does not pass it and needs no network for it, so it does not report these problems.
- `mp upgrade` resolves only the modules that `source_find_states` found outdated, and shows the version found here. A
  module whose lookup fails has a problem (03b).
- These lookups run one after the other, because they are few.

`source_resolve <id> <config_name>` loses its third parameter (03d). It fills the array `SOURCE_RELEASE` of `source.sh`,
keyed `<id>.<KEY>` with the keys of 03d, such as `lazygit.VERSION`, and replaces the entries of this module only. The
download after the confirmation then takes exactly what was confirmed, without a second lookup. An APT source has no
entries.

It also checks what would otherwise fail after the confirmation:

- `aria2c` is installed (`download_require`; D37, D89). Its package is `aria2`. `package` modules do not need it.
- `strategy_check_file <id> <strategy> <file>`: for `deb`, `FILE` ends in `.deb`, because APT refuses any other name.
  03g can check the archive format here.

`source_has_files <id>` returns 1 for an APT source. `mp upgrade` asks it which placeholders to replace, so that the
command names no source.

### `download.sh`, `checksum.sh`

- `download_file <id> <url> <dir> <name> [--resume]`: `aria2c --no-conf -x 4 -s 4 --allow-overwrite=true
  --auto-file-renaming=false --console-log-level=error --summary-interval=0 --download-result=hide -d <dir> -o <name>
  <url>`, with stdout sent to stderr. Without a terminal on stderr, also `--show-console-readout=false`, which hides the
  progress line. Not `-q`, which hides the reason of a failure too.
- `--no-conf`: the `aria2.conf` of the user could change the folder or run programs. Proxy variables still work.
- `--resume` adds `-c`. Without it, a leftover file and its `.aria2` file are deleted first. `source_download` passes it
  only for a file with a checksum (D129).
- `checksum_verify <file> <sha256>`: `sha256sum`; a mismatch deletes the file and its `.aria2` file, and fails the
  module. The next run then starts from zero.

### Handing the files to a strategy

`source_download <id> <config_name>` downloads and verifies the files in `SOURCE_RELEASE` into
`$(mp_cache_dir)/<id>/<version>/`, under the names in `FILE` and `EXTRA_FILE`. A tag may hold a `/`, which becomes `_`
in the folder name. It adds three keys to the caller's copy of the configuration, so the parameters of
`strategy_install` do not change: `VERSION`, `DOWNLOAD_DIR` and `DOWNLOAD_FILE`. They exist only in memory;
`module.conf` cannot hold them, because the schema refuses them.

Hooks get the first two as `MP_VERSION` and `MP_DOWNLOAD_DIR`. Extra assets are in that folder too. `hook_env` always
sets both, and they are empty when nothing was downloaded, because a hook runs with `set -u`.

Per module, the order is: download and verify, `pre-install.sh`, the strategy, `post-install.sh`, the registry. The
command then calls `source_delete_download <id>`, which deletes `$(mp_cache_dir)/<id>/` with the downloads of older
versions that failed. When that is not possible, it is only a warning. After a failure the download stays, so a retry
can use it (D26).

### Install and upgrade (D126)

Both functions of `strategy.sh` take the same parameters:

```text
strategy_install <id> <config_name> <work_dir> <record_name>
strategy_upgrade <id> <config_name> <work_dir> <record_name>
```

`strategy_upgrade` calls `strategy_install`, except for a strategy whose upgrade is a different action. In this part
that is only `package`; `git` and `script` follow in 04. `deb` has one function, `deb_install`, for both.

`mp upgrade` then runs these steps for an outdated module:

| Step | Source that downloads files | APT source |
|---|---|---|
| Answers | Recorded, else the default; never asked (D33) | Same |
| Placeholders | Replaced in every key | Only in `PURGE_PATH`, so a question that the catalog added does not matter (03b) |
| Before the confirmation | `strategy_check_install`, `source_resolve` | Nothing more |
| After it | `source_download`, `pre-install.sh`, `strategy_upgrade`, `post-install.sh`, the registry, delete the download | `pre-install.sh`, `strategy_upgrade`, `post-install.sh`, the registry |

- `package_upgrade` loads the registry entry itself, as `package_install` does. It still upgrades the recorded packages
  from the repository as installed, and does not update the package lists (D120).
- In an upgrade, `record_name` starts as a copy of the old entry (03b), so `deb_install` always overwrites `VERSION`.

### A failed `post-install.sh` in an upgrade

For `package`, the new version counts as installed, so the next `mp upgrade` does not run the hook again, and the error
names `mp install --force` (03b). For `deb`, the registry still has the old version, so the next `mp upgrade` runs the
hook again, with the download that was kept. The error says that instead, and so does the message after Ctrl-C.

`strategy_records_version <strategy>` tells the two apart: it returns 1 for `package`, whose version comes from `dpkg`.

### Strategy: `deb`

| Action | Behavior |
|---|---|
| Install, upgrade | `apt_install_file`; records `PACKAGE=<DEB_PACKAGE>` and `VERSION`, that of the release |
| Undo | Nothing: the package stays, and the next install adopts it (D22) |
| Detect, remove, remove plan | The functions of `package` (02d, 02h), chosen in `strategy.sh`, with shared packages, `--purge` and D94 |
| Installed version | The recorded release `VERSION`: the version inside the `.deb` may be written differently |

- `apt_install_file <id> <file>` runs `sudo apt-get install -y --allow-downgrades ... <absolute path>`, which also
  resolves dependencies. Without `--allow-downgrades`, `-y` makes APT refuse the older release that D29 offers. It never
  uses `apt-fast`: the file is already there. APT may note that it reads the file as root, because its own user cannot
  open the home folder; that is harmless.
- `deb_install` calls `apt_update_if_needed` first, in an upgrade too: with old lists, APT asks for dependencies that
  the server does not have any more. This cannot change the confirmed version, which comes from the file (D120).
- `deb_check_install`, called by `strategy_check_install`, refuses a `DEB_PACKAGE` that is on hold (D128).
- `dpkg-deb -f <file> Package` must equal `DEB_PACKAGE`, checked before anything is installed. Otherwise detection and
  removal would look for the wrong package.
- An older `DEB_PACKAGE` that is still installed stays in the record, as for `package` (D77), with `package_keep_old`.
- `mp install --force` with the release that is installed already changes no files of the package: APT finds that it is
  the newest version and does nothing (D127). The hooks still run and the registry is written again.
  `docs/commands.md` says so.

## Tests

The new harness helper `mock_download <url> <file>` makes the mock `aria2c` copy a file to `-d`/`-o`. `sha256sum` and
`dpkg-deb` stay real, and the tests build their small packages with `dpkg-deb`.

| File | Covers |
|---|---|
| `test_harness.sh` | New cases: `mock_download` |
| `test_download.sh` | `aria2c` arguments, with and without a terminal; `--resume`; without it, leftovers deleted first; the error of `aria2c` shown |
| `test_checksum.sh` | New cases: `checksum_verify`, a mismatch deletes the file and its `.aria2` file |
| `test_source.sh` | Changed cases: `source_resolve` fills `SOURCE_RELEASE` and keeps the entries of other modules. New cases: missing `aria2c`; a name without `.deb`; `source_has_files`; cache layout; resume only with a checksum; `source_delete_download` with an older version; the three keys, extra files with and without a checksum, a version with `/` |
| `test_plan.sh` | New cases: `--resolve` after the answers of all modules; no lookup for a skipped module or one with a missing answer; several failed lookups all reported; not available for arm64; no lookup without it |
| `test_strategy.sh` | New cases: `strategy_upgrade` calls `package_upgrade` for `package` and `strategy_install` for `deb`; `deb` is supported; `strategy_check_file`; `strategy_records_version` |
| `test_hooks.sh` | New case: both variables are set and empty without a download |
| `test_package.sh` | Changed cases: `package_upgrade` reads the registry entry; an entry that is missing or broken |
| `test_deb.sh` | Install, upgrade with the new `VERSION` recorded, `--force` without `--reinstall`, old package lists updated first, package on hold refused, older release, wrong package name, detect, remove, purge, package shared with another module |
| `test_install.sh`, `test_upgrade.sh` | New cases: order with a download, hook variables, download deleted after success and kept after a failure |
| `test_upgrade.sh` | New cases: the message after a failed `post-install.sh` and after Ctrl-C, and the hook runs again in the next upgrade; placeholders in `ASSET` and `DEB_PACKAGE`; only outdated modules are resolved (03d); no matching asset stops before the confirmation |

## Decisions

- **D26:** Downloads are cached per module and version, deleted after success, kept after failure for resume. A success
  deletes those of every version of the module.
- **D101:** Releases are looked up before the confirmation and downloaded after it. A missing asset then stops the run
  with nothing changed, and the user does not wait for downloads before confirming. The lookups start after the last
  question.
- **D126:** `strategy_install` and `strategy_upgrade` take the same parameters, and an upgrade is an install unless the
  strategy needs another action. `package` does: `package_install` can update the package lists after the confirmation
  (D120), and installs what the catalog names now instead of what is recorded.
- **D127:** `mp install --force` does not pass `--reinstall` to APT, so it does not repair the files of a `.deb` whose
  release is installed already. This may change later; until then it is documented.
- **D128:** A `DEB_PACKAGE` on hold is refused before the confirmation, also when `mp` did not record it. APT would
  refuse it only after the download and `pre-install.sh`. That it may have the right version already does not matter:
  the version in the file is not known before the download.
- **D129:** A download is resumed only when a checksum can prove the result. `aria2c` completes a leftover of another
  file without an error, and nothing else would notice the broken file.

## Design changes

Applied to `docs/v2-design.md`: the step after the registry in "Install flow", and there
the lookup moves before the confirmation (D101). In "Upgrade flow": the lookup before the confirmation, and the download
before `pre-install.sh`.

## Open questions

None.
