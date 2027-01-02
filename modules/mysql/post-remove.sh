#!/usr/bin/env bash
set -euo pipefail

if [[ "$MP_PURGE" == "1" ]]; then
    sudo rm -rf -- "$MP_SYSTEM_ROOT/var/lib/mysql"
else
    echo "The databases of MySQL stay in /var/lib/mysql."
fi
