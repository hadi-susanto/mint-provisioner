# 04a: External Sources

Status: Implemented. Branch: `v2/04a-external`. Depends on 03g.

## Goal

Install vendor downloads that are not on GitHub or GitLab, through a module's `resolve.sh` or a shared resolver
(JetBrains, HashiCorp).

## Scope

In scope:

- `SOURCE=external` in `dispatch/source.sh`, for `mp install`, `mp upgrade`, `mp outdated` and `mp info`.
- `lib/vendor/jetbrains.sh`, `lib/vendor/hashicorp.sh`, and `lib/vendor/resolve-hook.sh`, which runs `resolve.sh`.
- `checksum.sh`: SHA512.
- `schema.sh`, `module.sh` and `questions.sh`: the checks of `RESOLVER` and `PRODUCT`; `PRODUCT_CODE` (D144) and
  `RELEASE_TYPE` (D138) go.
- `hooks.sh`: `MP_ARCH`, and `resolve` as a value of `MP_ACTION`.
- `docs/hooks.md`, `docs/schema.md`, `lib/README.md`, `tests/README.md`.
- Test harness: `dpkg --print-architecture` answers `amd64` without a `mock_reply`, because every hook needs it now.

Out of scope: the modules that use it (05d); EAP versions of JetBrains (D138); a second download (D139); a strategy for
either vendor (D142).

## Design

A shared resolver and `resolve.sh` both fill one array, the release. `source_latest` takes its `VERSION`, and
`source_resolve` turns the rest into `SOURCE_RELEASE`, so downloads, strategies and commands need no change. A failure
is found before the confirmation (D89, D101).

| Key of the release | Filled by | Meaning |
|---|---|---|
| `VERSION`, `URL` | Both | Required |
| `SHA256` or `SHA512` | `resolve.sh` | The checksum. At most one of them; without one, the warning `no checksum published` (D28) |
| `SUMS_URL` | Shared resolvers | The file that has the checksum. Only `source_resolve` reads it, so a version check costs one request for each module. A missing checksum there fails the module, as with `SHA256_ASSET` |

`source_resolve` checks what comes from the network:

- `VERSION` starts with a letter or digit and has only letters, digits, `.`, `_`, `+`, `~` and `-`. It becomes a folder
  in the cache.
- `URL` and `SUMS_URL` start with `https://` and have no whitespace.
- `SHA256` has 64 hexadecimal digits and `SHA512` 128; uppercase becomes lowercase.
- `FILE` is the last part of the URL, without a query and percent-decoded (`http_file_name`), and has to be a file name,
  by the check that `__source_match_asset` has already. `strategy_check_file` then checks it. For `archive`, a `.zip`
  file needs a name that ends in `.zip`; any other needs no extension, such as `linux64` of `postman` or `download` of a
  file on SourceForge (D136).

The keys `SHA256` and `EXTRA_SHA256` of `SOURCE_RELEASE` become `CHECKSUM` and `EXTRA_CHECKSUM`. `checksum_verify` finds
the algorithm by the length: 64 digits are SHA256, 128 are SHA512 (D140).

### `resolve.sh`

- It runs with the hook environment, `MP_ACTION=resolve` and a time limit of 60 seconds. That is more than `http_get`
  takes at most for a server that does not answer, so its error shows instead of a general one. A hook may source
  `$MP_LIB/fetch/http.sh`.
- `MP_ARCH` is the text of `system_architecture` (03d), such as `amd64`. `hook_env` sets it for every hook, because
  `install.sh` (04b) and others may need it too. A `resolve.sh` without a file for it fails, with a message on stderr
  (D125).
- Stdout goes to a file in `MP_WORK_DIR`, which `conf_read` parses as data (D34): `VERSION`, `URL`, and `SHA256` or
  `SHA512`. Any other line is an error; messages belong on stderr.
- `URL` names the file of exactly this `VERSION`, never a "latest" address: its file could change between the lookup and
  the download, and `mp` would record the wrong version.
- It gets no answers, like `installed.sh` (D74): a version check runs without them.
- It is read-only: no writes outside `MP_WORK_DIR`, no sudo. It does not count as a hook that needs sudo (D102).
- For a version check it runs in a worker (03d). `source_find_states` calls `hook_env` for these modules before it
  starts the workers, so the `EXIT` trap of the command deletes their folders; the call in the worker then finds the
  folder. A module for which that call fails gets the state `error`, and the others go on. After Ctrl-C a `resolve.sh`
  can go on until its time limit, like a `curl` of another source.

