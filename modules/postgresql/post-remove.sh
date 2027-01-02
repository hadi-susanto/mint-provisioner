#!/usr/bin/env bash
set -euo pipefail

if [[ "$MP_PURGE" == "1" ]]; then
    sudo rm -rf -- "$MP_SYSTEM_ROOT/var/lib/postgresql/18"
else
    echo "The databases of PostgreSQL stay in /var/lib/postgresql/18."
fi
