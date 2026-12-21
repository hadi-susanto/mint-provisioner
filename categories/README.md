# categories

One file per category. The file name without `.conf` is the category ID that a module names in its `CATEGORY` key
(lowercase letters, digits and `-`). Files are `KEY=value`, parsed as data like `module.conf`.

```ini
# categories/ide.conf
NAME="IDEs and editors"
DESCRIPTION="Integrated development environments and code editors."
ICON="🧑‍💻"
```

| Key | Required | Used by |
|---|---|---|
| `NAME` | yes | `mp list`, catalog headings |
| `DESCRIPTION` | yes | `mp list --category`, the category's catalog page |
| `ICON` | no | One emoji before the name in the generated catalog |

`tools/gen-catalog` builds `docs/catalog/<id>.md` from this file (icon, name, description) and appends every module
whose `CATEGORY` is this ID. Every module's category must have a file here, and every file must be used by at least
one module; `tests/run.sh` checks both.
