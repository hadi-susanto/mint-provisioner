#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=/dev/null
source "$MP_LIB/core/hook-api.sh"

defaults=/etc/default/google-chrome

if [[ "$ANSWER_CHANNEL" != "stable" ]]; then
    defaults+="-$ANSWER_CHANNEL"
fi

# The package would add its repository a second time, with another key, and APT then refuses both.
if mp_record_file "$defaults"; then
    echo 'repo_add_once="false"' > "$MP_WORK_DIR/defaults"
    sudo install -m 644 -- "$MP_WORK_DIR/defaults" "$MP_SYSTEM_ROOT$defaults"
fi
