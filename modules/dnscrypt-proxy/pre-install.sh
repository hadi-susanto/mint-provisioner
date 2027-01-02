#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=/dev/null
source "$MP_LIB/core/hook-api.sh"

readonly UNIT=dnscrypt-proxy-resolvconf.service

# This helper of the package enters the proxy into resolvconf. Where systemd-resolved provides that command, it fails at
# every start. The socket of the proxy wants it, so it starts even when it is disabled.
if [[ "$(readlink -f -- "$MP_SYSTEM_ROOT/sbin/resolvconf")" == */resolvectl ]] \
    && mp_record_file "/etc/systemd/system/$UNIT"; then
    sudo systemctl mask "$UNIT"
fi
