# 05: Catalog Port

Status: In progress. Branch: one per batch (`v2/05a-native`, …). Depends on 01–04f.

## Goal

Bring the v1 catalog to v2: 12 categories and 140 of v1's 142 modules, which become 146, because four of them are split,
and eight modules that v1 does not have. `nerd-font` and `cudatext` wait until the others are ported. Each module is
rewritten to the v2 contract, not copied: most become a `module.conf` alone.

## Scope

In scope: `categories/*.conf`, `modules/<id>/` for every ported module, fixture HTTP replies for their contract tests,
and per-batch notes of behavior that changed from v1.

Out of scope: more new modules than those below (after cutover), the generated catalog pages (06), changes of `lib/`:
what the modules need is in 04e and 04f.

## Design

### Categories

One file per category. v1 had short IDs by rule; v2 uses a full word unless the short one is the usual term (D179):

| v1 | ID | `NAME` | `DESCRIPTION` | `ICON` | Modules |
|---|---|---|---|---|---|
| `art` | `artcraft` | ArtCraft | Open-source creative apps from the ArtCraft team, written in Rust. | 🎨 | 18 |
| `cli` | `cli` | Command-line tools | Command-line utilities for everyday work, including modern replacements for classic Unix tools. | 💻 | 17 |
| `db` | `database` | Databases | Database servers, clients and management tools. | 🛢️ | 14 |
| `dev` | `development` | Development tools | SDK managers, build systems, API clients and other tools for writing software. | 🛠️ | 11 |
| `gui` | `desktop` | Desktop applications | Graphical applications for files, media, security and everyday work. | 🖥️ | 26 |
| `ide` | `ide` | IDEs and editors | Integrated development environments and code editors. | 📝 | 20 |
| `misc` | `ai` | AI coding agents | AI assistants that write and change code from the terminal. | 🤖 | 3 |
| `ops` | `devops` | DevOps and cloud | Tools for containers, Kubernetes, cloud services, secrets and tunnels. | ☁️ | 13 |
| `sys` | `system` | System | Tools that configure, maintain and tune the operating system. | ⚙️ | 6 |
| `term` | `terminal` | Terminals and shells | Terminal emulators, shells, prompts and themes. | ⌨️ | 9 |
| `tui` | `tui` | Terminal user interfaces | Interactive full-screen programs that run in a terminal. | 📟 | 6 |
| `web` | `browser` | Web browsers | Web browsers and their companions. | 🌐 | 11 |

A module goes to the category that replaces its own, with these exceptions: `any-desk` and `virtual-box` move from
`misc` to `desktop`, and `lapce` moves from `gui` to `ide`.

### IDs and aliases

- v1 short names are unique across categories, so each v2 ID is the v1 short name: `ide/vscode` → `vscode` (D40). Only
  the split and the new modules below have new ones.
- The 30 aliases in v1's `lib/common/resolver.sh` become `ALIAS` lines in their modules (`brave` → `brave-browser`,
  `btm` → `bottom`, …).

### Split modules

Four v1 modules with a question for the package become several modules without one (D87, D171):

| v1 | v2 | `PACKAGE` |
|---|---|---|
| `brave-browser` | `brave-browser` (alias `brave`), `brave-browser-beta`, `brave-browser-nightly` | The one of the channel |
| `brave-origin` | `brave-origin` (alias `origin`), `brave-origin-beta`, `brave-origin-nightly` | The one of the channel |
| `mkvtoolnix` | `mkvtoolnix` (alias `mkvmerge`) | `mkvtoolnix` |
| | `mkvtoolnix-gui` | `mkvtoolnix-gui`, `mkvtoolnix` |
| `pg-admin` | `pgadmin-desktop` (aliases `pgadmin`, `pg-admin`) | `pgadmin4-desktop`, `pgadmin4-server` |
| | `pgadmin-web` | `pgadmin4-web`, `pgadmin4-server` |

- They can be installed side by side. A shared package stays until the last module that recorded it is removed (02h),
  and so does the source file of modules with the same repository, which name it with `APT_SOURCE_NAME` (04g):
  `brave-browser` in `brave-origin`, and the same for the other channels, `mkvtoolnix` in `mkvtoolnix-gui`,
  `pgadmin-desktop` in `pgadmin-web`.
- `mkvtoolnix-gui` and both `pgadmin` modules list the package that they depend on, because it holds software too (D96).
  The metapackage `pgadmin4` is not used.
- `pgadmin-web` installs Apache. Only its `post-remove.sh` deletes `/var/lib/pgadmin`, with `--purge`.

### Mapping rules

