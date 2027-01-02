#!/usr/bin/env bash
set -euo pipefail

if [[ "$MP_PURGE" == "1" ]]; then
    sudo rm -rf -- "$MP_SYSTEM_ROOT/var/lib/pgadmin" "$MP_SYSTEM_ROOT/var/log/pgadmin"
else
    echo "The accounts and settings of pgAdmin stay in /var/lib/pgadmin."
fi

echo "Apache stays too. To remove it, when nothing else needs it: sudo apt-get remove apache2"