```bash
#!/usr/bin/env bash
# resolve.sh of kubectl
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

### `RESOLVER`

Each library has one function with one request: `<resolver>_latest_release <id> <product> <architecture> <result_name>`.

| `RESOLVER` | `PRODUCT` | Request | Taken from the reply |
|---|---|---|---|
| `jetbrains` | Product code, such as `IIU` or `PCP` | `data.services.jetbrains.com/products/releases?code=<code>&latest=true&type=release` | `version`; `link` and `checksumLink` of the download `linux`, or `linuxARM64` on arm64 |
| `hashicorp` | Name, such as `vault` | `api.releases.hashicorp.com/v1/releases/<product>?license_class=oss&limit=20` | The highest version that is no prerelease (D143): `version`; the `url` of the build with `os` `linux` and `arch` `amd64` or `arm64`; `url_shasums` |

- A product without a download for this architecture fails like a release without `ASSET_ARM64` (D125).
- JetBrains answers an unknown code with `{}` and status 200, which is an error here. It answers some other codes
  under its own one, such as `IU`, the code in `product-info.json` of IntelliJ IDEA, as `IIU`. The resolver takes the
  only product of the reply, so both work.
- JetBrains products use `STRATEGY=archive` with `ARCHIVE_ROOT="*"`, `BIN="bin/<launcher>"`, such as `bin/idea`, and the
  desktop keys: the icon `bin/<launcher>.svg` and the window class `jetbrains-<launcher>`. The launcher is the program
  itself, as in v1, not the `.sh` file. `product-info.json` in the archive has all three; checked for IntelliJ IDEA,
  GoLand and WebStorm 2026.3.
- HashiCorp products use `STRATEGY=archive`. One that is only a command, such as `terraform`, has `BIN="<product>"`.
  `consul` and `vault` link to a wrapper that their `post-install.sh` writes, so they have no `BIN` and need
  `mp_record_link` (04b).
- The folders of JetBrains in the home folder (`~/.config/JetBrains/<Product><version>` and others) are `PURGE_PATH`
  globs of each module, not a part of the resolver.

### Checks when a module is loaded

`module_load` refuses:

- a `RESOLVER` that is not known;
- a `RESOLVER` without `PRODUCT`, and `PRODUCT` without a `RESOLVER`.

`PRODUCT` cannot have a placeholder, because a version check runs without the answers. `questions_check_placeholders`
refuses it, as for `NAME`. Its value is not checked further (D144).

`module_load` reads only `module.conf`, so the files are checked as for `choices.sh`. The contract tests refuse
`SOURCE=external` with both a `RESOLVER` and a `resolve.sh` or with neither, and a `resolve.sh` with any other `SOURCE`.
A module with neither also fails in `source_resolve`, before the confirmation.

## Tests

| File | Covers |
|---|---|
| `test_resolve_hook.sh` | Output parsing; a missing key, an extra line, both checksums; failure; time limit; `MP_ARCH`; no answers |
| `test_jetbrains.sh`, `test_hashicorp.sh` | Fixture replies: URL and checksum file on amd64 and arm64, no arm64 download, an unknown product; for HashiCorp a newer fix of an older line, a prerelease, and `1.10.0` above `1.9.0` |
| `test_checksum.sh` | New cases: SHA512, right and wrong |
| `test_source.sh` | New cases: install and version check with a resolver and with `resolve.sh`; a version check does not read the checksum file; a missing checksum in it; a bad `VERSION`, `URL` and file name; the folder of a worker is gone afterwards and after Ctrl-C. Changed cases: `external` is supported |
| `test_schema.sh`, `test_module.sh` | New cases: each check of `module_load`. Changed cases: `RELEASE_TYPE` is gone |
| `test_install.sh`, `test_upgrade.sh`, `test_outdated.sh` | New case: an `external` module; no sudo for `resolve.sh` |
| `test_contract.sh` | New cases: `RESOLVER` and `resolve.sh`, both, neither, and with another source; every `resolve.sh` runs with the replies in `tests/fixtures/resolve/<id>.conf`, on amd64, and writes nothing outside `MP_WORK_DIR` |
| `test_harness.sh` | New case: the default reply of `dpkg --print-architecture` |

## Decisions

- **D34:** `resolve.sh` output is parsed as data with the same parser as `module.conf`; it is never sourced.
- **D35:** Vendor resolvers are libraries with one function that fills the same release as `resolve.sh`, so the install
  path is identical for both.
- **D138:** No EAP versions of JetBrains. No v1 module has them, and the API gives an EAP build the version of its
  release: on 2026-12-31, `eap` offered build 263.9005.22 of IntelliJ IDEA and `release` 263.9005.84, both as 2026.3.2.
  `mp outdated` compares versions, so it would miss new builds.
- **D139:** `resolve.sh` names one file. No module of v1 needs a second one: `oh-my-posh`, the only candidate, uses
  `STRATEGY=script` (D131). `EXTRA_URL` can be added with the first module that needs it.
- **D140:** `mp` verifies SHA512 too. Apache publishes no SHA256 for `kafka` and `apache-maven`, and v1 checks SHA512
  for `kafka`.
- **D141:** `resolve.sh` prints no keys of a strategy, such as `ARCHIVE_ROOT`. `*` already hides a folder with the
  version in its name, and a layout that changed fails in the staging folder, with the old version untouched (03g).
- **D142:** JetBrains and HashiCorp get a resolver, not a strategy. Only the lookup is special; staging, undo, links,
  the menu entry and the check for a running program are those of `archive`. A strategy would have to repeat or wrap
  them, and would save about six lines of data in each of ten JetBrains modules. What is special about `consul` and
  `vault` (configuration, wrappers, `setcap`) differs between the two, so it belongs in their hooks.
- **D143:** The HashiCorp resolver compares versions itself instead of asking for `latest`. HashiCorp still fixes older
  lines (`terraform` 1.16.7 came after 1.17.0), it is not confirmed which one `latest` gives then, and by D29 `mp
  upgrade` would offer the older one.
- **D144:** Every resolver has the same key, `PRODUCT`, and `mp` does not check its form. A module has one resolver, so
  two keys would only need a rule for which one belongs to which. The catalog is reviewed, and a check of the form would
  not find a wrong name.

## Design changes

Applied:

- To `docs/v2-design.md`: `RELEASE_TYPE`, `PRODUCT_CODE` and `EXTRA_URL` go; `SHA512`; the time limit of
  `resolve.sh` is 60 seconds instead of 10; `MP_ARCH`; `resolve.sh` gets no answers.
- To `CLAUDE.md`: "`mp` verifies SHA256 itself" becomes SHA256 and SHA512.

## Open questions

None.
