#!/usr/bin/env bash
set -euo pipefail

if [[ "$MP_PURGE" == "1" ]]; then
    sudo rm -rf -- "$MP_SYSTEM_ROOT/var/lib/mongodb" "$MP_SYSTEM_ROOT/var/log/mongodb"
else
    echo "The databases of MongoDB stay in /var/lib/mongodb."
fi
