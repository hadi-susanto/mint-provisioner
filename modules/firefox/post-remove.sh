#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=/dev/null
source "$MP_LIB/core/log.sh"

log_info "[$MP_ID] the profiles in ~/.mozilla stay; to get the Firefox of the system back:" \
    "sudo apt-get install firefox"
