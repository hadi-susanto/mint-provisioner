#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"

readonly LINK=/etc/systemd/user/default.target.wants/onedrive.service

# The package of Ubuntu starts the service for every user, who then sees errors until they have logged in.
if [[ -L "$MP_SYSTEM_ROOT$LINK" ]]; then
    log_warn "[$MP_ID] the service starts for every user, also before the login; to change that: sudo rm $LINK"
fi