| v1 | v2 |
|---|---|
| `metadata.conf` `NAME`, `DESCRIPTION` | Same keys |
| Category folder | `CATEGORY` |
| `SOURCE` + `UPDATE_MODE` + `UPDATE_PACKAGE`/`UPDATE_REPOSITORY` | `SOURCE` and its keys (`PACKAGE` lines, `REPOSITORY`) |
| `UPDATE_MODE="none"` | Dropped (D117) |
| `CLI` | `CLI` |
| `pre-install.sh` with `install_asc_key` | `SOURCE=apt` keys (`REPO_*`); without `REPO_COMPONENT` when the suite is `/` |
| `pre-install.sh` with a PPA, also one added with `install_asc_key` | `SOURCE=ppa`, `PPA`; the key comes from Launchpad (D83) |
| Repository file name (`google-chrome`, `mozilla`, `brave-<channel>`) | Dropped; always `mp-<id>` (D20) |
| `lib/workflow/db/mysql/repository.sh` | `mysql` and `mysql-tools` each have their own `REPO_COMPONENT` (D85) |
| `install.sh` calling `apt_install` / `stateful_apt_install` | `STRATEGY=package` |
| `install.sh` calling `stateful_deb_install` | `STRATEGY=deb`, also for the `.zip` of `flameshot` (04e) |
| `get_ubuntu_codename`, `get_ubuntu_version` | `{UBUNTU_CODENAME}`, `{UBUNTU_VERSION}` (04e) |
| `stateful_extract_install` | `STRATEGY=archive` |
| `stateful_binary_install` | `STRATEGY=binary` with one `BIN`, also for `claude-code`, whose `latest.sh` becomes `resolve.sh`. `kafdrop` uses it too: `post-install.sh` renames the download to `kafdrop.jar` and writes the wrapper `kafdrop` in its place (D155) |
| A module with its own installer (`sdkman`, `oh-my-posh`) | A strategy that fits, never the vendor's installer (D145), see below |
| `pipx_package_*` | `STRATEGY=venv` (04c), see below |
| `apt_install` of what a `pipx` or `git` module needs | `REQUIRES_PACKAGE` lines (D159), without `pipx` and `python3-venv`: `mp` checks the second itself |
| `git_clone_install` | `STRATEGY=git` |
| `interactive.sh` + `non-interactive.sh` | `questions.json` (defaults from `non-interactive.sh`). A default is fixed, so what v1 detects becomes one: GTK for `double-commander`, X11 for `rio` |
| Module env overrides (`VSCODE_CHANNEL`, `JETBRAINS_AUTO_INSTALL_*`, …) | Dropped; use `--set` |
| `latest.sh` and `lib/workflow/<cat>/<mod>/resolver.sh` | `resolve.sh`, or `RESOLVER` for JetBrains and HashiCorp, or `SOURCE=github` when the resolver only wrapped a release lookup |
| `lib/workflow/<cat>/<mod>/*` other helpers | `modules/<id>/lib.sh`, or a hook |
| `upgrade.sh`, `pre-upgrade.sh`, `cleanup.sh` | Dropped; the strategy upgrades, the framework cleans |
| `remove.sh` with `purge_home_paths` (90 modules) and `purge_jetbrains_dirs` (10) | `PURGE_PATH` lines. v1 tries each name in six places (`~/.config`, `~/.cache`, `~/.local`, `~/.local/share`, `~/.local/state` and `~/.<name>`); list only those the program uses |
| `remove_data_dir` (`mysql`, `mongodb-community`, `postgresql`, `pgadmin-web`, `docker`, `consul`, `vault`) | `post-remove.sh`, only when `MP_PURGE` is `1`; otherwise it says where the data is (D92) |
| `package_remove`, which runs `apt-get --auto-remove` | Every package that holds the software is a `PACKAGE` line (D96), see below |
| System files that a hook writes, and `remove_system_file` | `mp_record_file` in the hook, before it writes them; status 1 means that the user has a file there (04b, D150) |
| Other `remove.sh` logic | Recorded through the hook API (04b) so removal is automatic, else `pre-remove.sh`/`post-remove.sh`, which must accept that their work is already done (D95) |
| `installed.sh` (15 modules) | Default detection when it suffices, else `installed.sh` |
| `symlink_binary` in `install.sh` | `BIN` lines, also for a wrapper that `post-install.sh` writes and for `git` (D149). `system-toolkit` lists its commands. The wrapper of `tlp-ui` moves from `/usr/local/bin` to the install folder |
| `add_to_path` (`adb`, `apache-maven`, `kafka`) | `BIN` lines. `mp` never changes `PATH`; it warns when the bin folder is not in it |
| Desktop entries from `install_desktop_entry` | `DESKTOP_*` keys; each argument of `--exec-args` is a `DESKTOP_ARG`, and `--terminal 1` is `DESKTOP_TERMINAL=1` (D152). An icon that the module ships is copied into the install folder by `post-install.sh`. `StartupNotify`, `GenericName`, `Keywords`, `MimeType`, `TryExec` and `Actions` are dropped |
| `--mime-type` and `--action` of `deadbeef` | `post-install.sh` appends them to its desktop entry and runs `update-desktop-database` (03g). It never changes the default player. A second module with file associations is the reason to add a key |
| `add_message` (33 modules) | `NOTES.txt` with what the user has to do before the program is useful (04f, D177). "Installed successfully" and the like are dropped. A line with an answer or a path (`kafka`, `consul`, `vault`, `sdkman`, `power-level-10k`) comes from `post-install.sh`, or names the default path |
| `add_system_toolkit_message` | Dropped |
| jq/aria2 auto-install questions (JetBrains) | Dropped: both are hard dependencies installed by `install.sh` |

