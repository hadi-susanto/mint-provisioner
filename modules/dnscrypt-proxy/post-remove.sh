#!/usr/bin/env bash
set -euo pipefail

printf '%s\n' "If a network connection uses the address of the proxy as its DNS server, set it back to automatic DNS." \
    "Until then, it cannot resolve names."
