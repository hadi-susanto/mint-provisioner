#!/usr/bin/env bash
set -euo pipefail

if [[ "$MP_PURGE" == "1" ]]; then
    sudo rm -rf -- "$MP_SYSTEM_ROOT/var/lib/docker" "$MP_SYSTEM_ROOT/var/lib/containerd"
else
    echo "The images, containers and volumes of Docker stay in /var/lib/docker and /var/lib/containerd."
fi
