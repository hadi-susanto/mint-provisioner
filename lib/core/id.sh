#!/usr/bin/env bash
#
# The ID format shared by modules, categories, aliases, tags and vendors: lowercase letters, digits and "-", starting
# with a letter or a digit (D5). This is the only place that holds the pattern.

if [[ -n "${__MP_CORE_ID_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_ID_LOADED=1

##
# id_is_valid <text>
#
# Checks the ID format ^[a-z0-9][a-z0-9-]*$, in ASCII whatever the caller's locale.
#
# Parameters:
#   text    Text to check.
#
# Returns:
#   1 when the text is not a valid ID.
#
id_is_valid() {
    local id_text="$1"
    local LC_ALL=C

    [[ "$id_text" =~ ^[a-z0-9][a-z0-9-]*$ ]]
}
