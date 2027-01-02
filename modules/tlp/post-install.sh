#!/usr/bin/env bash
set -euo pipefail

# The package only enables the service, which would then start with the next boot. An upgrade leaves it as it is, because
# the user may have turned it off.
if [[ "$MP_ACTION" == "install" ]]; then
    sudo systemctl enable --now tlp.service
fi
