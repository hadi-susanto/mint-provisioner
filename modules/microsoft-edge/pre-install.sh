#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=/dev/null
source "$MP_LIB/core/hook-api.sh"

defaults=/etc/default/microsoft-edge

if [[ "$ANSWER_CHANNEL" != "stable" ]]; then
    defaults+="-$ANSWER_CHANNEL"
fi

# The package would add its repository a second time, under another address.
if mp_record_file "$defaults"; then
    echo 'repo_add_once="false"' > "$MP_WORK_DIR/defaults"
    sudo install -m 644 -- "$MP_WORK_DIR/defaults" "$MP_SYSTEM_ROOT$defaults"
fi
