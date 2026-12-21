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
  help    Show this overview or the help of a command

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

    local arg

    options_ref=(
        [TOPIC]=""
    )

    args_ref=()

    for arg in "$@"; do
        case "$arg" in
            -h | --help)
                args_ref+=("help")
                ;;
            -*)
                log_error "Unknown option: $arg. Run 'mp help help' for usage."

                return 2
                ;;
            *)
                args_ref+=("$arg")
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
