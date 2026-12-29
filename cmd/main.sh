#!/usr/bin/env bash
set -euo pipefail

# Router: picks the command from the first word and runs its script. Only implemented commands are listed (D10).

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"

##
# __parse_args <options_name> <args_name> [arg...]
#
# Stores the command in options[CMD] and the words after it in args. No word selects help, and so does a leading
# -h or --help, whose following words go to help (mp -h <command> is mp help <command>).
#
# Returns:
#   2 when the first word is any other option.
#
# shellcheck disable=SC2034 # options_ref and args_ref fill the caller's arrays
__parse_args() {
    local -n options_ref="$1"
    local -n args_ref="$2"
    shift 2

    options_ref=(
        [CMD]="help"
    )

    args_ref=()

    if (( $# == 0 )); then
        return 0
    fi

    case "$1" in
        -h | --help)
            shift
            ;;
        -*)
            log_error "Unknown option: $1. Run 'mp help' for usage."

            return 2
            ;;
        *)
            options_ref[CMD]="$1"
            shift
            ;;
    esac

    args_ref=("$@")
}

main() {
    local -A options
    local -a args

    __parse_args options args "$@" || return $?

    case "${options[CMD]}" in
        help)
            exec bash "$MP_CMD/help.sh" "${args[@]}"
            ;;
        hold)
            exec bash "$MP_CMD/hold.sh" hold "${args[@]}"
            ;;
        info)
            exec bash "$MP_CMD/info.sh" "${args[@]}"
            ;;
        install)
            exec bash "$MP_CMD/install.sh" "${args[@]}"
            ;;
        list)
            exec bash "$MP_CMD/list.sh" "${args[@]}"
            ;;
        outdated)
            exec bash "$MP_CMD/outdated.sh" "${args[@]}"
            ;;
        plan)
            exec bash "$MP_CMD/plan.sh" "${args[@]}"
            ;;
        questions)
            exec bash "$MP_CMD/questions.sh" "${args[@]}"
            ;;
        remove)
            exec bash "$MP_CMD/remove.sh" "${args[@]}"
            ;;
        unhold)
            exec bash "$MP_CMD/hold.sh" unhold "${args[@]}"
            ;;
        upgrade)
            exec bash "$MP_CMD/upgrade.sh" "${args[@]}"
            ;;
        *)
            log_error "Unknown command: ${options[CMD]}. Run 'mp help' for the list of commands."

            return 2
            ;;
    esac
}

main "$@"
