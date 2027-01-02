#!/usr/bin/env bash
set -euo pipefail

if [[ "$MP_PURGE" == "1" ]]; then
    sudo rm -rf -- "$MP_SYSTEM_ROOT/var/lib/redis" "$MP_SYSTEM_ROOT/var/log/redis"
else
    echo "The data of Redis stays in /var/lib/redis."
fi
