# tools

Developer tools. They are not part of `mp` and are never run by users.

| Tool | Purpose |
|---|---|
| `gen-catalog` | Reads `categories/*.conf` and every `module.conf`, writes `docs/catalog/` (one page per category: icon, name, description, then its modules). `--check` exits 1 when the committed catalog is stale. |
| `shellcheck-all` | Runs `shellcheck -x` on every Bash file (`*.sh` and Bash shebangs, tracked or new), one process per CPU core. |
| `check` | Runs `shellcheck-all`, then `tests/run.sh`, stopping at the first failure. The single developer check; CI runs it with the pinned ShellCheck version. |
