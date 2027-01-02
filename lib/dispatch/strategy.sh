#!/usr/bin/env bash
#
# Calls the functions of a module's STRATEGY. This is the only library that knows which strategies exist, so commands
# never name one. A new strategy is a library in lib/strategy/ and one line in each `case` here. module_load and
# registry_load refuse an unknown one.

if [[ -n "${__MP_DISPATCH_STRATEGY_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_DISPATCH_STRATEGY_LOADED=1

# shellcheck source=/dev/null
source "$MP_LIB/core/files.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/hooks.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/module.sh"
# shellcheck source=/dev/null
source "$MP_LIB/core/registry.sh"
# shellcheck source=/dev/null
source "$MP_LIB/integrate/desktop.sh"
# shellcheck source=/dev/null
source "$MP_LIB/integrate/link.sh"
# shellcheck source=/dev/null
source "$MP_LIB/integrate/tree.sh"
# shellcheck source=/dev/null
source "$MP_LIB/strategy/archive.sh"
# shellcheck source=/dev/null
source "$MP_LIB/strategy/binary.sh"
# shellcheck source=/dev/null
source "$MP_LIB/strategy/deb.sh"
# shellcheck source=/dev/null
source "$MP_LIB/strategy/entries.sh"
# shellcheck source=/dev/null
source "$MP_LIB/strategy/git.sh"
# shellcheck source=/dev/null
source "$MP_LIB/strategy/package.sh"
# shellcheck source=/dev/null
source "$MP_LIB/strategy/venv.sh"

##
# strategy_check_change <id> <registry_name>
#
# Checks that the catalog still installs a recorded module with the same strategy. Otherwise installing over it would
# replace the record of the old files, and mp could never remove them (D98).
#
# Parameters:
#   id               ID of a module that module_load_all or resolve_load has loaded.
#   registry_name    Associative array filled by registry_load.
#
# Returns:
#   1 when the strategy changed (logged with what to do).
#
strategy_check_change() {
    local module_id="$1"
    local -n registry_ref="$2"

    if [[ "${registry_ref[STRATEGY]}" != "${MODULE_STRATEGY[$module_id]}" ]]; then
        log_error "[$module_id] was installed with strategy ${registry_ref[STRATEGY]}, but the catalog now uses" \
            "${MODULE_STRATEGY[$module_id]}; run 'mp remove $module_id', then 'mp install $module_id'"

        return 1
    fi
}

##
# strategy_detect <id> <registry_name>
#
# Checks whether what the registry recorded for a module is still installed, with the strategy recorded there.
#
# Parameters:
#   id               Module ID, for errors.
#   registry_name    Associative array filled by registry_load.
#
# Returns:
#   1 when it is not installed.
#   2 when that cannot be found out (logged).
#
strategy_detect() {
    local module_id="$1"
    local -n registry_ref="$2"

    case "${registry_ref[STRATEGY]}" in
        package | deb) package_detect "$module_id" "$2" ;;
        archive) archive_detect "$2" ;;
        binary) binary_detect "$2" ;;
        venv) venv_detect "$2" ;;
        git) git_detect "$2" ;;
    esac
}

##
# strategy_version <registry_name> <result_name>
#
# Finds the version of a recorded module that is installed now. APT updates packages without mp, so it can differ from
# the recorded one; every other strategy has only the recorded one.
#
# Parameters:
#   registry_name    Associative array filled by registry_load.
#   result_name      Variable to fill; empty when the version is not known.
#
# Returns:
#   1 when the version is not known.
#   2 when it cannot be found out (logged).
#
# shellcheck disable=SC2034,SC2128,SC2178 # result_ref fills the caller's variable
strategy_version() {
    local -n registry_ref="$1"
    local -n result_ref="$2"

    case "${registry_ref[STRATEGY]}" in
        package) package_version "$1" "$2" ;;
        *)
            result_ref="${registry_ref[VERSION]:-}"
            [[ -n "$result_ref" ]]
            ;;
    esac
}

