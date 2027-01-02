#!/usr/bin/env bash
#
# Installs, removes and holds packages with APT, and updates its package lists only when needed (D19). apt-get keeps the
# terminal of mp: debconf and dpkg may ask questions, also with --non-interactive (D82).

if [[ -n "${__MP_PKG_APT_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_PKG_APT_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/system.sh"

# apt-get update changes the time of this folder on every run, but not always that of lists/ itself.
readonly __APT_LISTS_STAMP=/var/lib/apt/lists/partial

# Age in seconds after which the package lists are old: 7 days.
readonly __APT_LISTS_MAX_AGE=604800

# Program for the Bash that __apt_run starts with sudo: runs its arguments, and exits with 130 after Ctrl-C.
# shellcheck disable=SC2016 # expanded by that Bash
readonly __APT_RUN='interrupted=0; trap "interrupted=1" INT; "$@"; status=$?; exit "$(( interrupted ? 130 : status ))"'

# 1 when the configured sources changed since the last update.
declare -g __APT_STALE=0

# 1 when this run already updated the lists.
declare -g __APT_UPDATED=0

##
# apt_require <id> <command>...
#
# Checks that commands are installed whose package has the same name. mp never installs them on its own (D37).
#
# Parameters:
#   id         Module ID, for errors.
#   command    Command name, such as curl.
#
# Returns:
#   1 when a command is missing (logged with how to install it).
#
apt_require() {
    local module_id="$1"
    shift

    local name
    local failed=0

    for name in "$@"; do
        if ! command -v "$name" >/dev/null 2>&1; then
            log_error "[$module_id] $name is not installed; install it with: sudo apt-get install $name"
            failed=1
        fi
    done

    return "$failed"
}

##
# apt_install <id> <package>...
#
# Installs packages with sudo, with apt-fast when the user has it (D88). APT removes packages that conflict with them.
# Does nothing without packages.
#
# Parameters:
#   id         Module ID, for messages.
#   package    Package name.
#
# Returns:
#   1 when apt-get or apt-fast fails (logged).
#
apt_install() {
    local module_id="$1"
    shift

    __apt_change "$module_id" install "$@"
}

##
# apt_upgrade <id> <package>...
#
# Upgrades packages with sudo to the newest version of the package lists, as apt_install does. Never installs a package
# that is not installed. Does nothing without packages.
#
# Parameters:
#   id         Module ID, for messages.
#   package    Package name.
#
# Returns:
#   1 when apt-get or apt-fast fails (logged).
#
apt_upgrade() {
    local module_id="$1"
    shift

    __apt_change "$module_id" upgrade "$@"
}

##
# apt_install_file <id> <file>
#
# Installs a .deb file with sudo, and its dependencies from the configured sources. Also installs an older version than
# the installed one (D29). Never uses apt-fast, because the file is already there.
#
# Parameters:
#   id      Module ID, for messages.
#   file    Absolute path that ends in .deb.
#
# Returns:
#   1 when apt-get fails (logged).
#
apt_install_file() {
    __apt_change "$1" install-file "$2"
}

##
# apt_remove <id> [--purge] <package>...
#
# Removes packages with sudo, and the packages that depend on them (see apt_remove_preview). Does nothing without
# packages. Dependencies that nothing needs any more stay: mp did not choose them.
#
# Parameters:
#   id         Module ID, for messages.
#   --purge    Also deletes the configuration files of the packages.
#   package    Package name.
#
# Returns:
#   1 when apt-get fails (logged).
#   2 when an option is unknown.
#
apt_remove() {
    local module_id="$1"
    shift

    local action=remove

    if [[ "${1:-}" == "--purge" ]]; then
        action=purge
        shift
    fi

    if [[ "${1:-}" == -* ]]; then
        log_error "apt_remove: unknown option $1"

        return 2
    fi

    __apt_change "$module_id" "$action" "$@"
}

##
# apt_hold <id> <package>...
#
# Puts packages on hold with sudo, so that APT does not change them; dpkg_held finds them. Does nothing without
# packages.
#
# Parameters:
#   id         Module ID, for messages.
#   package    Package name.
#
# Returns:
#   1 when apt-mark fails (logged).
#
apt_hold() {
    __apt_mark hold "$@"
}

##
# apt_unhold <id> <package>...
#
# Ends the hold of packages with sudo. Does nothing without packages.
#
# Parameters:
#   id         Module ID, for messages.
#   package    Package name.
#
# Returns:
#   1 when apt-mark fails (logged).
#
apt_unhold() {
    __apt_mark unhold "$@"
}

##
# apt_remove_preview <id> <result_name> <package>...
#
# Finds the packages that APT would remove besides the given ones, because they depend on them. Changes nothing and
# needs no sudo.
#
# Parameters:
#   id             Module ID, for errors.
#   result_name    Indexed array to fill, reset first, in the order of APT.
#   package        Installed package.
#
# Returns:
#   1 when APT cannot remove the packages (logged).
#
# shellcheck disable=SC2034,SC2178 # others_ref fills the caller's array
apt_remove_preview() {
    local module_id="$1"
    local -n others_ref="$2"
    shift 2

    local -A _given=()
    local _output
    local _line
    local _package

    others_ref=()

    if (( $# == 0 )); then
        return 0
    fi

    for _package in "$@"; do
        _given[$_package]=1
    done

    if ! _output="$(LC_ALL=C apt-get -s remove -- "$@")"; then
        log_error "[$module_id] APT cannot remove: $*"

        return 1
    fi

    while IFS= read -r _line; do
        if [[ "$_line" =~ ^(Remv|Purg)\ ([^ ]+) ]]; then
            # A package of another architecture is shown as name:arch.
            _package="${BASH_REMATCH[2]}"

            if [[ -z "${_given[$_package]:-}" ]]; then
                others_ref+=("$_package")
            fi
        fi
    done <<< "$_output"
}

##
# apt_candidates <result_name> <package>...
#
# Finds the version that APT would install of each package, with one call for all of them (D113). Reads the package
# lists on disk and needs no sudo.
#
# Parameters:
#   result_name    Associative array to fill, reset first, keyed by package. A package that APT does not know, or has no
#                  version of to install, has no key.
#   package        Package name.
#
# Returns:
#   1 when apt-cache fails (logged).
#
# shellcheck disable=SC2034,SC2178 # candidates_ref fills the caller's array
apt_candidates() {
    local -n candidates_ref="$1"
    shift

    local _output
    local _line
    local _package=""

    candidates_ref=()

    if (( $# == 0 )); then
        return 0
    fi

    if ! _output="$(LC_ALL=C apt-cache policy -- "$@")"; then
        log_error "apt-cache policy failed"

        return 1
    fi

    # "<package>:" starts a block, whose lines are indented. The package may have an architecture (wine:i386).
    while IFS= read -r _line; do
        if [[ "$_line" == [^[:space:]]*: ]]; then
            _package="${_line%:}"
        elif [[ -n "$_package" && "$_line" == "  Candidate: "* && "$_line" != *"(none)" ]]; then
            candidates_ref["$_package"]="${_line#"  Candidate: "}"
        fi
    done <<< "$_output"
}

##
# apt_mark_stale
#
# Notes that the configured sources changed, so the next apt_update_if_needed updates the package lists.
#
apt_mark_stale() {
    __APT_STALE=1
}

##
# apt_is_updated
#
# Tells whether this run has updated the package lists and no source has changed since.
#
# Returns:
#   1 when it has not.
#
apt_is_updated() {
    (( __APT_UPDATED && ! __APT_STALE ))
}

##
# apt_update_if_needed
#
# Updates the package lists when the sources changed since the last update, or when this run did not update them yet and
# they are older than 7 days (D19). A failure is only a warning, because an unrelated source may be broken;
# apt_repo_check tells whether the one of a module was downloaded (D86).
#
apt_update_if_needed() {
    if (( ! __APT_STALE )) && { (( __APT_UPDATED )) || ! apt_lists_old; }; then
        return 0
    fi

    __APT_STALE=0
    __APT_UPDATED=1
    log_info "updating the APT package lists"

    if ! __apt_run apt-get update; then
        log_warn "apt-get update failed; continuing with the package lists that APT has"
    fi
}

##
# apt_lists_old
#
# Checks whether the package lists are more than 7 days old. Lists that were never updated are old.
#
# Returns:
#   1 when they were updated in the last 7 days.
#
apt_lists_old() {
    local stamp
    local modified
    local now

    stamp="$(mp_system_path "$__APT_LISTS_STAMP")" || return 0
    modified="$(stat -c %Y -- "$stamp" 2>/dev/null)" || return 0
    printf -v now '%(%s)T' -1

    (( now - modified > __APT_LISTS_MAX_AGE ))
}

##
# __apt_run <command> [arg...]
#
# Runs a command with sudo. sudo gives it a terminal of its own (use_pty, the default since 1.9.14), so Ctrl-C reaches
# only the command, and apt-fast even turns it into a normal failure. The Bash in between notices it, and mp then gets
# the signal that it missed.
#
# Returns:
#   The status of the command, or 130 after Ctrl-C when the caller has no trap that ends it.
#
__apt_run() {
    local status=0

    sudo bash -c "$__APT_RUN" mp "$@" || status=$?

    if (( status == 130 )); then
        kill -INT "$$"
    fi

    return "$status"
}

# Runs apt-mark for the packages: __apt_mark <hold|unhold> <id> <package>... Returns 1 when it fails (logged).
__apt_mark() {
    local action="$1"
    local module_id="$2"
    shift 2

    if (( $# == 0 )); then
        return 0
    fi

    if ! __apt_run apt-mark "$action" -- "$@"; then
        log_error "[$module_id] apt-mark $action failed: $*"

        return 1
    fi
}

# Runs apt-get <install|install-file|upgrade|remove|purge> for the packages; upgrade is that of the packages alone.
__apt_change() {
    local module_id="$1"
    local action="$2"
    shift 2

    local program=apt-get
    local -a command=(apt-get)
    local -a options=(-y -o DPkg::Lock::Timeout=120)

    if (( $# == 0 )); then
        return 0
    fi

    # "apt-get upgrade" would upgrade every package of the system.
    if [[ "$action" == "upgrade" ]]; then
        action=install
        options+=(--only-upgrade)
    fi

    # apt-fast only downloads faster, so it is of no use for a removal. Its configuration may name another package
    # manager than apt-get.
    if [[ "$action" == "install" ]] && command -v apt-fast >/dev/null 2>&1; then
        program=apt-fast
        command=(env _APTMGR=apt-get apt-fast)
    fi

    # Without the option, -y makes APT refuse an older version.
    if [[ "$action" == "install-file" ]]; then
        action=install
        options+=(--allow-downgrades)
    fi

    # -y answers only APT's own question, which the confirmed plan of mp covers. Without the timeout, apt-get fails at
    # once while the Update Manager holds the lock.
    if __apt_run "${command[@]}" "$action" "${options[@]}" -- "$@"; then
        return 0
    fi

    log_error "[$module_id] $program $action failed: $*"

    if [[ ! -t 0 ]]; then
        log_error "[$module_id] if a package asked a question that nobody could answer, run in a terminal:" \
            "sudo dpkg --configure -a"
    fi

    return 1
}
