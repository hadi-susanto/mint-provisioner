# cmd

One script per `mp` command. The `mp` entrypoint `exec`s `cmd/main.sh`, which routes each command explicitly
(`exec bash "$MP_CMD/<command>.sh"`); a path is never built from user input.

| Script | Command |
|---|---|
| `main.sh` | Router: picks the command, handles `help`, `-h`/`--help` |
| `help.sh` | All help text |
| `install.sh`, `plan.sh` | Install modules; show what `install` would do |
| `remove.sh` | Remove what the registry recorded (`--purge`) |
| `outdated.sh`, `upgrade.sh` | Compare versions; upgrade outdated modules |
| `list.sh`, `info.sh` | Read-only listings, with `--porcelain` |
| `questions.sh` | Questions `install` would ask, with `--json` |
| `doctor.sh` | Environment checks |
| `self-update.sh` | `git pull --ff-only` on the `mp` clone |
| `complete.sh` | Hidden `__complete`, used by `completion/` |

Each script follows `__parse_args` → help → `__validate_options` → work, ends with `main "$@"`, and returns 0
(success), 1 (failure) or 2 (usage error, module not found, or a confirmation needed without a terminal and `-y`).
Reusable logic belongs in `lib/`, not here.