### arm64

In v1 only a few modules support arm64 (such as `claude-code`, `junie`, `rio` and `foldersync`); most have only an amd64
file. In v2 each module gets what its project publishes for arm64 (D125): `ASSET_ARM64` for a release (with
`SHA256_ASSET_ARM64` when it has a sums file of its own), and `MP_ARCH` in its `resolve.sh` or its hooks. Without an
arm64 file the key is left out, and the module fails there.

`BIN`, `ARCHIVE_ROOT` and the `DESKTOP_*` keys are the same for both architectures. When a path inside the archive names
the architecture, `ARCHIVE_ROOT="*"` hides a top-level folder; for a program (such as `yq_linux_amd64`), use the asset
that is the program itself with `STRATEGY=binary`. A module for which neither works goes back to 03g.

An APT repository without arm64 packages needs nothing: APT finds no package there, and the module fails.

### Packages that write their own APT source

Some packages write a source for their own repository, with their own key path. Beside `mp-<id>.sources` that makes APT
refuse every source (D84), so the module's hooks prevent it. They record a file that they create with `mp_record_file`
(04b), so `mp remove` deletes it. When that returns 1, the user has a file there, which stays:

| Module | Hook |
|---|---|
| `google-chrome` | `pre-install.sh` writes `repo_add_once="false"` to `/etc/default/google-chrome`, with the channel (`-beta`, `-unstable`, `-canary`) added except for stable |
| `vscode` | `pre-install.sh` answers `<package>/add-microsoft-repo` with `false` through `debconf-set-selections`, as v1 does |
| `microsoft-edge` | The same in `/etc/default/microsoft-edge`, with `-beta`, `-dev` or `-canary`. The package would add the repository a second time, as `repos/edge-stable`. Its updater, which v1 disabled, reads the same file, so it stays as it is |

The pin of `firefox`, `/etc/apt/preferences.d/mozilla.pref`, is required, so its hook fails when somebody else's file is
there. v1 writes the same file: the module cannot be installed until v1's Firefox module is removed.

For APT, `162.0.2~build1` of Mozilla is older than `162.0.2+linuxmint1`, and `apt-get -y` refuses an older version. So on
an up-to-date Linux Mint the module would always fail, as it does in v1. `pre-install.sh` allows it in
`/etc/apt/apt.conf.d/99mp-firefox`, which `post-install.sh` deletes again.

### Packages to list

v1 removed dependencies that nothing needs any more; `mp` never does (D96). A metapackage in `PACKAGE` would leave the
software installed after `mp remove`, without its repository. Known cases:

| Module | Package in v1 | Why it is not enough |
|---|---|---|
| `mongodb-community` | `mongodb-org` | Metapackage of `mongodb-org-database`, `mongodb-org-tools` and `mongodb-mongosh`; the first may be one too |
| `redis` | `redis` | Metapackage of `redis-server` |
| `mysql` | `mysql-community-server`, `mysql-community-client` | The server program is in `mysql-community-server-core` |
| The six Brave modules | The browser | `brave-keyring` makes APT trust Brave's key for every repository, so it must not stay behind |

`apt-cache show <package>` tells: a metapackage says so in its description, or has a very small `Installed-Size`.

### New modules

Not in v1. All have files for amd64 and arm64:

| Module | Category | `SOURCE`, `STRATEGY` | Note |
|---|---|---|---|
| `dotnet-sdk` | `development` | `ppa`, `package` | Alias `dotnet`. See below |
| `anicraft`, `stencilcraft` | `artcraft` | `apt`, `package` | As the other ArtCraft apps, see below |
| `rscode` | `ide` | `github` (`rokartur/rscode`), `deb` | Needs glibc 2.39, so Ubuntu 24.04 or Linux Mint 22. On an older release APT refuses it |
| `winc` | `ide` | `github` (`DEEIX-AI/Winc`), `deb` | Only its AppImage updates itself |
| `passenger` | `ide` | `github` (`Zaneris/passenger`), `archive` | Alias `passenger-ide`. See below |
| `prism-download-manager` | `desktop` | `github` (`FortoGraphy/prism-download-manager`), `deb` | Alias `prism`. The package is `prism`. It installs the connection to the browsers itself |
| `drivecraft` | `desktop` | `github` (`fballiano/drivecraft`), `deb` | Not by the ArtCraft team. It includes `rclone` |

