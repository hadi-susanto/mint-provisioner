#!/usr/bin/env bash
set -euo pipefail

# The package would add the repository a second time, with another key, and APT then refuses both.
sudo debconf-set-selections <<< "$ANSWER_CHANNEL $ANSWER_CHANNEL/add-microsoft-repo boolean false"
