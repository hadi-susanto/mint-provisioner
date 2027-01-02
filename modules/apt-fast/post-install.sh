#!/usr/bin/env bash
set -euo pipefail

# APT does not set up a package again that it has already, so a reinstall with other answers would change nothing.
if [[ "$MP_ACTION" == "install" ]]; then
    sudo dpkg-reconfigure --frontend=noninteractive apt-fast
fi