`passenger` has `BIN="passenger:passenger-ide"`, because `passenger` is the command of Phusion Passenger. Its own
installer uses `~/.local/opt/passenger` too, and a copy in that folder replaces itself when it updates. Therefore
`post-install.sh` writes `app/package-manager`, the file that Passenger reads for this: the first line names the package
manager, the second is the command to update (`mp upgrade passenger`). `NOTES.txt` says that it needs a .NET SDK, and
names `mp install dotnet-sdk`.

`dotnet-sdk` has `PPA="dotnet/backports"`, which the .NET packagers of Ubuntu maintain, and a question for the version
(D182): 10.0 with long-term support, until November 2028, is the default, and 11.0 is the newest. The PPA has only what
the release of Ubuntu lacks: on 24.04, 10.0 comes from Ubuntu itself and 11.0 from the PPA; on 22.04, both come from the
PPA. The SDK package depends on those with the runtime and the command `dotnet`, so they are `PACKAGE` lines too (D96).

### ArtCraft

v1 installs the 16 apps from their GitHub releases. Since then the team has opened an APT repository with all 18, for
both architectures and at the versions of GitHub, and each package adds that repository to APT by itself. The modules
use it (D181):

- `REPO_URL="https://getartcraft.com/apt"`, `REPO_SUITE=stable`, `REPO_COMPONENT=main`,
  `REPO_KEY_URL="https://getartcraft.com/keys/artcraft.gpg"`. The package has the name of the module.
- All 18 name their source file with `APT_SOURCE_NAME=artcraft` (04g), so there is one file, `mp-artcraft.sources`.
- No hook is needed: a package adds its source only when no file in `/etc/apt/sources.list.d` names the URL, and
  `mp-artcraft.sources` does. A source that an app from v1 has added is used as it is (D84).
- The repository also has nightly builds, the ArtCraft Launcher, which installs and updates the apps by itself, and
  `art-craft`, a program for AI images and video. They are not part of the port.

### Modules with their own installer

v1 took the logic out of the vendors' installers already. v2 expresses it with the existing strategies (D145):

| Module | v2 |
|---|---|
| `starship` | `archive`, as in v1 |
| `oh-my-posh` | `binary` with `ASSET_EXTRA="themes.zip"` (D147); `post-install.sh` unpacks the themes into the install folder |
| `sdkman` | `archive` from the GitHub release; `post-install.sh` writes `var/` and `etc/config`, with the self-update turned off, because `mp` upgrades it. The JDKs that the user installs with it are data, so `candidates` lies outside the install folder, where a question asks for it (D153), see below. Its native part is a second download (D178), see below |

`sdkman` has a native part in a project of its own, `sdkman/sdkman-cli-native`: programs that replace the commands
`current`, `default`, `help`, `home`, `uninstall` and `version`. Without it, all of them but `current` print a
deprecation notice, and these scripts will be removed.

- `pre-install.sh` finds the latest release of that project, downloads the file for `MP_ARCH` into `MP_WORK_DIR`,
  verifies it with `checksums_sha256.txt`, and unpacks it. It uses `http_redirect`, `http_get`, `checksum_from_sums`,
  `download_file`, `checksum_verify` and `extract_archive`, and no request to the API of GitHub. Tried for both
  architectures with 0.8.2.
- `post-install.sh` moves `libexec` into the install folder, writes `var/version_native`, and sets
  `sdkman_native_enable=true`.
- When the download fails, the module fails before its files change: the next `mp install` or `mp upgrade` does all of
  it again. `mp outdated` shows only the version of the scripts. A newer native part comes with the next version of the
  scripts, or with `mp install sdkman --force`, which also repairs a broken one.

### Python applications

All four get `STRATEGY=venv` and `BIN="bin/<id>"`:

| Module | `SOURCE` | `PIP_PACKAGE` | `REQUIRES_PACKAGE` |
|---|---|---|---|
| `mycli` | `pypi` | `mycli` | |
| `pgcli` | `pypi` | `pgcli`, `psycopg[binary]` | |
| `openconnect-saml` | `pypi` | `openconnect-saml[gui]` | `openconnect`, `libxcb-cursor0` |
| `onedrive-gui` | `git`, `RELEASE_TAG="v{VERSION}"` | `onedrive-gui` | `libxcb-cursor0` |

- `psycopg[binary]` brings its own `libpq`, so `pgcli` does not need `libpq5` as in v1 (tried with `pgcli` 4.8.1:
  `psycopg.pq.__impl__` is `binary`).
- `onedrive-gui`: the path of its icon in the environment holds the Python release. `post-install.sh` copies it to the
  top of the install folder, and `DESKTOP_ICON` names the copy. v1's check for the `onedrive` client is
  dropped, because the application reports a missing one itself (D159). Confirm that in the manual check.
- v1 checks that Python is new enough for `mycli` and `onedrive-gui`. That is dropped: pip refuses the application, and
  the installed version stays.

`meld` and `tlp-ui` stay `STRATEGY=git`. Both need `python3-gi` and GTK from APT, which an environment does not see.

