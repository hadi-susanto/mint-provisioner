# modules

The software catalog. One folder per module; the folder name is the module ID (lowercase letters, digits and `-`).
The layout is flat: a module's category is its `CATEGORY` field, naming a file in [`categories/`](../categories/README.md).

```
modules/
  <id>/
    module.conf          required: metadata, SOURCE, STRATEGY (KEY=value, parsed in pure Bash)
    questions.json       optional: questions, read with jq
    NOTES.md             optional: extra text for the generated catalog page
    resolve.sh           optional hooks, see docs/hooks.md
    choices.sh
    installed.sh
    pre-install.sh  post-install.sh
    pre-remove.sh   post-remove.sh
    install.sh  upgrade.sh  remove.sh     STRATEGY=script only
    lib.sh               optional helpers used only by this module's hooks
```

A folder without a `module.conf` is not a module, and `mp` ignores it. Git leaves such a folder behind when an update
deletes a module whose folder holds untracked files.

`module.conf` is parsed as data (never sourced). Its keys depend on `SOURCE` and `STRATEGY`; the full list is in
`docs/v2-design.md`. Most modules need no hook at all.

After adding, moving or describing a module, run `tools/gen-catalog`; `tests/run.sh` checks every module against the
contract and fails when the catalog is stale.
