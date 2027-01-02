#!/usr/bin/env bash
#
# Third-party APT repositories: a deb822 source file and a key, both named mp-<id> (D20), or mp-<APT_SOURCE_NAME> for
# modules that share them (D184). APT refuses every source when two have the same URL and suite but another key path, or
# when one file is malformed. So a repository that is already configured is looked up first (D84), and a change that APT
# cannot read is undone.

if [[ -n "${__MP_PKG_APT_REPO_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_PKG_APT_REPO_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/id.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/schema.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/system.sh"
# shellcheck source=/dev/null
source "$MP_LIB/pkg/apt.sh"

readonly __APT_REPO_SOURCES=/etc/apt/sources.list.d
readonly __APT_REPO_KEYS=/etc/apt/keyrings

##
# apt_repo_add <id> <config_name> <work_dir> <record_name>
#
# Adds the APT repository of a module, and notes that the package lists are stale. A repository that the user already
# has is used as it is, and nothing is written or recorded (D84). Modules with the same APT_SOURCE_NAME write and record
# the same files (D184); another module with the same repository gets a second source file with the same key path (D85).
# A failure leaves the system as it was.
#
# Parameters:
#   id             Module ID.
#   config_name    Associative array with REPO_KEY_URL, REPO_URL, REPO_SUITE and REPO_COMPONENT, without placeholders.
#                  APT_SOURCE_NAME, when set, names the files instead of the module ID. REPO_KEY_FINGERPRINT, when
#                  set, must be the fingerprint of the only key in the download.
#   work_dir       Work directory of the module, for temporary files and the copies apt_repo_undo needs.
#   record_name    Associative array that gets APT_SOURCE and APT_KEY.
#
# Returns:
#   1 when the repository cannot be added (logged).
#
# shellcheck disable=SC2034,SC2178 # record_ref fills the caller's array
apt_repo_add() {
    local module_id="$1"
    local -n config_ref="$2"
    local _work_dir="$3"
    local -n record_ref="$4"

    local _source="$__APT_REPO_SOURCES/mp-${config_ref[APT_SOURCE_NAME]:-$module_id}.sources"
    local _dir="$_work_dir/.apt-repo"
    local _problem
    local _is_known=0
    local repo_key=""
    local repo_used=0

    _problem="$(schema_component_problem "${config_ref[REPO_SUITE]}" "${config_ref[REPO_COMPONENT]:-}")"

    if [[ -n "$_problem" ]]; then
        log_error "[$module_id] $_problem"

        return 1
    fi

    apt_require "$module_id" curl gpg || return $?
    __apt_repo_find "$module_id" "$2" repo_key repo_used || return $?

    if (( repo_used )); then
        return 0
    fi

    if ! rm -rf -- "${_dir:?}" || ! mkdir -m 700 -- "$_dir"; then
        log_error "[$module_id] cannot create $_dir"

        return 1
    fi

    __apt_repo_fetch_key "$module_id" "$_dir" "${config_ref[REPO_KEY_URL]}" "${config_ref[REPO_KEY_FINGERPRINT]:-}" \
        || return $?
    __apt_repo_print_source "$2" "$repo_key" > "$_dir/new.sources" || return $?

    # Several modules with the same repository need only one update (D185).
    if apt_is_updated && __apt_repo_is_same "$_dir/new.gpg" "$repo_key" \
        && __apt_repo_is_same "$_dir/new.sources" "$_source"; then
        _is_known=1
    else
        apt_mark_stale
    fi

    # The key first: a source without its key is refused by APT.
    if (( ! _is_known )) && { ! __apt_repo_replace "$_dir" "$_dir/new.gpg" "$repo_key" \
        || ! __apt_repo_replace "$_dir" "$_dir/new.sources" "$_source" \
        || ! __apt_repo_readable; }; then
        log_error "[$module_id] cannot add the APT repository ${config_ref[REPO_URL]}"
        apt_repo_undo "$module_id" "$_work_dir"

        return 1
    fi

    record_ref[APT_SOURCE]="$_source"
    record_ref[APT_KEY]="$repo_key"
}

##
# apt_repo_check <id> <source_path>
#
# Checks after an update that APT downloaded the package lists of a source file. The status of apt-get update does not
# tell: it is 0 when a server cannot be reached, and an error when an unrelated source is broken (D86).
#
# Parameters:
#   id             Module ID, for errors.
#   source_path    Path of the source file, as recorded in APT_SOURCE.
#
# Returns:
#   1 when a list was not downloaded, or APT cannot read its sources (logged).
#
apt_repo_check() {
    local module_id="$1"
    local source_path="$2"

    local wanted
    local row
    local uri
    local suite
    local component
    local found=0
    local components=" "
    local -a needed=()
    local -a repo_rows=()

    wanted="$(__apt_repo_file_identity "$source_path")"
    read -r -a needed <<< "$(__apt_repo_field "$source_path" Components)"
    __apt_repo_list repo_rows || return $?

    # Not by file name: of two files with the same component, APT shows only one.
    for row in "${repo_rows[@]}"; do
        IFS='|' read -r uri suite component _ <<< "$row"

        if [[ "$(__apt_repo_identity "$uri" "$suite")" == "$wanted" ]]; then
            found=1
            components+="$component "
        fi
    done

    for component in "${needed[@]}"; do
        if [[ "$components" != *" $component "* ]]; then
            found=0
        fi
    done

    if (( ! found )); then
        log_error "[$module_id] APT did not download the package list of $source_path"

        return 1
    fi
}

##
# apt_repo_undo <id> <work_dir>
#
# Puts back what the last apt_repo_add of a module changed: deletes new files and restores replaced ones. Does nothing
# when it changed nothing, or when this was already undone.
#
# Parameters:
#   id          Module ID, for errors.
#   work_dir    The work directory given to apt_repo_add.
#
# Returns:
#   1 when a file cannot be put back (logged).
#
apt_repo_undo() {
    local module_id="$1"
    local work_dir="$2"

    local dir="$work_dir/.apt-repo"
    local -a paths=()
    local index
    local path
    local failed=0

    [[ -f "$dir/changed" ]] || return 0
    mapfile -t paths < "$dir/changed"

    for (( index = ${#paths[@]} - 1; index >= 0; index-- )); do
        path="${paths[index]}"

        if [[ -f "$dir/old/${path##*/}" ]]; then
            system_write "$dir/old/${path##*/}" "$path" || failed=1
        else
            system_remove "$path" || failed=1
        fi
    done

    apt_mark_stale

    if (( failed )); then
        log_error "[$module_id] cannot put back every file of the APT repository"

        return 1
    fi

    rm -f -- "${dir:?}/changed"
}

##
# apt_repo_remove <id> <source_path> <key_path>
#
# Deletes the source file of a module and its key, unless another module's source still uses the key (D85), and notes
# that the package lists are stale. Files that are already gone are not an error. Do not call it while another module
# has recorded the source (D184).
#
# Parameters:
#   id             Module ID.
#   source_path    Recorded APT_SOURCE; only the source of a module is accepted.
#   key_path       Recorded APT_KEY; only the key of a module is accepted.
#
# Returns:
#   1 when a path is not one that mp creates, or a file cannot be deleted (logged).
#
apt_repo_remove() {
    local module_id="$1"
    local source_path="$2"
    local key_path="$3"

    if ! __apt_repo_is_source "$source_path"; then
        log_error "[$module_id] refusing to delete $source_path: not an APT source of mp"

        return 1
    fi

    if ! __apt_repo_is_key "$key_path"; then
        log_error "[$module_id] refusing to delete $key_path: not an APT key of mp"

        return 1
    fi

    # The source first: it would be refused without its key.
    system_remove "$source_path" || return $?
    apt_mark_stale

    if __apt_repo_key_used "$key_path"; then
        log_info "[$module_id] keeping $key_path: another module uses it"

        return 0
    fi

    system_remove "$key_path"
}

##
# __apt_repo_find <id> <config_name> <key_name> <used_name>
#
# Looks up the repository of a module among the configured sources. Sets the key path the module has to use, and used to
# 1 when the user's own source already serves the repository.
#
# Returns:
#   1 when APT cannot read its sources, or the user's source lacks a component (logged).
#
# shellcheck disable=SC2034 # the namerefs fill the caller's variables
__apt_repo_find() {
    local module_id="$1"
    local -n config_ref="$2"
    local -n key_ref="$3"
    local -n used_ref="$4"

    local _name="${config_ref[APT_SOURCE_NAME]:-$module_id}"
    local _source="$__APT_REPO_SOURCES/mp-$_name.sources"
    local _wanted
    local _own
    local _key
    local _row
    local _file
    local _user_file=""
    local -A _components=()
    local -a _needed=()
    local _component
    local _uri
    local _suite
    local -a repo_rows=()

    key_ref="$__APT_REPO_KEYS/mp-$_name.gpg"
    used_ref=0
    _own="$(mp_system_path "$_source")" || return $?
    _wanted="$(__apt_repo_identity "${config_ref[REPO_URL]}" "${config_ref[REPO_SUITE]}")"
    __apt_repo_list repo_rows --no-release-info || return $?

    # A reinstall keeps its key path. It may be shared with another module, whose file APT does not always show.
    if [[ -e "$_own" && "$(__apt_repo_file_identity "$_source")" == "$_wanted" ]]; then
        _key="$(__apt_repo_field "$_source" Signed-By)"

        if __apt_repo_is_key "$_key"; then
            key_ref="$_key"

            return 0
        fi
    fi

    for _row in "${repo_rows[@]}"; do
        IFS='|' read -r _uri _suite _component _file <<< "$_row"
        _file="${_file%:*}"

        if [[ "$_file" == "$_source" || "$(__apt_repo_identity "$_uri" "$_suite")" != "$_wanted" ]]; then
            continue
        fi

        if [[ "$_file" == "$__APT_REPO_SOURCES"/mp-*.sources ]]; then
            _key="$(__apt_repo_field "$_file" Signed-By)"

            if ! __apt_repo_is_key "$_key"; then
                log_error "[$module_id] $_file has no Signed-By with a key of mp"

                return 1
            fi

            key_ref="$_key"

            return 0
        fi

        _user_file="$_file"
        _components[$_component]=1
    done

    # The module's own file is always replaced: only mp uses this name.
    if [[ -z "$_user_file" || -e "$_own" ]]; then
        return 0
    fi

    read -r -a _needed <<< "${config_ref[REPO_COMPONENT]:-}"

    for _component in "${_needed[@]}"; do
        if [[ -z "${_components[$_component]:-}" ]]; then
            log_error "[$module_id] the APT repository ${config_ref[REPO_URL]} is already configured in $_user_file," \
                "without the component $_component; add it there"

            return 1
        fi
    done

    log_info "[$module_id] using the APT repository that is already configured in $_user_file"
    used_ref=1
}

# Fills the active binary sources of APT as "<URL>|<suite>|<component>|<file>:<line>". Without --no-release-info only
# those whose package list was downloaded. Needs no sudo, and reads .list and .sources files.
# shellcheck disable=SC2034 # rows_ref fills the caller's array
__apt_repo_list() {
    local -n rows_ref="$1"
    shift

    local _output

    rows_ref=()

    # shellcheck disable=SC2016 # a format of APT
    if ! _output="$(apt-get indextargets "$@" \
        --format '$(REPO_URI)|$(RELEASE)|$(COMPONENT)|$(SOURCESENTRY)' 'Created-By: Packages')"; then
        log_error "APT cannot read its configured sources"

        return 1
    fi

    if [[ -n "$_output" ]]; then
        mapfile -t rows_ref <<< "$_output"
    fi
}

# Returns 1 when APT cannot read its sources.
__apt_repo_readable() {
    # shellcheck disable=SC2034 # only the status matters
    local -a repo_rows

    __apt_repo_list repo_rows --no-release-info
}

# Prints a text that is equal for every way to write the same repository. APT ignores the scheme and a trailing slash
# when it compares two sources, and Launchpad serves the PPAs under an old and a new host name.
__apt_repo_identity() {
    local url="${1#*://}"
    local suite="$2"

    while [[ "$url" == */ ]]; do
        url="${url%/}"
    done

    if [[ "$url" == ppa.launchpad.net/* ]]; then
        url="ppa.launchpadcontent.net/${url#*/}"
    fi

    # APT shows the suite "/" of a flat repository as an empty text.
    if [[ "$suite" == "/" || "$suite" == "./" ]]; then
        suite=""
    fi

    printf '%s|%s' "$url" "$suite"
}

# Prints the value of a field in a source file of mp, or nothing. These files hold one value per line.
__apt_repo_field() {
    local path="$1"
    local field="$2"

    local file
    local line

    file="$(mp_system_path "$path")" || return $?
    [[ -f "$file" ]] || return 0

    while IFS= read -r line; do
        if [[ "$line" == "$field: "* ]]; then
            printf '%s' "${line#"$field: "}"

            return 0
        fi
    done < "$file"
}

# Prints the __apt_repo_identity of the repository in a source file of mp.
__apt_repo_file_identity() {
    local path="$1"

    __apt_repo_identity "$(__apt_repo_field "$path" URIs)" "$(__apt_repo_field "$path" Suites)"
}

# Returns 1 when the path is not that of a key that mp creates.
__apt_repo_is_key() {
    local path="$1"

    local name="${path#"$__APT_REPO_KEYS/mp-"}"

    [[ "$path" == "$__APT_REPO_KEYS"/mp-*.gpg ]] && id_is_valid "${name%.gpg}"
}

# Returns 1 when the path is not that of a source file that mp creates.
__apt_repo_is_source() {
    local path="$1"

    local name="${path#"$__APT_REPO_SOURCES/mp-"}"

    [[ "$path" == "$__APT_REPO_SOURCES"/mp-*.sources ]] && id_is_valid "${name%.sources}"
}

# Returns 1 when the system path does not have the content of the file.
__apt_repo_is_same() {
    local file="$1"
    local path="$2"

    local current

    current="$(mp_system_path "$path")" || return 1

    cmp -s -- "$file" "$current"
}

# Returns 1 when no source file of mp uses the key.
__apt_repo_key_used() {
    local key_path="$1"

    local dir
    local file

    dir="$(mp_system_path "$__APT_REPO_SOURCES")" || return 1

    for file in "$dir"/mp-*.sources; do
        if [[ -f "$file" ]] && grep -qxF -- "Signed-By: $key_path" "$file"; then
            return 0
        fi
    done

    return 1
}

# Downloads a key and writes it to <dir>/new.gpg in the binary format APT needs.
__apt_repo_fetch_key() {
    local module_id="$1"
    local dir="$2"
    local url="$3"
    local fingerprint="$4"

    local listing
    local found
    local count

    if ! curl -fsSL -- "$url" > "$dir/key"; then
        log_error "[$module_id] cannot download the APT key $url"

        return 1
    fi

    # --dearmor accepts a binary key, but also other binary files, so the result is read as a key too. Without --homedir
    # gpg would create files in ~/.gnupg.
    if ! gpg --homedir "$dir" --batch --dearmor < "$dir/key" > "$dir/new.gpg" 2>/dev/null \
        || ! listing="$(gpg --homedir "$dir" --batch --show-keys --with-colons "$dir/new.gpg" 2>/dev/null)" \
        || [[ ! "$listing" =~ (^|$'\n')fpr:+([0-9A-F]+): ]]; then
        log_error "[$module_id] not an OpenPGP key: $url"

        return 1
    fi

    found="${BASH_REMATCH[2]}"

    if [[ -z "$fingerprint" ]]; then
        return 0
    fi

    # APT trusts every key in the file, so a second one next to the expected key must not pass.
    count="$(grep -cE '^(pub|sec):' <<< "$listing")" || count=0

    if (( count != 1 )); then
        log_error "[$module_id] the APT key $url holds $count keys instead of only $fingerprint"

        return 1
    fi

    if [[ "$found" != "$fingerprint" ]]; then
        log_error "[$module_id] the APT key $url has the fingerprint $found instead of $fingerprint"

        return 1
    fi
}

# Prints the source file of the repository, signed by the key path.
__apt_repo_print_source() {
    local -n config_ref="$1"
    local _key="$2"

    local repo_architecture

    system_architecture repo_architecture || return 1

    printf 'Types: deb\n'
    printf 'URIs: %s\n' "${config_ref[REPO_URL]}"
    printf 'Suites: %s\n' "${config_ref[REPO_SUITE]}"

    if [[ -n "${config_ref[REPO_COMPONENT]:-}" ]]; then
        printf 'Components: %s\n' "${config_ref[REPO_COMPONENT]}"
    fi

    printf 'Architectures: %s\n' "$repo_architecture"
    printf 'Signed-By: %s\n' "$_key"
}

# Writes a file to a system path. Keeps the old file in <dir>/old and adds the path to <dir>/changed for apt_repo_undo.
__apt_repo_replace() {
    local dir="$1"
    local file="$2"
    local path="$3"

    local current

    current="$(mp_system_path "$path")" || return $?
    mkdir -p -- "$dir/old" || return $?

    if [[ -e "$current" ]]; then
        cp -- "$current" "$dir/old/${path##*/}" || return $?
    fi

    printf '%s\n' "$path" >> "$dir/changed" || return $?
    system_write "$file" "$path"
}
