#!/usr/bin/env bash
#
# Downloads artifacts with aria2c. Texts are read with curl instead (http.sh).

if [[ -n "${__MP_FETCH_DOWNLOAD_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_FETCH_DOWNLOAD_LOADED=1

# shellcheck source=lib/core/log.sh
source "$MP_LIB/core/log.sh"

# -q would hide the reason of a failure too. The aria2.conf of the user could change the folder or run programs.
declare -gra __DOWNLOAD_OPTIONS=(--no-conf -x 4 -s 4 --allow-overwrite=true --auto-file-renaming=false
    --console-log-level=error --summary-interval=0 --download-result=hide)

##
# download_require <id>
#
# Checks that aria2c is installed. mp never installs it on its own (D37).
#
# Parameters:
#   id    Module ID, for errors.
#
# Returns:
#   1 when it is missing (logged with how to install it).
#
download_require() {
    if ! command -v aria2c >/dev/null 2>&1; then
        log_error "[$1] aria2c is not installed; install it with: sudo apt-get install aria2"

        return 1
    fi
}

##
# download_file <id> <url> <dir> <name> [--resume]
#
# Downloads a file into an existing folder. Shows a progress line when stderr is a terminal.
#
# Parameters:
#   id          Module ID, for messages.
#   url         URL of the file.
#   dir         Folder to write to.
#   name        File name in it.
#   --resume    Continues what an earlier run left. Only for a file whose checksum is verified afterwards: a leftover of
#               another file becomes a broken one without an error (D129). Otherwise a leftover is deleted first.
#
# Returns:
#   1 when the file cannot be downloaded (logged).
#   2 when an option is unknown.
#
download_file() {
    local module_id="$1"
    local url="$2"
    local dir="$3"
    local name="$4"
    shift 4

    local -a options=("${__DOWNLOAD_OPTIONS[@]}")
    local resume=0

    while (( $# > 0 )); do
        case "$1" in
            --resume) resume=1 ;;
            *)
                log_error "download_file: unknown option $1"

                return 2
                ;;
        esac

        shift
    done

    if (( resume )); then
        options+=(-c)
    elif ! rm -f -- "$dir/$name" "$dir/$name.aria2"; then
        log_error "[$module_id] cannot delete the earlier download $dir/$name"

        return 1
    fi

    if [[ ! -t 2 ]]; then
        options+=(--show-console-readout=false)
    fi

    log_info "[$module_id] downloading $name"

    if ! aria2c "${options[@]}" -d "$dir" -o "$name" -- "$url" >&2; then
        log_error "[$module_id] cannot download $url"

        return 1
    fi
}
