#!/usr/bin/env bash
set -euo pipefail

printf '%s\n' "TLP replaced power-profiles-daemon, which the desktop uses for its power modes. To get it back:" \
    "  sudo apt-get install power-profiles-daemon"
