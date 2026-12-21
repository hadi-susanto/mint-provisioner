# ui

Optional frontends built on top of `mp`. They never source `lib/`; they read `mp ... --porcelain` and `mp questions --json` output and finish
by `exec`ing an `mp` command, so they can be removed without touching `mp`.

| File | Frontend |
|---|---|
| `mp-ui` | whiptail menus: command, modules (`mp list --porcelain`), questions (`mp questions --json`, read with `jq`), then `exec mp <command> -y --non-interactive --set ... <ids>` |
