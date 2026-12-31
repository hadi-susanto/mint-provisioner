#!/usr/bin/env bash
set -euo pipefail

# All help text: the overview and one section per command. A spec that adds a command adds its section here and
# its line in the overview, in the same change as its router line (D10).

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"

__print_overview() {
    cat <<'EOF'
Usage: mp <command> [options]

Commands:
  help       Show this overview or the help of a command
  hold       Keep installed modules at their version
  info       Show the details of modules
  install    Install modules
  list       List the modules
  outdated   Show which installed modules have a newer version
  plan       Show what installing modules would do
  questions  Show what installing modules would ask
  remove     Remove modules
  unhold     Let modules on hold be upgraded again
  upgrade    Upgrade installed modules that have a newer version

Run 'mp help <command>' or 'mp <command> --help' for the help of a command.
EOF
}

__print_help_help() {
    cat <<'EOF'
Usage: mp help [<command>]

Shows the overview of mp, or the help of one command.

The help of a command is also printed by 'mp <command> --help' and 'mp <command> -h'.
EOF
}

__print_hold_help() {
    cat <<'EOF'
Usage: mp hold <id|alias>...

Keeps modules that were installed with mp at their version: 'mp upgrade' skips them, and 'mp install --force' and
'mp remove' refuse to change them. 'mp unhold' ends the hold. Starts without a confirmation.

Options:
  -h, --help  Show this help

Packages are put on hold with 'apt-mark hold', which needs sudo, so 'apt upgrade' keeps them too. A module is on hold
when any of its packages is, also when that was done without mp.

Nothing is changed when a module has a problem, such as one that is not installed.

Exit status: 1 when a module has a problem or fails, 2 on a usage error or a module that is not found, 130 after Ctrl-C.
EOF
}

__print_unhold_help() {
    cat <<'EOF'
Usage: mp unhold <id|alias>...

Ends the hold of modules, so that they can be upgraded, installed again and removed. Starts without a confirmation.

Options:
  -h, --help  Show this help

For packages, this ends every hold of 'apt-mark hold' on them, also one that was set without mp, and needs sudo. It also
works for a module that is not installed any more, or is no longer in the catalog.

Exit status: 1 when a module has a problem or fails, 2 on a usage error or a module that is not found, 130 after Ctrl-C.
EOF
}

__print_list_help() {
    cat <<'EOF'
Usage: mp list [--category <id>] [--tag <tag>] [--vendor <vendor>] [--installed] [--porcelain]

Lists the modules, sorted by ID. Filters combine: a module must pass all of them.

Options:
  --category <id>    Only modules of this category
  --tag <tag>        Only modules with this tag
  --vendor <vendor>  Only modules of this vendor
  --installed        Only modules that are installed
  --porcelain        Tab-separated rows without a header, for scripts
  -h, --help         Show this help

Porcelain columns: id, category, name, vendor, tags, aliases, source, strategy, description.
Tags and aliases are comma-joined; an empty vendor, tags or aliases is -.

Exit status: 1 when a module of the catalog is invalid or --installed cannot check one, 2 on a usage error or an unknown
category.
EOF
}

__print_info_help() {
    cat <<'EOF'
Usage: mp info <id|alias>... [--latest] [--porcelain]

Shows the details of one or more modules, in the order given.

Options:
  --latest     Also show the latest version of installed modules
  --porcelain  One id<TAB>key<TAB>value row per value, keys as in module.conf, for scripts
  -h, --help   Show this help

Each question of a module adds a porcelain row with the key QUESTION and the question's name. The row INSTALLED is 1 or
0; an installed module adds INSTALLED_VERSION, RECORDED_VERSION and INSTALLED_AT when they are known. The installed and
the recorded version differ when the module was updated without mp. --latest adds LATEST_VERSION. HELD is 1 for a module
on hold, else 0; one that was not installed with mp has no such row.

Exit status: 1 when a module asked for is invalid, or its installed state or latest version cannot be found out, 2 on a
usage error or a module that is not found.
EOF
}