- `meld` has `BRANCH="meld-3-24"`, the last one for GTK 3, as in v1.
- `tlp-ui` has `RELEASE_TAG="tlpui-{VERSION}"` (D173). v1 follows the default branch, where every commit would be an
  update: the 51 commits after 1.11.0 only changed translations. `REQUIRES_PACKAGE` also names `tlp`.

### Releases with a `.deb`

| Module | Note |
|---|---|
| `flameshot` | `ASSET="flameshot-*-ubuntu-{UBUNTU_VERSION}-amd64.zip"`, with one `.deb` in it (04e) |
| `lapce` | `ASSET="lapce.ubuntu.{UBUNTU_CODENAME}.amd64.deb"`. The grammars that v1 downloads from a second repository are dropped: Lapce fetches them itself on its first start |
| `foldersync` | `SOURCE=github`, `STRATEGY=deb`. The package brings its own APT source, so APT may upgrade it without `mp`; 04e handles that. `SOURCE=apt` is not possible beside that source (D84) |

### Purge paths of modules with channels

A `choice` may be a placeholder in `PURGE_PATH` (D92), but often the folder is not named like the package:
`google-chrome-stable` uses `google-chrome`. Such a module lists the folder of every channel literally.

### Data of Kafka, Consul, Vault and SDKMAN!

By default v1 puts their data inside the install folder. In v2 every upgrade replaces that folder, and `mp remove`
deletes it (03g). The four modules therefore put their data outside it (D106, D153):

- A question asks for the folder, with the default `~/.local/share/<id>`. The hooks replace a `~/` at its start.
- `pre-install.sh` refuses `MP_INSTALL_DIR/<id>` and every folder below it, compared after `realpath -m`, with the
  reason. Any other folder is the user's choice, also one elsewhere in `MP_INSTALL_DIR`.
- The data goes into a subfolder with a fixed name: `kraft-combined-logs` for `kafka`, `candidates` for `sdkman`, `data`
  for the others. With `--purge`, `post-remove.sh` deletes only that, and then the folder of the answer when it is
  empty. An answer such as `~/Documents` must not cost the user anything else.
- An upgrade uses the recorded answer. A new answer in `mp install --force` does not move the data: `pre-install.sh`
  finds the old location in the configuration of the installed version, and says that the data is still there.
- `post-install.sh` of `kafka` sets `log.dirs`, and formats the storage only when it is not formatted yet. v1 runs
  `kafka-initialize --yes`, which deletes all topics. Without Java, `kafka-server` formats it on its first start, as in
  v1.
- The menu entry of `kafka` keeps the actions of v1, `Stop Kafka` and `Re-initialize Storage`. `module.conf` has no key
  for them, so `post-install.sh` appends them, as for `deadbeef` (D174). The second one deletes all topics, after it
  asked in the terminal.
- `sdkman` finds its tools through a link `candidates` in the install folder, which `post-install.sh` creates again
  every time. So a JDK that runs is not a program of the install folder, and does not stop an upgrade.

The commands of `kafka`, `consul` and `vault` are wrappers that `post-install.sh` writes into the install folder, and
`BIN` names them (D149). Those of `consul` and `vault` need another name than the program, which lies at the top of the
archive: `BIN="vault-wrapper:vault"`.

`vault` gets `cap_ipc_lock` with `setcap`. Linux hides the executable of a program with a capability from its own user,
so `tree_find_running` (03g) does not see a running `vault`: neither an upgrade nor a removal warns about it. Its hooks
have to look for the process by name when that matters.

### Docker

`docker` installs its five packages from the repository of Docker and configures nothing (D172): `docker-ce`,
`docker-ce-cli`, `containerd.io`, `docker-buildx-plugin` and `docker-compose-plugin`. It has no question and no install
hook.

- v1's question for the data folder goes. Since Docker 29, a fresh installation keeps its images and containers in
  `/var/lib/containerd`, which `data-root` does not move. Moving them needs `/etc/containerd/config.toml`, a file of the
  package `containerd.io`.
- v1 also adds the user to the group `docker`. Without it, `docker` needs `sudo`. This moves to System Toolkit too.
- `post-remove.sh` deletes `/var/lib/docker` and `/var/lib/containerd` with `--purge`; otherwise it says that they are
  still there.

### Settings in the install folder

An upgrade would replace settings that the user edits in the install folder, so these modules keep them with `KEEP_PATH`
(D164):

| Module | `KEEP_PATH` | In v1 |
|---|---|---|
| `apache-maven` | `conf/settings.xml`, `conf/toolchains.xml`, `lib/ext` | Kept |
| `consul` | `agent.json` | Kept, because v1 replaces only the program |
| `vault` | `server.json` | Kept, for the same reason |
| `kafka` | `config/server.properties` | Lost |

