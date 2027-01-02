#!/usr/bin/env bash
set -euo pipefail

# The package asks whether its databases go too.
if [[ "$MP_PURGE" == "1" ]]; then
    sudo debconf-set-selections <<< "mysql-community-server mysql-community-server/remove-data-dir boolean true"
fi
