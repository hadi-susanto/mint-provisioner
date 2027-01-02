# Commands

The `mp` commands that work so far. `mp help <command>`, or `mp <command> --help`, prints the same options.

## Catalog folders

`mp` reads the modules and categories of its own clone. Two variables point it at other folders; an unset or empty one
means the clone's folder, and a value that is not a folder is an error.

| Variable | Default |
|---|---|
| `MP_MODULES` | `modules/` of the clone |
| `MP_CATEGORIES` | `categories/` of the clone |

## `mp install`

```
mp install <id|alias>... [-y] [--non-interactive] [--force] [--set <id>.<name>=<value>]...
           [--set-file <id>.<name>=<path>]... [--answers <file>]
```

Installs modules: it asks their questions, shows the plan as [`mp plan`](#mp-plan) does, and starts after a
confirmation.

```
ID      ACTION   SOURCE  STRATEGY  ANSWERS
htop    skip     native  package   -
vscode  install  apt     package   CHANNEL=code
Install? [y/N] y
...
ID      RESULT   DETAIL
htop    SKIPPED  already installed
vscode  OK       1.107.0-1765000000
```

| Option | Meaning |
|---|---|
| `-y`, `--yes` | Do not ask for the confirmation. Questions are still asked on a terminal |
| `--non-interactive` | Do not ask anything. Needs `-y`, and an answer for every question |
| `--force` | Install modules that are already installed again |
| `--set`, `--set-file`, `--answers` | Give answers; see [`answers.md`](answers.md) |

- **Before the confirmation, one problem stops everything** (D89): a broken module, a failed check, a missing answer, or
  a release without a file for this machine. Fix it or leave the module out.
- **Releases are looked up after the last question** and downloaded after the confirmation (D101). A download is deleted
  after the install. After a failure it stays in `~/.cache/mint-provisioner` for the next run.
- **After it, a module that fails does not stop the others.** Its repository is put back, and so are the old files,
  links and menu entry of a module with an install folder (D103), one with `STRATEGY=archive`, `STRATEGY=binary` or
  `STRATEGY=venv`. It is not recorded; packages that were installed stay. The last column names the step that failed.
- **Ctrl-C** ends the whole run with status 130 and puts the same things of the current module back.
- **Files that `mp` did not record are never replaced.** When the path of an install folder, a link or a menu entry is
  taken, the error names it. Delete it when you do not need it.
- **A module stays in the folder where it was installed** (D130), also in `mp upgrade`. A warning tells when
  `MP_INSTALL_DIR` names another one. To move the module, run `mp remove` and `mp install`.
- **A reinstall of a running `STRATEGY=archive` program is refused**, as in [`mp upgrade`](#mp-upgrade).
- **A module that the catalog now installs with another `STRATEGY` is refused** when it is recorded, unless it is
  skipped: remove it and install it again (D98).
- **A reinstall can choose another package.** `mp` does not remove the old one, and keeps it in its record while it is
  installed.
- **A reinstall does not repair a `STRATEGY=deb` module** (D127). When the same release is installed already, APT keeps
  the files of the package as they are; only the hooks run again. To replace the files, run `mp remove` and
  `mp install`.
- **A module on hold is refused**, also with `--force`, unless it is skipped: end the hold with
  [`mp unhold`](#mp-hold-and-mp-unhold) first (D119). So is a package that was put on hold without `mp`, when APT would
  have to change it; the message names the `apt-mark` command.
- `sudo` is asked for once, after the confirmation, and only when a module uses APT or has an install hook (D102). Do
  not run `mp` itself with `sudo`. A second `mp install` at the same time is refused.

> **APT may remove packages.** When a new package conflicts with installed ones, APT removes those without asking:
> `mariadb-server` removes `mysql-community-server`. The plan cannot show it. APT lists them in its output.

> **APT may ask.** `--non-interactive` covers only the questions of `mp`. The packages themselves may still ask through
> `debconf` or `dpkg` (D82).

Packages are downloaded with `apt-fast` when it is installed, else with `apt-get` (D88). When `apt-fast` reports that it
is already running although it is not, delete the lock file that it names.

Files of a release are downloaded with `aria2c` (package `aria2`), which only these modules need. A `.zip` file also
needs `unzip`.

Python applications (`STRATEGY=venv`) are downloaded by `pip`, into an environment of their own. They need the package
`python3-venv`, some need more packages, and one from a Git repository needs `git`. `mp` does not install these (D159):
a missing one stops the run before the confirmation, with the command that installs it. After an upgrade of the
distribution to a new Python release, these modules count as not installed; `mp install` builds them again (D160).

Modules with `STRATEGY=git` are a checkout of a Git repository, and need `git`. Every upgrade is a new checkout: changes
that you made in the install folder are lost, local commits included (D165).

When a module has a `NOTES.txt`, its text follows the table: what to do before the program is useful. Only for a module
that this run installed, and not in `mp upgrade`. `mp info <module>` shows it again.

## `mp hold` and `mp unhold`

```
mp hold <id|alias>...
mp unhold <id|alias>...
```

`mp hold` keeps modules that were installed with `mp` at their version. `mp unhold` ends that. Both start at once,
without a confirmation.

```
ID      RESULT  DETAIL
vscode  OK      on hold
```

| Command | A module on hold |
|---|---|
| `mp outdated` | `held` when there is a newer version |
| `mp upgrade` | Skipped |
| `mp install`, `mp plan` | Skipped as already installed; refused with `--force`, or when it is not installed any more |
| `mp remove` | Refused |
| `mp info` | Shows `on hold` |

- **Packages use the hold of APT** (`apt-mark hold`), so `apt upgrade` keeps them too. This needs `sudo`. A hold that
  was set or ended with `apt-mark` counts the same (D118).
- **One package on hold is enough:** the whole module is on hold then (D123). `mp hold` does nothing for such a module;
  to put all its packages on hold, run `mp unhold` and then `mp hold`.
- When two modules have the same package, a hold of one is a hold of both.
- One problem stops everything, and nothing is changed: a module that was not installed with `mp`, or, for `mp hold`,
  one that is not installed any more.
- Both accept the exact ID of a module that is no longer in the catalog (D64).

## `mp list`

```
mp list [--category <id>] [--tag <tag>] [--vendor <vendor>] [--installed] [--porcelain]
```

Lists the modules, sorted by ID. Filters combine, and each may be given once. A value is the next word:
`--category dev`, not `--category=dev`.

```
ID            NAME                CATEGORY
apache-maven  Apache Maven        dev
htop          htop                tui
vscode        Visual Studio Code  dev
```

An unknown tag or vendor matches nothing; an unknown category is an error.

`--installed` shows only the modules that are installed: those that `mp` recorded and whose packages are still there, or
that the module's own `installed.sh` finds. Software installed without `mp` does not count. A recorded module that is no
longer in the catalog is a warning.

`--porcelain` prints one tab-separated row per module without a header. The columns are `id`, `category`, `name`,
`vendor`, `tags`, `aliases`, `source`, `strategy` and `description`. Tags and aliases are comma-joined, and an empty
`vendor`, `tags` or `aliases` is `-`. New columns are only ever added at the end.

## `mp info`

```
mp info <id|alias>... [--latest] [--porcelain]
```

Shows each module in the order given, once, separated by a blank line.

```
ID:          apache-maven
Name:        Apache Maven
Description: Build tool for Java projects.
Category:    Development (dev)
Tags:        java
Source:      github
Strategy:    archive
```

The keys of the module's source and strategy follow, under their `module.conf` names (see [`schema.md`](schema.md)).

`--porcelain` prints one `id<TAB>key<TAB>value` row per value, with the keys as in `module.conf`. A repeatable key
gives one row per value, and an absent key gives none.

A module with questions has a line such as `Questions: CHANNEL (choice), PORT (number)`, and one
`id<TAB>QUESTION<TAB>name` row per question in `--porcelain`. Reading them needs `jq`.

The last line is the installed state:

| Line | Meaning |
|---|---|
| `Installed: no` | Not installed by `mp` |
| `Installed: yes (3.3.0, 2026-12-22)` | Version and day of the install |
| `Installed: yes (3.3.0, latest 3.4.0, 2026-12-22)` | With `--latest`: the version that APT would install |
| `Installed: yes (3.4.0, recorded 3.3.0, 2026-12-22)` | The version changed without `mp`, for example by `apt upgrade`; also a warning |
| `Installed: yes (3.3.0, on hold, 2026-12-22)` | The module is on hold; see [`mp hold`](#mp-hold-and-mp-unhold) |

`--porcelain` ends with the row `INSTALLED` (`1` or `0`). For an installed module, `INSTALLED_VERSION` (now),
`RECORDED_VERSION` (at the last install by `mp`) and `INSTALLED_AT` follow when they are known, and `LATEST_VERSION`
with `--latest`. The last row is `HELD` (`1` or `0`), for a module that was installed with `mp`.

`--latest` looks up the version as [`mp outdated`](#mp-outdated) does. It adds nothing for a module that is not
installed.

## `mp outdated`

```
mp outdated [<id|alias>...] [--jobs <n>] [--porcelain]
```

Shows the installed and the latest version of the given modules, or of every module that was installed with `mp`. It
never asks, needs no `sudo` and changes nothing.

```
ID      INSTALLED           LATEST              STATE
docker  28.1.1              29.0.0              held
htop    3.3.0-4build1       3.3.0-4build1       up-to-date
vscode  1.106.0-1764000000  1.107.0-1765000000  outdated
```

| State | Meaning |
|---|---|
| `up-to-date` | There is no newer version |
| `outdated` | There is a newer version |
| `held` | There is a newer version, but the module is on [hold](#mp-hold-and-mp-unhold). A message names the command that ends the hold |
| `error` | The check failed; the message says why. The other modules are still checked |

- The latest version comes from the package lists that APT has on disk. When they are more than 7 days old, a warning
  says so; `sudo apt-get update` updates them.
- For a module from GitHub or GitLab, it is that of the latest release, and any version that differs from the recorded
  one is newer (D29). `--jobs` sets how many releases are looked up at the same time: 1 to 16, by default 6.
- For a module with several packages, the versions are those of the first outdated one.
- A module that is not installed is left out with a warning. So is one that is installed, but not by `mp`: the warning
  names `mp install --force`, which installs it with `mp`. Without arguments, a module that left the catalog is left out
  too.
- When the catalog now installs a module with another `STRATEGY`, its state is `error`: remove it and install it again.

`--porcelain` prints one tab-separated row per `outdated` module, without a header: `id`, `installed` and `latest`.

The exit status is 0 also when modules are outdated, and 1 when a check failed.

### Tokens

`mp` works without a token. GitHub then allows 60 requests per hour to its API for each IP address, and gitlab.com 500
per minute. `mp outdated` does not use the API of GitHub without a token (D114), so it does not count there.

| Variables, the first that is set and not empty | Sent only to |
|---|---|
| `MP_GITHUB_TOKEN`, `GITHUB_TOKEN` | `api.github.com` |
| `MP_GITLAB_TOKEN`, `GITLAB_TOKEN` | `gitlab.com/api/` |

A token needs no permission for public projects. `mp` never logs or stores it (D115).

## `mp plan`

```
mp plan <id|alias>... [--force] [--set <id>.<name>=<value>]... [--set-file <id>.<name>=<path>]... [--answers <file>]
        [--porcelain]
```

Shows what `mp install` would do with the same answers and `--force`. It never asks and changes nothing.

```
ID            ACTION   SOURCE  STRATEGY  ANSWERS
htop          skip     native  package   -
vscode        install  apt     package   CHANNEL=code
mysql-server  install  native  package   PORT=3306, DATA_DIR=?, ROOT_PASSWORD=***
```

| Action | Meaning |
|---|---|
| `install` | The module is not installed |
| `skip` | It is installed. Answers given for it are not used, which is a warning |
| `reinstall` | It is installed, and `--force` was given |

`?` is an answer that is still missing, and `***` a secret. [`answers.md`](answers.md) explains where answers come from.

`--porcelain` prints one tab-separated row per module without a header. The columns are `id`, `action`, `source`,
`strategy` and `answers`: one JSON object, or `-` when there are none. Its values have the JSON type of the question, as
in `mp questions --json`; a missing answer is `null` and a secret is `"***"`:

```json
{"CUSTOM_PORT":true,"PORT":3307,"TOOLS":["shell"],"DATA_DIR":null,"ROOT_PASSWORD":"***"}
```

A release is not looked up, so a missing file, `aria2c` or `unzip` is found only by `mp install`.

## `mp questions`

```
mp questions <id|alias>... [--json] [--set <id>.<name>=<value>]... [--answers <file>]
```

Shows what installing the modules would ask, and the current default of each question: the answer from `--set` or
`--answers`, else the one recorded by the last install, else the default of the module. It never asks and changes
nothing.

```
ID            QUESTION     TYPE     DEFAULT  PROMPT
vscode        CHANNEL      choice   code     Which channel?
mysql-server  CUSTOM_PORT  confirm  0        Use a port other than 3306?
mysql-server  DATA_DIR     text     -        Data directory
```

A default is `-` when there is none, always for a `secret`; that of a `confirm` is `1` or `0`. Modules without questions
have no row.

`--set` may repeat, and wins over `--answers`; [`answers.md`](answers.md) has the rules and the format of the file.
`--set-file` is refused, because secrets are never shown.

`--json` prints one document. Each question is as in `questions.json` (see [`questions.md`](questions.md)), with the
choices that `choices.sh` prints and the current default in its JSON type:

```json
{
  "modules": [
    {
      "id": "vscode",
      "questions": [
        {
          "name": "CHANNEL",
          "type": "choice",
          "prompt": "Which channel?",
          "choices": [
            { "value": "code", "label": "Stable (recommended)" },
            { "value": "code-insiders", "label": "Insiders" }
          ],
          "default": "code"
        }
      ]
    }
  ]
}
```

- `when` is included and not evaluated, so a frontend can show and hide questions as the user answers.
- A default that `choices.sh` no longer lists is left out, with a warning.
- A module without questions has an empty list.
- `--json` runs `choices.sh`, which may use the network. The table does so only to check an answer from `--set` or
  `--answers`, so use `--json` to see which values are accepted.

## `mp remove`

```
mp remove <id|alias>... [-y] [--non-interactive] [--purge]
```

Removes what `mp install` recorded: the packages, the repository that `mp` added, and the install folder, links and menu
entry. Software that was not installed with `mp` is skipped with a warning.
What another installed module uses too stays, as `keep package`, `keep source` or `keep key`.

```
ID      ITEM          DETAIL
vscode  package       code
vscode  source        /etc/apt/sources.list.d/mp-vscode.sources
vscode  key           /etc/apt/keyrings/mp-vscode.gpg
mysql   package       mysql-community-server
mysql   keep package  mysql-common (used by mysql-tools)
mysql   hooks         post-remove.sh
-       also removed  phpmyadmin (depends on the packages above)
Remove? [y/N] y
...
ID      RESULT  DETAIL
vscode  OK      removed
mysql   OK      removed
```

| Option | Meaning |
|---|---|
| `-y`, `--yes` | Do not ask for the confirmation, also not for the word `PURGE` |
| `--non-interactive` | Do not ask anything. Needs `-y` |
| `--purge` | Also delete the configuration and data of the software. Asks for the word `PURGE` instead of yes or no |

- **Before the confirmation, one problem stops everything** (D90): a broken module or registry entry, packages that
  APT cannot remove, or a module on hold (D119). Fix it or leave the module out.
- **After it, a module that fails does not stop the others.** It stays recorded, and the last column names the step that
  failed. Run the same command again to finish; what is already done is no problem. The same goes after Ctrl-C, which
  ends the whole run with status 130.
- **A running program** is listed as `running` when it runs from an install folder, and the question is then
  `Programs are running. Remove anyway?` (D135). `-y` removes it with a warning. Programs of a package are not listed.
- **The whole install folder is deleted**, also the files that an upgrade keeps, such as your settings. The plan lists
  those as `your files`; copy them first when you need them.
- **Shared packages** stay until the last module that recorded them is removed.
- **A module that is no longer in the catalog** can be removed by its exact ID (D64). Its hooks are not available then.
- **A recorded link that points somewhere else by now** is not from `mp`, so it stays, with a warning.
- `sudo` is asked for once, after the confirmation, and only when a module uses APT or has a remove hook (D102). Do not
  run `mp` itself with `sudo`.

> **APT also removes packages that depend on the removed ones.** The plan lists them as `also removed`. Dependencies
> that nothing needs any more stay; `sudo apt-get autoremove` removes them (D96).

### `--purge`

Three things are deleted besides:

- the configuration files of the packages, as `apt-get purge` does, also those of the packages under `also removed`;
- the files in your home folder that belong to the module, shown as `purge` in the plan. Exactly those are deleted
  (D93);
- whatever the module's remove hooks delete outside the home folder, such as a database. The plan only names the hooks.

`--purge` works only together with the removal. After a plain `mp remove`, `mp` does not know the module any more:
install it again, then remove it with `--purge`.

## `mp upgrade`

```
mp upgrade [<id|alias>...] [-y] [--non-interactive]
```

Upgrades the given modules, or every module that was installed with `mp`, when [`mp outdated`](#mp-outdated) finds a
newer version. It shows the versions and starts after a confirmation.

```
ID      INSTALLED           LATEST
vscode  1.106.0-1764000000  1.107.0-1765000000
Upgrade? [y/N] y
...
ID      RESULT   DETAIL
docker  SKIPPED  on hold
vscode  OK       1.107.0-1765000000
```

| Option | Meaning |
|---|---|
| `-y`, `--yes` | Do not ask for the confirmation |
| `--non-interactive` | Do not ask anything. Needs `-y` |

- **It never asks a question of a module** (D33). It uses the answers of the last install, or the default of a question
  that was added since. When there is neither, or an answer is not valid any more, the module has a problem, and
  `mp install --force` asks again.
- **Old package lists are updated first**, when they are more than 7 days old (D120). `sudo` is then asked for before
  the confirmation, otherwise after it, and only when a module uses APT or has an install hook (D102).
- **A problem before the confirmation** stops everything when modules are named. Without arguments, that module is
  `FAILED` and the others are upgraded (D99). Problems are a failed check, a missing answer and, for a named module,
  that it is not installed.
- **After it, a module that fails does not stop the others.** The last column names the step that failed. When it is
  `post-install.sh`, the message says how to run the hook again: `mp install --force` for `STRATEGY=package`, whose new
  version is installed already, else the next `mp upgrade`. A module with an install folder has its old version back
  then.
- **A running `STRATEGY=archive` program stops its upgrade** (D133), because it may still open its old files. The error
  names the processes: close them and try again. Some modules allow it, such as a program that is a single file (D134).
  A program that the Java or Python of the system runs is not noticed.
- **A running `STRATEGY=binary` program does not stop the upgrade.** The next start uses the new version.
- **The command of a `STRATEGY=venv` module is missing until `pip` is done** (D157). An application that runs meanwhile
  does not stop the upgrade, but may fail when it loads another file. When the new version needs a newer Python, `pip`
  says so and the old version stays.
- **A running application of a `STRATEGY=git` module** does not stop the upgrade either, and may fail in the same way.
- A module on [hold](#mp-hold-and-mp-unhold) is skipped; a message names the command that ends the hold.
- It upgrades the packages that are installed, from the repository that is configured. When the catalog has another
  package or repository now, `mp install --force` installs it.
- When the recorded version is not the installed one, such as after `apt upgrade`, `mp upgrade` corrects it (D122). That
  includes a `STRATEGY=deb` module whose package brings its own APT source, once APT has installed the latest release
  (D170). Until then, `mp info` shows the old version. A `deb` module with a `post-install.sh` is upgraded instead, so
  that the hook runs for the new version.
- **Ctrl-C** ends the whole run with status 130. A message names `mp install --force` when `post-install.sh` of the
  current `STRATEGY=package` module may have to run again.

As in `mp install`, `--non-interactive` covers only the questions of `mp`: the packages may still ask (D82).

The exit status is 0 when nothing is outdated, and 1 when a module failed or the confirmation is refused.

## Exit status

| Status | `mp list` | `mp info` | `mp questions`, `mp plan` |
|---|---|---|---|
| 0 | Success | Every module asked for was shown | Every module asked for was read |
| 1 | A module of the catalog is invalid or `--installed` cannot check one (the others are still listed), or a catalog folder is wrong | A module asked for is invalid (the others are still shown), its category file is broken, its installed state cannot be found out, or a catalog folder is wrong | A module asked for has an error (the others are still shown), an answer cannot be checked (nothing is shown), `jq` is missing, or a catalog folder is wrong |
| 2 | Usage error or unknown category | Usage error, or a module that is not found (nothing is shown) | Usage error, a wrong answer, or a module that is not found (nothing is shown) |

The commands that change something have their own:

| Status | `mp install`, `mp upgrade`, `mp remove`, `mp hold`, `mp unhold` |
|---|---|
| 0 | Every module was changed as asked, or there was nothing to do |
| 1 | A module failed, before or after the confirmation; the confirmation was refused or a prompt cancelled; `mp` runs as root, another run is in progress, or `sudo` was refused |
| 2 | Usage error, a wrong or missing answer, a module that is not found, or a confirmation without a terminal and without `-y` |
| 130 | Ctrl-C |

Errors go to stderr. `mp info`, `mp questions` and `mp plan` also log other invalid modules of the catalog, without
changing their exit status.
