# 03d: GitHub and GitLab Releases

Status: Implemented. Branch: `v2/03d-releases`. Depends on 03a and 03c.

## Goal

Find the latest release of a GitHub or GitLab project, its asset for this machine (amd64 or arm64) and its checksum, and
look up many modules in parallel for `mp outdated`.

## Scope

In scope:

- `lib/fetch/`: `http.sh`, `github.sh`, `gitlab.sh`, and `checksum.sh` with `checksum_from_sums`. That is one library
  more than a part should add, but `source_resolve` cannot be tested without it.
- `source.sh`: `source_resolve`, `source_latest` for both sources, and the workers behind `source_find_states`;
  `source_check` accepts both sources.
- `system.sh`: `system_architecture`, also used by `apt-repo.sh`, which asks `dpkg` itself until now.
- `schema.sh`: the optional keys `ASSET_ARM64` and `SHA256_ASSET_ARM64` for both sources (D125); `module.sh`: the format
  of `REPOSITORY`; `questions.sh`: `{VERSION}` in both keys; `docs/schema.md`.
- `mp outdated --jobs N`, also in `cmd/help.sh`; the tokens and `--jobs` in `docs/commands.md`.
- `cmd/outdated.sh`, `cmd/upgrade.sh`, `cmd/info.sh`: `source_cleanup` in the `EXIT` trap; `cmd/info.sh` also gets the
  `INT` trap that the other two have.
- `tests/lib/harness.sh`, `tests/mocks/mock`, `tests/README.md`: see "Tests".

Out of scope: `plan_build --resolve`, because every strategy that can use these sources is refused until 03e;
downloading and installing the asset (03e); assets of private repositories; architectures other than amd64 and arm64.

## Design

### Text and API fetches: `http.sh`

- `http_get <url> <result_name>`: `curl -fsSLi --connect-timeout 10 --max-time 20 --retry 2 --retry-max-time 30`, body
  into the variable. `--max-time` limits each attempt, so a server that stops answering holds a worker for less than a
  minute.
- `-i` puts the headers of every reply, redirects included, before the body, and prints them also when `-f` fails.
  `http_get` cuts them off and reads the status and the limit from the last block. It needs no temporary file, and no
  `-w '%header{}'`, which the `curl` 7.81 of Ubuntu 22.04 does not have.
- `http_redirect <url> <result_name>`: the URL that a page redirects to, without following it; same limits.
- `http_get_json <url> <jq_filter> <result_name>`: one `curl` plus one `jq` call.
- A missing `curl` is an error that names the command to install it (D37).

### Tokens

| Host | Variables, the first that is set and not empty | Without a token |
|---|---|---|
| `api.github.com` | `MP_GITHUB_TOKEN`, `GITHUB_TOKEN` | 60 requests per hour for each IP address |
| `gitlab.com`, only paths under `/api/` | `MP_GITLAB_TOKEN`, `GITLAB_TOKEN` | 500 requests per minute for each IP address |

- A token that is set is used for every request to its API, and never sent to another host (D115).
- Both go into the header `Authorization: Bearer <token>`. GitLab also takes `PRIVATE-TOKEN`, but `curl -L` would send
  that header on to another host after a redirect.
- `curl` reads the header from a file descriptor (`-H @<path>`): as an argument, the token would show in `ps`.
- HTTP 401 is an error that names the variable the token came from. The request is not repeated without the token.
- HTTP 403 and 429 log the time when the limit ends, when the reply holds it (`x-ratelimit-reset` with
  `x-ratelimit-remaining: 0` for GitHub, `ratelimit-reset` for GitLab, else `retry-after`). Without a token, they also
  name the `MP_` variable to set.

### Releases: `github.sh`, `gitlab.sh`

- `github_latest_release <repo> <result_name>`: `GET /repos/<repo>/releases/latest`. Fills `TAG`, `VERSION` (tag without
  the `v` in front of a digit), and the asset list (name, URL, `digest`). Any other prefix stays: `rust-v0.180.0` is the
  version of `openai/codex`, which is still compared correctly.
- `github_latest_version <repo> <result_name>`: the version alone, for `mp outdated` (D114).
  - With a token, from `GET /repos/<repo>/releases/latest`.
  - Without one, from the redirect of `https://github.com/<repo>/releases/latest` to `/releases/tag/<tag>`, which does
    not count against the API limit. The tag is everything after `/releases/tag/`, percent-decoded, because it may hold
    a `/`. A renamed repository first redirects to its new name; at most 3 such steps are followed. A redirect to
    `/releases` means that there is no release, which is an error.
- `gitlab_latest_release <project> <result_name>`: `GET /api/v4/projects/<url-encoded>/releases/permalink/latest`, asset
  links. The URL of an asset is its `direct_asset_url`, and its name the last part of that, percent-decoded: the `name`
  of a link is free text, and the last part of `url` may be encoded (`glab_1%2E141%2E0_linux_armv6%2Etar%2Egz`).
