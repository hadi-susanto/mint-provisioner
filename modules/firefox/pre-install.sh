#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=/dev/null
source "$MP_LIB/core/hook-api.sh"

# Linux Mint and Ubuntu have a package with this name too. Without the pin, APT would go back to theirs.
mp_record_file /etc/apt/preferences.d/mozilla.pref
cat > "$MP_WORK_DIR/pin" <<'EOF'
Package: firefox*
Pin: origin packages.mozilla.org
Pin-Priority: 1000

Package: firefox*
Pin: release o=Ubuntu
Pin-Priority: -1
EOF
sudo install -m 644 -- "$MP_WORK_DIR/pin" "$MP_SYSTEM_ROOT/etc/apt/preferences.d/mozilla.pref"

# For APT, the version of Mozilla is older than the same one of Linux Mint, and with -y it refuses an older one.
# post-install.sh deletes this again.
if [[ "$MP_ACTION" == "install" ]]; then
    mp_record_file /etc/apt/apt.conf.d/99mp-firefox
    echo 'APT::Get::allow-downgrades "true";' > "$MP_WORK_DIR/downgrades"
    sudo install -m 644 -- "$MP_WORK_DIR/downgrades" "$MP_SYSTEM_ROOT/etc/apt/apt.conf.d/99mp-firefox"
fi
