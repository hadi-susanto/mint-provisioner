#!/usr/bin/env bash
set -euo pipefail

# Entrypoint linked onto PATH. Finds the clone it belongs to, exports its paths and hands over to the router.
# Defines no functions (see the mp exception in AGENTS.md).

# Old Bash must be able to parse everything up to here, so this guard uses no newer syntax (D1).
if [ "${BASH_VERSINFO[0]}" -lt 4 ] || { [ "${BASH_VERSINFO[0]}" -eq 4 ] && [ "${BASH_VERSINFO[1]}" -lt 4 ]; }; then
    printf '[ERR ] mp needs Bash 4.4 or newer, found %s\n' "$BASH_VERSION" >&2

    exit 1
fi

__mp_path="$(readlink -f -- "${BASH_SOURCE[0]}")"

export MP_ROOT="${__mp_path%/*}"
export MP_CMD="$MP_ROOT/cmd"
export MP_LIB="$MP_ROOT/lib"

# A value that is already set is kept, so mp can be pointed at another catalog (D2). Empty means unset.
export MP_CATEGORIES="${MP_CATEGORIES:-$MP_ROOT/categories}"
export MP_MODULES="${MP_MODULES:-$MP_ROOT/modules}"

exec bash "$MP_CMD/main.sh" "$@"