The kept file is there when `post-install.sh` runs. The hooks of `consul` and `vault` create theirs only when it is
missing. Otherwise they change only the data folder in it, as `kafka` does with `log.dirs`. The cost: new defaults of
the vendor do not arrive, and a setting that a new version of Kafka refuses has to be fixed by hand.

### Settings of JetBrains products

`bin/idea.properties` in the install folder is where a user moves the settings, plugins and caches of a product to
another disk (`idea.config.path` and others). An upgrade would replace it, and the product would start without its
settings. Each JetBrains module therefore has `KEEP_PATH="bin/idea.properties"`. The cost: the file stays that of the
first installed version, so new defaults in it do not arrive.

### Batches

Each batch is its own branch and pull request into `main-v2`, with its contract tests green. One commit per module
(D41). 04e and 04f come first, and 04g before 5e.

| Batch | Branch | Modules | Count |
|---|---|---|---|
| 5a | `v2/05a-native` | `native`: `alacritty`, `dconf-editor`, `dnscrypt-proxy`, `git`, `memcached`, `tlp`, `zsh` | 7 |
| 5b | `v2/05b-ppa` | `ppa`: `apt-fast`, `audacious`, `cryptomator`, `dbeaver-community`, `dotnet-sdk`, `geany`, `ghostty`, `keepass-xc`, `qmmp`, `terminator` | 10 |
| 5c | `v2/05c-apt` | `apt`, the same repository for every Ubuntu release: `any-desk`, `bruno`, `gcloud`, `github-cli`, `gram`, `k6`, `ngrok`, `vscode` | 8 |
| 5d | `v2/05d-apt-browsers` | `apt`, browsers: both Brave browsers (six modules), `firefox`, `firefox-pwa`, `google-chrome`, `librewolf`, `microsoft-edge` | 11 |
| 5e | `v2/05e-apt-release` | `apt`, a repository for each Ubuntu release: `docker`, `double-commander`, `insync`, `mkvtoolnix`, `mkvtoolnix-gui`, `mongodb-community`, `mysql`, `mysql-tools`, `onedrive`, `onedriver`, `otpclient`, `pgadmin-desktop`, `pgadmin-web`, `postgresql`, `redis`, `virtual-box` | 16 |
| 5f | `v2/05f-apt-artcraft` | `apt`: the category `artcraft`, which has one repository | 18 |
| 5g | `v2/05g-deb` | `deb`: `bat`, `bottom`, `cloudflared`, `dbgate-community`, `desk-otp`, `drivecraft`, `flameshot`, `fman`, `foldersync`, `gitlab-cli`, `httptoolkit`, `lapce`, `mergediff`, `mongodb-compass`, `mu-commander`, `openidea`, `pay-respects`, `prism-download-manager`, `rclone`, `redis-insight`, `rio`, `ripgrep`, `rscode`, `rusty-teams`, `sunflower`, `vscodium`, `winc`, `yaak` | 28 |
| 5h | `v2/05h-archive` | `github` with `archive`: `avda`, `codex`, `delta`, `difftastic`, `du-analyzer`, `du-rust`, `duf`, `eza`, `git-ui`, `gocatcli`, `gocatcli-ex`, `k9s`, `kitty`, `lazy-git`, `mise`, `passenger`, `procs`, `starship`, `upx` | 19 |
| 5i | `v2/05i-binary` | `github` with `binary`, or with an install hook: `argocd`, `kafdrop`, `mkcert`, `oh-my-posh`, `sdkman`, `sops`, `yq` | 7 |
| 5j | `v2/05j-jetbrains` | `RESOLVER=jetbrains`: `clion`, `datagrip`, `goland`, `idea`, `phpstorm`, `pycharm`, `rider`, `rubymine`, `rustrover`, `webstorm` | 10 |
| 5k | `v2/05k-resolve` | `resolve.sh`: `adb`, `android-studio`, `apache-maven`, `claude-code`, `deadbeef`, `junie`, `kubectl`, `kubectl-convert`, `postman` | 9 |
| 5l | `v2/05l-services` | The modules with a data folder: `consul`, `kafka`, `vault` | 3 |
| 5m | `v2/05m-python-git` | `venv` and `git`: `meld`, `mycli`, `onedrive-gui`, `openconnect-saml`, `pgcli`, `power-level-10k`, `system-toolkit`, `tlp-ui` | 8 |

A category lands with its first module (D42). A `NOTES.txt` names only modules that exist: that of `tlp` gets its line
about `tlp-ui` in 5m.

5a differs from v1 in two places, both found or confirmed in a VM with Linux Mint 22.3:

- `dnscrypt-proxy-resolvconf.service`, a helper of the package, fails where systemd-resolved provides `/sbin/resolvconf`.
  `pre-install.sh` masks it there. v1 only disabled it, and only without that file, when systemd skips it anyway; the
  socket of the proxy starts a disabled helper all the same.
- `tlp` starts its service only in an install, so an upgrade does not turn it on again for a user who turned it off. APT
  removes `power-profiles-daemon` for it, as with v1; the notes and `mp remove` now say how to get it back.

