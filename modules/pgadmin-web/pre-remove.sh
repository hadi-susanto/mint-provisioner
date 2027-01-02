#!/usr/bin/env bash
set -euo pipefail

# The setup of pgAdmin enables it in Apache, which the package does not undo. While pgadmin-desktop is installed, the web
# application would still run.
if [[ -L "$MP_SYSTEM_ROOT/etc/apache2/conf-enabled/pgadmin4.conf" ]]; then
    sudo a2disconf --quiet pgadmin4
    sudo systemctl try-reload-or-restart apache2.service
fi