- `ASSET` is a Bash glob matched against asset names, and may contain `{VERSION}`; exactly one asset must match,
  otherwise the module fails listing the candidates (D27). `ASSET_ARM64`, `SHA256_ASSET`, `SHA256_ASSET_ARM64` and
  `ASSET_EXTRA` (repeatable, GitHub only) work the same way.
- `REPOSITORY` is `<owner>/<name>` for GitHub and `<group>/[<subgroup>/...]<project>` for GitLab, of letters, digits,
  `.`, `_` and `-`. `module_load` refuses anything else, so also a placeholder: `mp outdated` looks up the repository
  without resolving answers.

### Architecture (D125)

`system_architecture <result_name>` fills `dpkg --print-architecture`, asked once per run, and returns 1 when that fails
(logged). `source_resolve` picks the asset by it:

| Architecture | Asset | Sums file |
|---|---|---|
| `amd64` | `ASSET` | `SHA256_ASSET` |
| `arm64` | `ASSET_ARM64`; without it, the module fails with `[<id>] is not available for arm64` | `SHA256_ASSET_ARM64`, else `SHA256_ASSET` |
| Any other | The module fails with the same message | |

- `ASSET` stays required and always means amd64. There is no fallback to it on another architecture.
- Most projects list the files of every architecture in one sums file, so `SHA256_ASSET` is enough. `SHA256_ASSET_ARM64`
  is for a project with a sums file for each asset. The fallback is safe: a file that does not list the arm64 asset
  fails the module.
- `ASSET_EXTRA` is the same for both architectures. It gets its own arm64 key once a module needs it.
- Nothing else looks at the architecture: `mp list`, `mp info`, `mp plan` and `mp outdated` show such a module as any
  other, and only `mp install` and `mp upgrade` fail, before the confirmation (03e).
- APT sources need no key: APT picks the architecture itself.

### Parallel lookups in `source_find_states`

Loading, detection and APT stay in the main process (03a). Then the modules with a network source go to workers, which
call `source_latest <id> <config_name> <registry_name> <result_name>`: it fills the latest version, or returns 1 when it
cannot be found (logged). Later sources (04) only add a line to its `case`. `source_find_states` gets the option
`--jobs <n>`; callers and result arrays do not change.

- `N` workers (1–16, default 6), but never more than there are modules, over a `flock`-guarded queue counter in a
  `mktemp -d` work directory. Each worker writes `result.<index>` and `log.<index>`; the main process reads them in
  input order, so the logs of two modules never mix (D32). A missing result is the state `error`.
- Workers start in the background, where Bash ignores Ctrl-C, so the main process must stop them. `source_cleanup` stops
  the workers and deletes the directory. Every command that calls `source_find_states` calls it from its `EXIT` trap,
  and has `trap 'exit 130' INT`. A `curl` that is still running ends by its time limit.
- A worker first calls `lock_release_child`. `mp upgrade` already holds the lock here when it updated the package lists
  (D120), and a `curl` that outlives the run would keep it for the next one.
- A worker never calls `hook_env` (03a).
- When stderr is a terminal, one line shows the progress (`checking versions: 12/60`) and is cleared at the end. Workers
  report each finished module through one pipe, and only the main process draws.

`mp outdated --jobs N` passes the number on; any other value than 1 to 16 is exit 2. `mp upgrade` uses the
default. `mp info --latest` looks up one module at a time (03a), so it needs only one worker.

### Resolving: `source_resolve <id> <config_name> <release_name>`

Fills these keys for a source that downloads files. Every later step uses only them, so 04a can add other sources
without changing them. For an APT source it does nothing.

| Key | Holds |
|---|---|
| `VERSION` | The release version |
| `URL`, `FILE`, `SHA256` | The asset, its file name, and its checksum or nothing |
| `EXTRA_URL`, `EXTRA_FILE`, `EXTRA_SHA256` | The same for the extra files, newline-joined in the same order; the line of a file without a checksum is empty |

- The name is a key of its own, because a URL need not end with it, and the extension decides how 03g extracts the file.
  A name that is `.` or `..`, or holds a `/` or a control character is an error, because it becomes a path.
- Checksum of each file, in order: its `digest` (`sha256:…`, GitHub), its line in the sums file, else
  none, with the warning `no checksum published` (D28).
- A module that sets a sums file for this architecture promises a checksum. When that file is needed, but is missing,
  cannot be read or does not list the asset, the module fails, as in v1. An extra file that it does not list is only a
  warning.
- `checksum_from_sums <sums_text> <asset_name> <result_name>`: finds the line of an asset in the text of a
  `SHA256SUMS`-style file. A text that is only one checksum, without a name, belongs to the asset: many files made for a
  single asset look like that. Returns 1 when there is none.

03e calls `source_resolve` in `mp install` and `mp upgrade`, before the confirmation (D101).

`mp outdated` does not look at the assets, so it cannot tell that a new release has none that matches; `mp upgrade`
does, before it changes anything.

`source_find_states` compares the release `VERSION` with the recorded one (D29).

## Tests