5b differs from v1 in these places:

- `cryptomator`: `--purge` deletes the settings and the logs, but not `~/.local/share/Cryptomator` as v1 does. An open
  vault is mounted below it, so its files would be deleted.
- `apt-fast`: the module refuses `aptitude` when it is not installed, as on Ubuntu, because the setup of the package then
  never ends. An upgrade does not set the answers again, and a reinstall applies new ones. The note about shell
  completions is dropped, because the package has them now.
- `geany` and `audacious` name the packages of the program's own files too (D96).

Not every PPA serves every system: `ghostty` has nothing for Ubuntu 22.04, `geany` nothing for 26.04, and
`dbeaver-community` nothing for arm64. The module fails there, and `mp` names the PPA or the package.

5c differs from v1 only in what `--purge` deletes: also the state and extensions of `github-cli`, the settings of `k6`,
and `~/.vscode-shared` of `vscode`. Data that the user made stays, such as the collections in `~/Documents/bruno`, and so
does `~/.copilot` of the GitHub Copilot CLI, which VS Code starts. The repositories of `bruno`, `gram` and `k6` have
nothing for arm64.

5d differs from v1 in these places:

- `firefox` also works on an up-to-date Linux Mint (see above). Its pin names only the packages `firefox*`, not
  everything in Mozilla's repository. `mp remove` says how to get the system's Firefox back.
- `--purge` deletes the profile of a browser; v1 kept it. The exception is `firefox`, whose `~/.mozilla` also belongs to
  the system's Firefox. `firefox-pwa` keeps the web applications that the user made.

5e differs from v1 in these places:

- `docker` configures nothing (D172); its notes name the command for the group `docker`.
- `mysql` asks with a `confirm` whether to set a root password, because no answer may be empty (D67). By default there
  is none, and `sudo mysql` logs in. `mysql-tools` has no default, as in v1, so `-y` needs `--set`.
- `insync`: the package makes APT trust its key for every repository and leaves it behind, so `post-remove.sh` deletes
  it, unless a source file of the user names it. `REPO_URL` keeps `http`: the package looks for this address, and adds
  its repository a second time without it.
- `mongodb-community` and `redis` name the packages of the programs, not the metapackages (D96).
- `postgresql` answers the question of its package about the databases when `--purge` is given.
- `pgadmin-web`: `pre-remove.sh` disables it in Apache. Otherwise the web application still runs while
  `pgadmin-desktop` is installed.
- `--purge` also deletes the data of `redis`, and the logs of `mongodb-community` and `pgadmin-web`.

Not every repository serves every system. `onedriver`, and the server of `mongodb-community` 8.0, have nothing for
Ubuntu 26.04, and `otpclient` has nothing for 22.04. `insync`, both MySQL modules, `otpclient`, both pgAdmin modules
and `virtual-box` have nothing for arm64.

5f differs from v1 in these places:

- The apps come from the repository of the team (D181), and `anicraft` and `stencilcraft` are new.
- `--purge` deletes the folders that the apps really use, such as `~/.config/FigCraft`, which v1 missed. Some keep the
  unsaved work of a crash there. `~/Pictures/LightCraft Library` and `~/Documents/TextureCraft` stay, because they hold
  the work of the user.

`deadbeef` is hosted on SourceForge, which refused the user agent of `aria2c` in v1. The default worked on 2027-01-02.
Check it again in 5k; if it is refused, `download_file` has to send another one.

### Per-module checklist

1. `module.conf` passes `test_contract.sh`; no comma lists; `HOMEPAGE` set when known.
2. Questions keep v1's choices and defaults, except where a decision here changes them (D87, D153, D171, D172); secrets
   stay secrets.
3. Fixture replies for its source exist, so `mp outdated` and the lookup of `mp install` run in the sandbox.
4. A note in the batch pull request for every behavior that differs from v1 (removed env overrides, changed defaults,
   renamed paths).
5. For a third-party repository: whether the package writes its own APT source, checked after the install with
   `ls /etc/apt/sources.list.d` and `apt-get update`.
6. `mp remove` leaves none of the software behind: no service, no command, no package that holds it.
7. Each remove hook runs twice without a failure (D95), and `PURGE_PATH` holds only folders of this program (D92).
8. Manually checked on a Mint VM or container: install, `mp outdated`, upgrade when possible, remove, `--purge`.
   Optional CI job: a container that runs install and remove for the batch's `package` and `deb` modules.
9. For an arm64 file: the name matches a real release. `README.md` promises arm64 only after one module of each strategy
   was installed on a real arm64 system (Ubuntu; Linux Mint has no arm64 edition).

## Tests

- `test_contract.sh` over the real catalog is the gate for every batch.
- `tests/fixtures/http/` grows with each batch's API replies.
- Optional `.github/workflows/integration.yml`: Ubuntu container, `mp install -y --non-interactive` then `mp remove -y`
  for a sample of modules per strategy, on demand (`workflow_dispatch`), never on every push.