##
# strategy_has_version <id> <registry_name> <version>
#
# Checks whether a recorded module has a version installed that the network found. For a .deb, dpkg is asked too: its
# record is old when APT upgraded the package without mp. Not with a post-install.sh: the record is also old when that
# hook failed, and the next upgrade has to run it again.
#
# Parameters:
#   id               Module ID.
#   registry_name    Associative array filled by registry_load.
#   version          Version to look for.
#
# Returns:
#   1 when another version is installed.
#
strategy_has_version() {
    local module_id="$1"
    local -n registry_ref="$2"

    if [[ "${registry_ref[VERSION]:-}" == "$3" ]]; then
        return 0
    fi

    if [[ "${registry_ref[STRATEGY]}" != "deb" ]] || hook_exists "$module_id" post-install.sh; then
        return 1
    fi

    deb_has_version "$2" "$3"
}

##
# strategy_needs_sudo <strategy>
#
# Checks whether a strategy changes the system with sudo. Hooks may use sudo besides.
#
# Parameters:
#   strategy    Value of STRATEGY, from module.conf or the registry.
#
# Returns:
#   1 when it does not.
#
strategy_needs_sudo() {
    [[ "$1" == @(package|deb) ]]
}

##
# strategy_files_need_sudo <registry_name>
#
# Checks whether a recorded module has a file outside the home folder that one of its hooks created. Removing it needs
# sudo, also without a remove hook.
#
# Parameters:
#   registry_name    Associative array filled by registry_load.
#
# Returns:
#   1 when it has none.
#
strategy_files_need_sudo() {
    local -n registry_ref="$1"

    local -a _files=()
    local _file

    mapfile -t _files <<< "${registry_ref[FILE]:-}"

    for _file in "${_files[@]}"; do
        if [[ -n "$_file" ]] && files_needs_sudo "$_file"; then
            return 0
        fi
    done

    return 1
}

##
# strategy_held <registry_name>
#
# Checks whether a recorded module is on hold. For packages APT knows it (D118), and one of them on hold is enough
# (D123); for every other strategy the registry does.
#
# Parameters:
#   registry_name    Associative array filled by registry_load.
#
# Returns:
#   1 when it is not on hold.
#
strategy_held() {
    local -n registry_ref="$1"

    case "${registry_ref[STRATEGY]}" in
        package | deb) package_held "$1" ;;
        *) [[ -n "${registry_ref[HOLD]:-}" ]] ;;
    esac
}

##
# strategy_check_held <id> <registry_name>
#
# Checks that a recorded module may be changed. mp never ends a hold on its own (D119).
#
# Parameters:
#   id               Module ID.
#   registry_name    Associative array filled by registry_load.
#
# Returns:
#   1 when the module is on hold (logged with the command that ends the hold).
#
strategy_check_held() {
    if strategy_held "$2"; then
        log_error "[$1] is on hold, so it is not changed; end the hold with: mp unhold $1"

        return 1
    fi
}

##
# strategy_check_install <id> <config_name>
#
# Checks what strategy_install would install, before the confirmation: nothing that it has to change may be on hold or,
# for archive, running, no file that mp did not record may be in the way, and for venv and git, the packages that the
# module needs must be installed.
#
# Parameters:
#   id             Module ID.
#   config_name    Associative array filled by module_load, with the placeholders replaced.
#
# Returns:
#   1 when the module cannot be installed (logged).
#
strategy_check_install() {
    local -n config_ref="$2"

    case "${config_ref[STRATEGY]}" in
        package) package_check_install "$1" "$2" ;;
        deb) deb_check_install "$1" "$2" ;;
        archive) archive_check_install "$1" "$2" ;;
        binary) binary_check_install "$1" "$2" ;;
        venv) venv_check_install "$1" "$2" ;;
        git) git_check_install "$1" "$2" ;;
    esac
}

##
# strategy_check_file <id> <strategy> <name>
#
# Checks before the download that a strategy can install a file with this name.
#
# Parameters:
#   id          Module ID, for errors.
#   strategy    Value of STRATEGY in module.conf.
#   name        File name of the asset.
#
# Returns:
#   1 when it cannot (logged).
#
strategy_check_file() {
    case "$2" in
        deb) deb_check_file "$1" "$3" ;;
        archive) archive_check_file "$1" "$3" ;;
        binary) binary_check_file "$1" "$3" ;;
    esac
}

##
# strategy_records_version <strategy>
#
# Checks whether the installed version of a module is the recorded one. An upgrade that fails after the strategy then
# leaves the module outdated, so the next mp upgrade runs all of it again, post-install.sh included.
#
# Parameters:
#   strategy    Value of STRATEGY.
#
# Returns:
#   1 when the version comes from the system, which has the new one already.
#
strategy_records_version() {
    [[ "$1" != "package" ]]
}

