#!/usr/bin/env bash
set -euo pipefail

# Every question of the module offers the same families.
cat -- "$MP_MODULE_DIR/families.txt"
