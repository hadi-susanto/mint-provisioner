#!/usr/bin/env bash
set -euo pipefail

# Answers the questions that the package asks when it is installed. An upgrade keeps the answers that debconf has,
# because the user may have changed them with dpkg-reconfigure.
if [[ "$MP_ACTION" == "install" ]]; then
    # The setup of the package would look for it again and again, without an end.
    if ! command -v "$ANSWER_PACKAGE_MANAGER" >/dev/null; then
        printf '%s is not installed; install it, or choose another package manager\n' "$ANSWER_PACKAGE_MANAGER" >&2

        exit 1
    fi

    skip_confirm=false

    if [[ "$ANSWER_SKIP_CONFIRM" == "1" ]]; then
        skip_confirm=true
    fi

    sudo debconf-set-selections <<< "apt-fast apt-fast/aptmanager select $ANSWER_PACKAGE_MANAGER
apt-fast apt-fast/maxdownloads string $ANSWER_CONNECTIONS
apt-fast apt-fast/dlflag boolean $skip_confirm"
fi