##
# strategy_hold <id> <registry_name>
#
# Puts a recorded module that is not on hold on hold: its packages with APT, any other in its registry entry.
#
# Parameters:
#   id               Module ID.
#   registry_name    Associative array filled by registry_load.
#
# Returns:
#   1 when that fails (logged).
#
strategy_hold() {
    local -n registry_ref="$2"

    case "${registry_ref[STRATEGY]}" in
        package | deb) package_hold "$1" "$2" ;;
        *) __strategy_record_hold "$1" "$2" 1 ;;
    esac
}

##
# strategy_unhold <id> <registry_name>
#
# Ends the hold of a recorded module, also of one that is not installed any more (D124).
#
# Parameters:
#   id               Module ID.
#   registry_name    Associative array filled by registry_load.
#
# Returns:
#   1 when that fails (logged).
#
strategy_unhold() {
    local -n registry_ref="$2"

    case "${registry_ref[STRATEGY]}" in
        package | deb) package_unhold "$1" "$2" ;;
        *) __strategy_record_hold "$1" "$2" 0 ;;
    esac
}

##
# strategy_install <id> <config_name> <work_dir> <record_name>
#
# Installs a module with the strategy of its module.conf. After a failure, or when a later step of the module fails, the
# caller calls strategy_undo.
#
# Parameters:
#   id             Module ID.
#   config_name    Associative array filled by module_load, with the placeholders replaced.
#   work_dir       Work directory of the module.
#   record_name    Associative array that gets what the strategy records in the registry, such as VERSION.
#
# Returns:
#   1 when a step fails (logged).
#
strategy_install() {
    local module_id="$1"
    local -n config_ref="$2"

    case "${config_ref[STRATEGY]}" in
        package) package_install "$module_id" "$2" "$3" "$4" ;;
        deb) deb_install "$module_id" "$2" "$3" "$4" ;;
        archive) archive_install "$module_id" "$2" "$3" "$4" ;;
        binary) binary_install "$module_id" "$2" "$3" "$4" ;;
        venv) venv_install "$module_id" "$2" "$3" "$4" ;;
        git) git_install "$module_id" "$2" "$3" "$4" ;;
    esac
}

##
# strategy_upgrade <id> <config_name> <work_dir> <record_name>
#
# Upgrades a recorded module. That is an install, unless the strategy needs another action for it (D126).
# strategy_check_change has made sure that the catalog has the recorded strategy. After a failure, or when a later step
# of the module fails, the caller calls strategy_undo.
#
# Parameters:
#   id             Module ID.
#   config_name    As for strategy_install. For a source without files, only PURGE_PATH needs its placeholders replaced.
#   work_dir       Work directory of the module.
#   record_name    Associative array that gets what the strategy records again, such as VERSION. It may hold the old
#                  entry.
#
# Returns:
#   1 when a step fails (logged).
#
strategy_upgrade() {
    local -n config_ref="$2"

    case "${config_ref[STRATEGY]}" in
        package) package_upgrade "$1" "$2" "$3" "$4" ;;
        *) strategy_install "$1" "$2" "$3" "$4" ;;
    esac
}

##
# strategy_finish <id> <config_name> <work_dir> <record_name>
#
# Finishes an install or an upgrade after post-install.sh: checks the files that the links and the menu entry need, which
# the hook may have created (D149), and records the files that the hooks created elsewhere. After a failure, the caller
# calls strategy_undo.
#
# Parameters:
#   id             Module ID.
#   config_name    As for strategy_install.
#   work_dir       The work directory given to strategy_install or strategy_upgrade.
#   record_name    Associative array that the strategy filled. It gets FILE.
#
# Returns:
#   1 when a file is missing, or the registry entry is broken (logged).
#
# shellcheck disable=SC2178 # record_ref is a nameref
strategy_finish() {
    local module_id="$1"
    local -n config_ref="$2"
    local _work_dir="$3"
    local -n record_ref="$4"

    case "${config_ref[STRATEGY]}" in
        archive | binary | venv | git)
            entries_check_files "$module_id" "$2" "${record_ref[INSTALL_PATH]}" || return 1
            ;;
    esac

    files_record "$module_id" "$_work_dir" "$4"
}

