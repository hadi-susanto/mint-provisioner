# Mint Provisioner v2

`mp` installs, upgrades and removes software on Linux Mint and Ubuntu from a catalog of modules.

> **Status:** v2 is a rewrite in progress on the `main-v2` branch and is not usable yet. v1 lives on `main`.
> The design is in [docs/v2-design.md](docs/v2-design.md).

```bash
mp install vscode pycharm         # by module ID or alias
mp list --category ide            # browse a category
mp outdated && mp upgrade         # check and apply updates
mp remove vscode                  # remove what mp installed
```

## Repository layout

| Path | Purpose |
|---|---|
| `mp` | Entrypoint linked onto `PATH`; routes to `cmd/` |
| `install.sh` | `curl \| bash` installer for `mp` itself |
| [`cmd/`](cmd/README.md) | One script per command |
| [`lib/`](lib/README.md) | Libraries: `core`, `fetch`, `pkg`, `integrate`, `strategy`, `vendor`, `dispatch` |
| [`categories/`](categories/README.md) | One `<id>.conf` per category: name, description, icon |
| [`modules/`](modules/README.md) | The catalog: one folder per module, `module.conf` plus optional hooks |
| [`ui/`](ui/README.md) | `mp-ui`, an optional whiptail frontend over `mp` |
| [`tools/`](tools/README.md) | Developer tools such as the catalog generator |
| [`tests/`](tests/README.md) | Test runner, sandbox harness, mocks, fixtures |
| [`completion/`](completion/README.md) | bash and zsh completion |
| [`docs/`](docs/README.md) | Design, user docs, generated catalog |
| `AGENTS.md`, `CLAUDE.md` | Coding rules and contributor/agent context |