__print_install_help() {
    cat <<'EOF'
Usage: mp install <id|alias>... [-y] [--non-interactive] [--force] [--set <id>.<name>=<value>]...
                  [--set-file <id>.<name>=<path>]... [--answers <file>]

Installs modules. Asks their questions, shows the plan, and starts after a confirmation. 'mp plan' shows the plan only.

Options:
  -y, --yes                    Do not ask for the confirmation
  --non-interactive            Do not ask anything; needs -y, and an answer for every question
  --force                      Install modules that are already installed again
  --set <id>.<name>=<value>    Use this answer; may repeat, and wins over --answers
  --set-file <id>.<name>=<path>
                               Use the first line of a file as the answer to a secret; may repeat
  --answers <file>             Use the answers of a JSON file: { "<id>": { "<NAME>": <value> } }
  -h, --help                   Show this help

--non-interactive covers only the questions of mp: APT, debconf and dpkg may still ask. APT removes installed packages
that conflict with the new ones, and the plan cannot show them. Packages are downloaded with apt-fast when it is
installed.

Nothing is installed when a module has a problem before the confirmation. After it, a module that fails does not stop
the others. A module on hold is not changed, also not with --force; 'mp unhold' ends the hold.

Exit status: 1 when a module fails, the confirmation is refused or a prompt is cancelled, 2 on a usage error, a wrong or
missing answer, a module that is not found, or no terminal to ask for the confirmation, 130 after Ctrl-C.
EOF
}

__print_outdated_help() {
    cat <<'EOF'
Usage: mp outdated [<id|alias>...] [--jobs <n>] [--porcelain]

Shows the installed and the latest version of modules that were installed with mp; without arguments, of all of them.
Never asks, needs no sudo and changes nothing. Like 'apt list --upgradable', it reads the package lists that APT has;
'sudo apt-get update' updates them. Releases are looked up on GitHub and GitLab, several at a time.

Options:
  --jobs <n>   Look up at most this many releases at the same time, 1 to 16; 6 without this option
  --porcelain  One id<TAB>installed<TAB>latest row per outdated module, for scripts
  -h, --help   Show this help

States:
  up-to-date  There is no newer version
  outdated    There is a newer version
  held        There is a newer version, but the module is on hold; 'mp unhold' ends that
  error       The check failed; the message says why

A module that is not installed, or was not installed by mp, is left out with a warning.

Environment: MP_GITHUB_TOKEN or GITHUB_TOKEN, and MP_GITLAB_TOKEN or GITLAB_TOKEN, are used for the API of GitHub and of
gitlab.com. They are not needed, but raise the number of requests that are allowed.

Exit status: 1 when a check failed, 2 on a usage error or a module that is not found. Outdated modules are no failure.
EOF
}

__print_plan_help() {
    cat <<'EOF'
Usage: mp plan <id|alias>... [--force] [--set <id>.<name>=<value>]... [--set-file <id>.<name>=<path>]...
               [--answers <file>] [--porcelain]

Shows what 'mp install' would do with the same arguments. Never asks and changes nothing.

Options:
  --force                      Install modules that are already installed again
  --set <id>.<name>=<value>    Use this answer; may repeat, and wins over --answers
  --set-file <id>.<name>=<path>
                               Use the first line of a file as the answer to a secret; may repeat
  --answers <file>             Use the answers of a JSON file: { "<id>": { "<NAME>": <value> } }
  --porcelain                  Tab-separated rows without a header, for scripts
  -h, --help                   Show this help

The action is install, skip (already installed) or reinstall (with --force). An answer that is still missing is shown
as NAME=?, and a secret as NAME=***.

Porcelain columns: id, action, source, strategy, answers.
The answers are one JSON object, or - when there are none; a missing answer is null and a secret is "***".

Exit status: 1 when a module asked for is left out because of an error or an answer cannot be checked, 2 on a usage
error, a wrong answer or a module that is not found.
EOF
}

__print_questions_help() {
    cat <<'EOF'
Usage: mp questions <id|alias>... [--json] [--set <id>.<name>=<value>]... [--answers <file>]

Shows the questions of one or more modules and their current defaults: the given answer, else the one recorded by the
last install, else the default of the module. Never asks and changes nothing.

Options:
  --json                      One JSON document, with the choices of each question
  --set <id>.<name>=<value>   Use this answer; may repeat, and wins over --answers
  --answers <file>            Use the answers of a JSON file: { "<id>": { "<NAME>": <value> } }
  -h, --help                  Show this help

A default is - when there is none; that of a confirm is 1 or 0. Use --json to see which values --set accepts.

Exit status: 1 when a module asked for is left out because of an error or an answer cannot be checked, 2 on a usage
error, a wrong answer or a module that is not found.
EOF
}

