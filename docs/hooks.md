# Hooks

A hook is a script that a module ships next to its `module.conf`, for what a strategy cannot do. Most modules need none.

| Hook | Runs | Purpose |
|---|---|---|
| `installed.sh` | Whenever `mp` checks whether the module is installed | Exit 0 when it is installed, 1 when it is not; replaces the default check. Gets no answers (D74) |
| `resolve.sh` | For `SOURCE=external` without `RESOLVER`, whenever `mp` looks for the latest version | Print the version, URL and checksum of the latest release; see [below](#resolvesh). Gets no answers |
| `choices.sh` | To list the choices of a question | See [`questions.md`](questions.md#choicessh) |
| `pre-install.sh` | In `mp install`, before the PPA or repository is added; in `mp upgrade`, before the packages are upgraded; in both, after the files are downloaded | Prepare the system, such as answering a `debconf` question in advance |
| `post-install.sh` | In `mp install` and `mp upgrade`, after the packages or files are installed or upgraded | Extra steps |
| `pre-remove.sh` | In `mp remove`, before anything is removed | Prepare the removal, such as stopping a service |
| `post-remove.sh` | In `mp remove`, after the packages, the repository and the purge paths are gone | Undo what `post-install.sh` did; with `--purge`, delete system data |

```bash
#!/usr/bin/env bash
set -euo pipefail

sudo usermod -aG docker "$USER"
```

## Rules

- A hook is its own Bash process and starts with `set -euo pipefail`. It cannot change `mp` or another hook.
- It never prompts: its stdin is empty. Ask with [`questions.json`](questions.md) instead.
- It runs as the user. `sudo` in the install and remove hooks does not ask for the password: a module with such a hook
  makes `mp` start `sudo` before the first change (D102). `installed.sh`, `choices.sh` and `resolve.sh` never use it.
- An exit status other than 0 fails the module. After a failed install hook its repository, or its old files, links
  and menu entry, are put back, the new files that it [recorded](#files-outside-the-install-folder) are deleted, and it
  is not recorded; after a failed remove hook it stays recorded. The other modules
  continue.
- It cannot run `mp install`, `mp upgrade`, `mp remove`, `mp hold` or `mp unhold`, because its own run holds the lock
  (D14).
- A program that it leaves running must close its output and descriptor 3, or `mp` waits for it:
  `my-daemon </dev/null >/dev/null 2>&1 3>&- &`.

## `resolve.sh`

Finds the latest release of a vendor that no `SOURCE` and no `RESOLVER` covers (see [`schema.md`](schema.md#external)).

```bash
#!/usr/bin/env bash
set -euo pipefail

source "$MP_LIB/fetch/http.sh"

main() {
    local version
    local checksum
    local url

    http_get https://dl.k8s.io/release/stable.txt version || return 1
    url="https://dl.k8s.io/release/$version/bin/linux/$MP_ARCH/kubectl"
    http_get "$url.sha256" checksum || return 1
    printf 'VERSION=%s\nURL=%s\nSHA256=%s\n' "${version#v}" "$url" "$checksum"
}

main "$@"
```

| Key | Required | Meaning |
|---|---|---|
| `VERSION` | yes | Letters, digits, `.`, `_`, `+`, `~` and `-`, starting with a letter or digit |
| `URL` | yes | `https://` address of the file, whose last part becomes the file name. It must name the file of exactly this version, not a "latest" address: that file could change before the download |
| `SHA256` or `SHA512` | | The checksum. Without one, `mp` warns and does not verify the file |

- Stdout holds only these lines, in the format of `module.conf`. Messages go to stderr.
- **It only reads.** It runs in `mp outdated`, `mp upgrade` and `mp info`, and in `mp install` before the confirmation, so
  it writes nothing outside `MP_WORK_DIR`.
- When there is no file for `MP_ARCH`, it says so on stderr and fails.
- It is stopped after 60 seconds.
- The contract tests run it with the replies in `tests/fixtures/resolve/<id>.conf`.

## Install hooks in an upgrade

`mp upgrade` runs `pre-install.sh` and `post-install.sh` again, with `MP_ACTION=upgrade`.

- **Accept that the work is already done.** They also run again in a reinstall.
- **Secrets are empty** (D100): `mp` never records them and an upgrade never asks. A hook that needs one checks
  `MP_ACTION`. The other answers are those of the last install, or the default of a question that was added since.
- When `post-install.sh` fails in an upgrade, the error says how to run it again. For `STRATEGY=package`, only
  `mp install --force` does, because the new version counts as installed by then. For any other strategy, the next
  `mp upgrade` does.
- They do not run when APT or the Update Manager upgrades a package without `mp`.
- `post-install.sh` of a module with an install folder may change the files in `MP_INSTALL_DIR/<id>`, and append to the
  menu entry `mp-<id>.desktop` what `module.conf` has no key for, such as `MimeType`. Every upgrade writes both again before
  the hook runs. The folder of the entry is `mp_applications_dir` in `lib/core/paths.sh`.

```bash
if [[ "$MP_ACTION" == "install" ]]; then
    set_root_password "$ANSWER_ROOT_PASSWORD"
fi
```

## Commands and menu entry

A hook does not create links or menu entries. It creates the file, such as a wrapper, in `MP_INSTALL_DIR/<id>`, and
`BIN` or `DESKTOP_EXEC` in `module.conf` names it (see [`schema.md`](schema.md#commands-and-menu-entry)). `mp` creates
the link before `post-install.sh`, and checks afterwards that the file exists. A hook that needs the program calls it
by its path in the install folder.

## Files outside the install folder

A hook that creates a file anywhere else calls `mp_record_file <path>` first. Then `mp` deletes the file when the module
fails, also after Ctrl-C, and in `mp remove`. It works in `pre-install.sh` and `post-install.sh`, for every strategy.

```bash
#!/usr/bin/env bash
# pre-install.sh
set -euo pipefail

source "$MP_LIB/core/hook-api.sh"

# The user's own file stays, and the installation goes on.
if mp_record_file /etc/default/google-chrome; then
    printf 'repo_add_once="false"\n' | sudo tee "$MP_SYSTEM_ROOT/etc/default/google-chrome" >/dev/null
fi
```

| Status | Meaning |
|---|---|
| 0 | Nothing is there, or the file of this module from an earlier time: write it |
| 1 | Something is there that `mp` did not create for this module. `mp` warns, and the hook must not change it (D150). For a file that the module needs, call the function without `if`: the hook then ends, and the module fails |
| 2 | The call is not valid, such as a relative path, a folder, or a call in another hook |

- Give a system path without `MP_SYSTEM_ROOT`, and write to the path with it. A path in the home folder has none.
- Write the file again every time, so that an upgrade brings corrections. Changes of the user in it are lost.
- After a failed upgrade, a file that existed before keeps what the hook wrote.
- A plain `mp remove` deletes the file. Do not record data or settings that the user wants to keep.

## Remove hooks

- **Accept that the work is already done** (D95). When a removal fails, the user runs it again, and both hooks start
  again, also when the packages are gone by then. `systemctl stop` of a service that does not exist fails, for example.
- **Delete data only when `MP_PURGE` is `1`** (D92). Otherwise keep it, and say where it is.
- `PURGE_PATH` is for files in the home folder (see [`schema.md`](schema.md)). A hook is for everything else:

```bash
#!/usr/bin/env bash
# post-remove.sh
set -euo pipefail

if [[ "$MP_PURGE" == "1" ]]; then
    sudo rm -rf -- /var/lib/mysql
elif [[ -d /var/lib/mysql ]]; then
    printf 'The databases are still in /var/lib/mysql\n'
fi
```

- They do not run for a module that is no longer in the catalog.

## Environment

Every path is absolute.

| Variable | Value |
|---|---|
| `MP_ID` | Module ID |
| `MP_ACTION` | `install` (also for a reinstall), `upgrade`, `remove`, `detect` in `installed.sh`, `choices` in `choices.sh`, `resolve` in `resolve.sh` |
| `MP_PURGE` | `0`; `1` only in the remove hooks, with `--purge` |
| `MP_VERSION` | In the install hooks, the version that is installed; empty for a module whose packages come from APT |
| `MP_DOWNLOAD_DIR` | In the install hooks, the folder with the downloaded files, `ASSET_EXTRA` included; empty for a module without a download. `mp` deletes it at the end |
| `MP_ARCH` | Architecture of the system as `dpkg` names it, such as `amd64` or `arm64` |
| `MP_LIB` | The libraries of `mp` |
| `MP_MODULE_DIR` | The module's folder, for files it ships |
| `MP_WORK_DIR` | A private temporary folder and the current directory of the hook; `mp` deletes it at the end |
| `MP_INSTALL_DIR`, `MP_BIN_DIR` | Where programs and links go, `~/.local/opt` and `~/.local/bin` by default. The files of the module are in `MP_INSTALL_DIR/<id>`: for an installed module, `MP_INSTALL_DIR` is the folder where it was installed (D130) |
| `MP_SYSTEM_ROOT` | Empty; in tests, the prefix of every system path |
| `ANSWER_<NAME>` | In the install hooks, the answer to each question as text; empty without an answer. In the remove hooks, the recorded answer; always empty for a `secret`, which is never recorded |
| `HOOK_<NAME>` | A variable that an earlier hook sent with `mp_set` |

## Sharing data between hooks

The hooks of one module can share data during one run. Another module never sees it, and nothing is recorded.

**Variables:** `mp_set <NAME> <value>` gives a variable to the later hooks. A name has uppercase letters, digits and
`_`; the value may be any text.

```bash
# pre-install.sh
source "$MP_LIB/core/hook-api.sh"

mp_set OLD_PORT "$(cat /etc/my-tool/port)"
```

```bash
# post-install.sh
printf 'The port was %s\n' "$HOOK_OLD_PORT"
```

- The last value of a name wins.
- Call it in the hook itself, not inside `sudo bash -c`, because `sudo` closes the descriptor it uses.
- It is an error in `installed.sh`, `choices.sh` and `resolve.sh`, which have no later hook.

**Files:** every hook of the module starts in the same `MP_WORK_DIR`.

## How it works

This part is for contributors. The code is in `lib/core/hooks.sh`, `lib/core/hook-api.sh` and `lib/core/files.sh`.

```text
pre-install.sh --mp_set, descriptor 3--> mp (array in memory) --HOOK_<NAME>--> post-install.sh
```

`hook_run --vars` opens descriptor 3 on a pipe and adds what arrives to the module's environment (D57). The values are
data: never evaluated and never logged. Without `--vars` the descriptor is closed.

`mp_record_file` does not use the descriptor: after Ctrl-C, `mp` exits before it stores what a hook sent. The function
appends the path to `.files/written` in `MP_WORK_DIR`, which the undo reads (D151).