##
# strategy_undo <id> <work_dir>
#
# Puts back what strategy_install or strategy_upgrade changed, as far as the strategy can, and deletes the new files of
# the hooks. The package of deb stays (D22). Each step does nothing when nothing was changed. Can run again after an
# interruption (D132).
#
# Parameters:
#   id          ID of a module that module_load_all or resolve_load has loaded.
#   work_dir    The work directory given to strategy_install or strategy_upgrade.
#
# Returns:
#   1 when something cannot be put back (logged).
#
strategy_undo() {
    local module_id="$1"
    local work_dir="$2"

    local failed=0

    if [[ "${MODULE_STRATEGY[$module_id]:-}" == "package" ]]; then
        package_undo "$module_id" "$work_dir" || failed=1
    fi

    # Not only for the strategies that need them: each does nothing without its notes in the work directory. The files
    # of hooks exist with every strategy, also package.
    link_undo "$module_id" "$work_dir" || failed=1
    desktop_undo "$module_id" "$work_dir" || failed=1
    files_undo "$module_id" "$work_dir" || failed=1
    tree_undo "$module_id" "$work_dir" || failed=1

    return "$failed"
}

##
# strategy_commit <id> <work_dir>
#
# Deletes what strategy_install or strategy_upgrade kept for strategy_undo. Call it once the module is recorded; after
# that, nothing can be undone. A failure is only a warning, because the module is installed. Does nothing for package
# and deb.
#
# Parameters:
#   id          ID of a module that module_load_all or resolve_load has loaded.
#   work_dir    The work directory given to strategy_install or strategy_upgrade.
#
strategy_commit() {
    local module_id="$1"
    local work_dir="$2"

    local failed=0

    link_commit "$module_id" "$work_dir" || failed=1
    desktop_commit "$module_id" "$work_dir" || failed=1
    tree_commit "$module_id" "$work_dir" || failed=1

    if (( failed )); then
        log_warn "[$module_id] is installed, but not everything of its old version could be deleted"
    fi
}