`curl` replies come from `tests/fixtures/http/`, as `curl -i` prints them, with headers. The new harness helper
`mock_http <url> <status> <fixture>` gives one to every call for that URL, with the exit status of `curl`, and
`mock_redirect <url> <target>` does the same for `http_redirect`. The mock `curl` also writes the content of
each `-H @<path>` with the URL to `$MOCK_HEADERS`, because `$MOCK_LOG` shows only the path. No strategy for these
sources exists before 03e, so the fixture modules of `test_source.sh` and `test_outdated.sh` are found by an
`installed.sh`.

| File | Covers |
|---|---|
| `test_http.sh` | Each token only for its own API; `MP_` variable first, an empty one ignored; never logged and never in the arguments of `curl`; 401 names the variable; 403 and 429 with and without a token, and with and without the time; headers of several replies cut off; time limits; redirect not followed |
| `test_github.sh`, `test_gitlab.sh` | Latest release parsing, digest. GitHub version from the redirect without a token and from the API with one; tag with `/` and `%2F`; renamed repository; no release; not found. GitLab: encoded names, and a link whose `name` is another text |
| `test_checksum.sh` | A listed and a missing asset; names with `*` or a folder in front; a checksum without a name, and several of them |
| `test_system.sh` | `system_architecture`: asked once, a failing `dpkg` |
| `test_schema.sh`, `test_module.sh`, `test_questions.sh` | New cases: `ASSET_ARM64` and `SHA256_ASSET_ARM64` for both sources only, with `{VERSION}`; valid and invalid `REPOSITORY`, also with a placeholder |
| `test_source.sh` | New cases: both sources, inequality rule, missing `VERSION`, nothing to resolve for APT; `source_resolve` on amd64, on arm64 with and without `ASSET_ARM64`, and on another architecture; `ASSET` globs with `{VERSION}`, zero or several matches; file names that are refused; checksum from the digest, from the sums file, none; sums file missing or without the asset; on arm64 with its own sums file and with the shared one; extra files; workers: input order, logs kept apart, more workers than modules, a worker that dies, APT and network modules together, directory and workers gone after Ctrl-C, the same for `mp info` and `mp upgrade` in their own tests, lock free again while a `curl` still runs, no progress line without a terminal; `HOLD=1` (03c): `held` with a newer version, `up-to-date` without one |
| `test_outdated.sh` | New cases: `--jobs`, and values out of range |
| `test_info.sh` | New case: `--latest` for a release; nothing left after Ctrl-C |

## Decisions

- **D25:** Superseded by D115. `GITHUB_TOKEN` is the only credential `mp` reads, sent only to api.github.com, never
  logged and never passed as an argument.
- **D27:** `ASSET` is a glob that must match exactly one asset; `{VERSION}` may appear in it.
- **D28:** Checksum source order: GitHub `digest`, then `SHA256_ASSET`, then a warning. A missing checksum does not
  block an install, because many projects publish none. A `SHA256_ASSET` that does not give one does: the author of the
  module relied on it, so something changed.
- **D32:** Network lookups of `mp outdated` keep v1's parallel worker design (`--jobs N`, default 6), with a maximum of
  16 instead of 9. For 24 GitHub lookups: 17.1 s one by one, 3.1 s with 6 workers, 2.7 s with 9, 1.8 s with 16. One
  `curl --parallel` took 1.5 s, but cannot run `resolve.sh` or `git ls-remote`, so it would be a second mechanism.
- **D114:** Without a token, `mp outdated` finds GitHub versions through the redirect of the release page. The API
  allows 60 requests per hour, and v1 already has 60 modules that check GitHub, so one run could use up the limit and
  `mp upgrade` would fail. ETags do not help: a 304 reply counts too when there is no token. The asset is not checked,
  which is acceptable because its name rarely changes between releases, and a change needs an edit of the module anyway.
- **D115:** `mp` reads two credentials, for GitHub and GitLab: `MP_GITHUB_TOKEN` or `GITHUB_TOKEN`, and
  `MP_GITLAB_TOKEN` or `GITLAB_TOKEN`. The `MP_` variable wins, so a user can give `mp` another token than other tools.
  Each is used whenever it is set, sent only to the API of its own host, never logged and never passed as an argument.
- **D125:** arm64 is supported through the optional key `ASSET_ARM64`, and a module without it fails there. A
  placeholder `{ARCH}` cannot work, because projects name the architectures differently: `amd64`/`arm64` (`yq`),
  `x86_64`/`aarch64` (`dust`), `x64`/`arm64` (`mise`), `x86_64`/`arm64` (`lazygit`). Of 25 GitHub projects in the v1
  catalog, at least 18 publish arm64 files. An error is simpler than hiding such modules, and never installs a program
  that cannot run.

## Design changes

Applied to `docs/v2-design.md`: `ASSET` may contain `{VERSION}`; `mp outdated` with 1–16 workers, for network sources
only (D32); a section on the tokens (D115); the release page as the version source of `github` without a token (D114);
`ASSET_ARM64` and `SHA256_ASSET_ARM64` in the table of sources, and the open question on architectures goes (D125); no
placeholder in `REPOSITORY`.

## Open questions

None.
