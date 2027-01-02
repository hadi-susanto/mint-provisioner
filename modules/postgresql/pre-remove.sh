#!/usr/bin/env bash
set -euo pipefail

# The package asks whether its databases go too.
if [[ "$MP_PURGE" == "1" ]]; then
    sudo debconf-set-selections <<< "postgresql-18 postgresql-18/postrm_purge_data boolean true"
fi
