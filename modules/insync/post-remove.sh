#!/usr/bin/env bash
set -euo pipefail

# The package makes APT trust its key for every repository, and leaves the key behind.
if ! grep -rqsF insynchq.gpg "$MP_SYSTEM_ROOT/etc/apt/sources.list.d"; then
    sudo rm -f -- "$MP_SYSTEM_ROOT/etc/apt/trusted.gpg.d/insynchq.gpg"
fi