__print_remove_help() {
    cat <<'EOF'
Usage: mp remove <id|alias>... [-y] [--non-interactive] [--purge]

Removes what 'mp install' recorded: the packages, the repository that mp added, and the install folder, links and menu
entry. Shows the plan, and starts after a confirmation. Software that was not installed with mp is skipped.

Options:
  -y, --yes          Do not ask for the confirmation, also not for the word PURGE
  --non-interactive  Do not ask anything; needs -y
  --purge            Also delete the configuration and data of the software; asks for the word PURGE
  -h, --help         Show this help

The plan lists the programs that run from an install folder. The question then asks whether to remove them anyway; -y
removes them with a warning.

A module that is no longer in the catalog can be removed by its exact ID. A module on hold is not removed; 'mp unhold'
ends the hold.

APT also removes the packages that depend on the removed ones; the plan lists them. With --purge, APT deletes their
configuration files too. --non-interactive covers only the questions of mp: APT, debconf and dpkg may still ask.

--purge works only together with the removal. After a plain 'mp remove', install the module again to purge it.

Nothing is removed when a module has a problem before the confirmation. After it, a module that fails does not stop the
others, and stays recorded: run the same command again to finish.

Exit status: 1 when a module fails or the confirmation is refused, 2 on a usage error, a module that is not found, or no
terminal to ask for the confirmation, 130 after Ctrl-C.
EOF
}

__print_upgrade_help() {
    cat <<'EOF'
Usage: mp upgrade [<id|alias>...] [-y] [--non-interactive]

Upgrades modules that were installed with mp and have a newer version; without arguments, all of them. Shows the
versions and starts after a confirmation. 'mp outdated' shows the versions only.

Options:
  -y, --yes          Do not ask for the confirmation
  --non-interactive  Do not ask anything; needs -y
  -h, --help         Show this help

Uses the answers of the last install, and never asks for new ones; 'mp install --force' does. Package lists that are
more than 7 days old are updated first, so sudo may ask for the password before the confirmation.

A program from an archive is not upgraded while it runs: close it first. Some modules allow it.

A module on hold is skipped. When a named module has a problem before the confirmation, nothing is upgraded; without
arguments, the others are. --non-interactive covers only the questions of mp: sudo, APT, debconf and dpkg may still ask.

Exit status: 1 when a module fails or the confirmation is refused, 2 on a usage error, a module that is not found, or no
terminal to ask for the confirmation, 130 after Ctrl-C.
EOF
}

##
# __print_command_help <command>
#
# Prints the help section of one command.
#
# Returns:
#   2 when the command is unknown.
#
__print_command_help() {
    local command="$1"

    case "$command" in
        help)
            __print_help_help
            ;;
        hold)
            __print_hold_help
            ;;
        info)
            __print_info_help
            ;;
        install)
            __print_install_help
            ;;
        list)
            __print_list_help
            ;;
        outdated)
            __print_outdated_help
            ;;
        plan)
            __print_plan_help
            ;;
        questions)
            __print_questions_help
            ;;
        remove)
            __print_remove_help
            ;;
        unhold)
            __print_unhold_help
            ;;
        upgrade)
            __print_upgrade_help
            ;;
        *)
            log_error "Unknown command: $command. Run 'mp help' for the list of commands."

            return 2
            ;;
    esac
}

##
# __parse_args <options_name> <args_name> [arg...]
#
# Stores the requested command, if any, in options[TOPIC]. -h or --help asks for the help of help itself.
#
# Returns:
#   2 on an unknown option or more than one command.
#
# shellcheck disable=SC2034 # options_ref and args_ref fill the caller's arrays
__parse_args() {
    local -n options_ref="$1"
    local -n args_ref="$2"
    shift 2

    local _arg

    options_ref=(
        [TOPIC]=""
    )

    args_ref=()

    for _arg in "$@"; do
        case "$_arg" in
            -h | --help)
                args_ref+=("help")
                ;;
            -*)
                log_error "Unknown option: $_arg. Run 'mp help help' for usage."

                return 2
                ;;
            *)
                args_ref+=("$_arg")
                ;;
        esac
    done

    if (( ${#args_ref[@]} > 1 )); then
        log_error "Too many arguments: ${args_ref[*]}. Run 'mp help help' for usage."

        return 2
    fi

    if (( ${#args_ref[@]} == 1 )); then
        options_ref[TOPIC]="${args_ref[0]}"
    fi
}

# shellcheck disable=SC2034 # args is filled and checked by __parse_args through a nameref
main() {
    local -A options
    local -a args

    __parse_args options args "$@" || return $?

    if [[ -z "${options[TOPIC]}" ]]; then
        __print_overview

        return 0
    fi

    __print_command_help "${options[TOPIC]}"
}

main "$@"