##
# strategy_remove_plan <ids_name> <rows_name> [--purge]
#
# Fills what strategy_remove would do for each module, with the strategy recorded in the registry. Changes nothing.
#
# Parameters:
#   ids_name     Indexed array of recorded modules, all targets of this run.
#   rows_name    Associative array to fill, reset first: newline-joined "<item><TAB><detail>" rows, keyed by module ID.
#                Under "-" those that belong to no single module. A module that failed has no key.
#   --purge      Plans strategy_remove --purge.
#
# Returns:
#   1 when a module cannot be removed, is on hold, or has a damaged entry (logged). Every module is checked.
#   2 when an option is unknown.
#
# shellcheck disable=SC2034,SC2178 # rows_ref fills the caller's array, and the others are read through namerefs
strategy_remove_plan() {
    local -n ids_ref="$1"
    local -n rows_ref="$2"
    local _rows_name="$2"
    shift 2

    local -A plan_registry
    local -a plan_packages=()
    local -A _file_rows=()
    local module_id
    local _failed=0

    rows_ref=()

    for module_id in "${ids_ref[@]}"; do
        if ! registry_load "$module_id" plan_registry \
            || ! strategy_check_held "$module_id" plan_registry \
            || ! __strategy_check_files "$module_id" plan_registry; then
            _failed=1
            continue
        fi

        rows_ref["$module_id"]=""
        _file_rows[$module_id]="$(__strategy_file_rows plan_registry)"

        case "${plan_registry[STRATEGY]}" in
            package | deb) plan_packages+=("$module_id") ;;
        esac
    done

    if (( ${#plan_packages[@]} > 0 )); then
        package_remove_plan plan_packages "$_rows_name" "$@" || _failed=$?
    fi

    for module_id in "${!_file_rows[@]}"; do
        if [[ -n "${_file_rows[$module_id]}" && -n "${rows_ref[$module_id]+set}" ]]; then
            rows_ref["$module_id"]+="${_file_rows[$module_id]}"$'\n'
        fi
    done

    return "$_failed"
}

##
# strategy_remove <id> <registry_name> [--purge]
#
# Removes what the registry recorded for a module, with the strategy recorded there: the catalog may have another one by
# now, or no such module. The recorded links, the menu entry, the files of hooks and the install folder follow, whatever
# the strategy (D104). Work that is already done is not an error.
#
# Parameters:
#   id               Module ID.
#   registry_name    Associative array filled by registry_load.
#   --purge          Also deletes the system configuration of the software.
#
# Returns:
#   1 when a step fails (logged).
#   2 when an option is unknown.
#
strategy_remove() {
    local module_id="$1"
    local -n registry_ref="$2"

    local -a _links=()
    local -a _files=()
    local _path="${registry_ref[INSTALL_PATH]:-}"
    local _link
    local _file

    case "${registry_ref[STRATEGY]}" in
        package | deb) package_remove "$module_id" "$2" "${@:3}" || return $? ;;
    esac

    mapfile -t _links <<< "${registry_ref[LINK]:-}"
    mapfile -t _files <<< "${registry_ref[FILE]:-}"

    # Before the folder: a link or a menu entry to nothing would be left when the run ends in between.
    for _link in "${_links[@]}"; do
        if [[ -n "$_link" ]]; then
            link_remove "$module_id" "$_link" "$_path" || return 1
        fi
    done

    if [[ -n "${registry_ref[DESKTOP]:-}" ]]; then
        desktop_remove "$module_id" "${registry_ref[DESKTOP]}" || return 1
    fi

    for _file in "${_files[@]}"; do
        if [[ -n "$_file" ]]; then
            files_remove "$module_id" "$_file" || return 1
        fi
    done

    if [[ -n "$_path" ]]; then
        tree_remove "$module_id" "$_path" || return 1
    fi
}

# Checks the recorded paths that strategy_remove deletes without looking at them: __strategy_check_files <id>
# <registry_name>. Returns 1 when one cannot be that of the module (logged).
__strategy_check_files() {
    local module_id="$1"
    local -n registry_ref="$2"

    local -a _files=()
    local _file

    mapfile -t _files <<< "${registry_ref[FILE]:-}"

    for _file in "${_files[@]}"; do
        if [[ -n "$_file" ]]; then
            files_check_path "$module_id" "$_file" || return 1
        fi
    done

    if [[ -n "${registry_ref[INSTALL_PATH]:-}" ]]; then
        registry_check_path "$module_id" "${registry_ref[INSTALL_PATH]}" || return 1
    fi

    if [[ -n "${registry_ref[DESKTOP]:-}" ]]; then
        desktop_check_path "$module_id" "${registry_ref[DESKTOP]}" || return 1
    fi
}

# Prints the rows of strategy_remove_plan for the recorded links, the menu entry, the files of hooks and the install
# folder, and for the programs that run from it (D135).
__strategy_file_rows() {
    local -n registry_ref="$1"

    local -a strategy_running=()
    local _link
    local _file

    while IFS= read -r _link; do
        if [[ -n "$_link" ]]; then
            printf 'link\t%s\n' "$_link"
        fi
    done <<< "${registry_ref[LINK]:-}"

    if [[ -n "${registry_ref[DESKTOP]:-}" ]]; then
        printf 'menu entry\t%s\n' "${registry_ref[DESKTOP]}"
    fi

    while IFS= read -r _file; do
        if [[ -n "$_file" ]]; then
            printf 'file\t%s\n' "$_file"
        fi
    done <<< "${registry_ref[FILE]:-}"

    if [[ -n "${registry_ref[INSTALL_PATH]:-}" ]]; then
        printf 'folder\t%s\n' "${registry_ref[INSTALL_PATH]}"
        tree_find_running "${registry_ref[INSTALL_PATH]}" strategy_running

        if (( ${#strategy_running[@]} > 0 )); then
            printf 'running\t%s\n' "${strategy_running[@]}"
        fi
    fi
}

##
# __strategy_record_hold <id> <registry_name> <hold>
#
# Writes the registry entry of a module again, with HOLD=1 or without HOLD. The rest and the answers stay as they are.
#
# Returns:
#   1 when that fails (logged).
#
# shellcheck disable=SC2034 # the arrays are read through namerefs
__strategy_record_hold() {
    local module_id="$1"
    local -n registry_ref="$2"
    local _hold="$3"

    local -A hold_registry=()
    local -A hold_answers
    local _key

    for _key in "${!registry_ref[@]}"; do
        hold_registry["$_key"]="${registry_ref[$_key]}"
    done

    unset 'hold_registry[HOLD]'

    if (( _hold )); then
        hold_registry[HOLD]=1
    fi

    registry_answers "$module_id" hold_answers || return 1
    registry_write "$module_id" hold_registry hold_answers
}