## Decisions

- **D40:** v2 IDs are v1 short names (all unique), so users keep typing the same names.
- **D41:** One commit per module and one branch per batch, so a broken module is easy to find and revert.
- **D42:** A category file arrives with its first module, because an unused category fails the contract tests.
- **D87:** Channels with their own repository, key and package are separate modules. A placeholder inserts an answer
  literally, and Brave's release channel is `release` in the URL but absent from the package name, so one answer cannot
  give both. Separate modules need no new feature, and the channels can be installed side by side. Channels that differ
  only in the package name stay one module with a question (`vscode`, `microsoft-edge`, `google-chrome`).
- **D106:** Data that must survive a plain `mp remove` never lives in the install folder. `mp` deletes that folder as a
  whole, and a rule with exceptions would have to know which files are data.
- **D153:** The user chooses the data folder of `kafka`, `consul`, `vault` and `sdkman`, and only the module's own
  install folder is refused. Data there would not be at risk but lost for certain, with the next upgrade.
- **D163:** The data of `docker` stays in `/var/lib/docker` unless the user chooses another folder. v1's default copies
  data of root into the home folder without a need. Superseded by D172.
- **D164:** Settings that a user edits in the install folder are kept with `KEEP_PATH`, not asked for. Only the data
  folder in them comes from `mp`.
- **D171:** Parts of a project that are separate packages are separate modules, as the channels in D87. A question would
  have to select several packages with one answer, and both parts could not be installed or removed on their own.
- **D172:** `docker` only installs its packages. Where its data lies and who is in the group `docker` is configuration,
  which belongs to System Toolkit.
- **D173:** `tlp-ui` follows releases, not every commit.
- **D174:** What the normal flow has no key for is added by `post-install.sh`, such as the menu actions of `kafka`. A
  second module with the same need is the reason to add a key.
- **D175:** `nerd-font` and `cudatext` are ported after the other modules. Neither is needed by another one, and the
  behavior of `nerd-font` is to change.
- **D176:** A batch has one source and strategy, or modules that share their rules, and no change of `lib/`. Small
  batches are easier to review, and a library change is reviewed with its own spec (04e, 04f).
- **D178:** `sdkman` installs its native part, as its own installer does. Without it, five commands print a notice each
  time, and stop working with a future version of the scripts. `mp` records only the version of the scripts.
- **D179:** Category IDs are full words, except `cli`, `ide` and `tui`, which are the usual terms. v1's rule of short
  names is gone, and its IDs are not aliases. There is no category for the rest: `misc` told the user nothing.
- **D180:** Eight new modules come with the port. They need no change of `lib/`, and go into the batch of their source
  and strategy.
- **D181:** The ArtCraft apps come from the APT repository of the team, not from GitHub. Their packages set it up
  anyway, so APT would upgrade them without `mp` (04e), and one repository replaces a lookup and a download for each of
  18 modules.
- **D182:** `dotnet-sdk` uses the PPA and asks for the version, because the versions differ only in the package names
  (D87). Without the PPA there is no .NET 11, and nothing at all for Ubuntu 22.04. Only versions that Microsoft supports
  are offered.
- **D183:** `eza` comes from its GitHub releases, not from `deb.gierens.de` as in v1. Some networks cannot reach that
  server without a VPN. The module would fail there, and every `apt-get update` would wait for it. The completions and
  man pages are separate files of the release, and are left out.

## Design changes

None expected. Any rule a module cannot meet goes back to the spec of the phase that owns it.

The placeholders for the Ubuntu release, which 02f left to this phase, are in 04e.

## After the other modules

### `nerd-font`

Nothing is decided yet. It can install several families without a change of `lib/`, unlike D148 assumed. A draft that
was tested with the release 3.5.1:

- `archive`, with the small `ASSET="NerdFontsSymbolsOnly.tar.xz"` that is always installed, and a `multi` question
  `FAMILIES` whose choices come from `choices.sh`, the assets of the latest release.
- `pre-install.sh` downloads the chosen families and verifies them. `post-install.sh` unpacks each into its own folder
  in the install folder, and creates the link `~/.local/share/fonts/mp-nerd-font` with `mp_record_file`.
- An upgrade replaces all families. `mp install --force` asks again, with the current ones chosen.

To settle then: whether the symbols font is wanted; whether fonts for one user are enough, because other users and the
login screen do not have them, and Flatpak programs may not see them through the link; and that `mp` asks for the
password of `sudo` although nothing uses it (D102).

### `cudatext`

It does not need a source for SourceForge: `SOURCE=external` with a `resolve.sh` and `STRATEGY=deb` work, with an
address at `downloads.sourceforge.net` that ends in `.deb`. Two limits: `resolve.sh` gets no answers, so the toolkit
(GTK or Qt) is fixed or there is a module for each; and SourceForge publishes only MD5, so the download is not verified.

## Open questions

None.
