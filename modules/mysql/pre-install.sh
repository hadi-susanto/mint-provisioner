#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"
# shellcheck source=/dev/null
source "$MP_LIB/pkg/dpkg.sh"

# MySQL would take over the data of the other server, which it cannot always read.
__refuse_other_server() {
    local package
    local status

    for package in mysql-server-core-8.0 mysql-server-core-8.4 mariadb-server-core; do
        status=0
        dpkg_installed "$package" || status=$?

        if (( status == 0 )); then
            log_error "[$MP_ID] the server of the distribution is installed ($package);" \
                "back up its databases and remove it first"

            return 1
        fi

        if (( status != 1 )); then
            return "$status"
        fi
    done
}

# The setup of the package quotes other characters wrongly, and debconf reads a backslash as its own.
__check_password() {
    local password="$1"
    local LC_ALL=C

    if [[ ! "$password" =~ ^[[:print:]]*$ || "$password" == *\\* ]]; then
        log_error "[$MP_ID] the root password may have only ASCII characters that can be printed, and no backslash"

        return 1
    fi
}

# Answers the questions that the package asks when it is installed.
main() {
    local data="$MP_SYSTEM_ROOT/var/lib/mysql"
    local password="${ANSWER_ROOT_PASSWORD:-}"

    if [[ "$MP_ACTION" != "install" ]]; then
        return 0
    fi

    __refuse_other_server || return $?
    __check_password "$password" || return $?

    if [[ -d "$data" || -L "$data" ]]; then
        log_warn "[$MP_ID] /var/lib/mysql is there already; its databases, accounts and passwords stay as they are"
        password=""
    fi

    sudo debconf-set-selections <<< "mysql-community-server mysql-community-server/data-dir note
mysql-community-server mysql-community-server/root-pass password $password
mysql-community-server mysql-community-server/re-root-pass password $password"
}

main "$@"
