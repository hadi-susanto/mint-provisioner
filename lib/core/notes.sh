#!/usr/bin/env bash
#
# The notes of a module: modules/<id>/NOTES.txt, what the user has to know or do after the installation.

if [[ -n "${__MP_CORE_NOTES_LOADED:-}" ]]; then
    return 0
fi

readonly __MP_CORE_NOTES_LOADED=1

##
# notes_print <id>...
#
# Prints the notes of each module that has some, below a line with its ID. The text is shown as it is.
#
# Output:
#   A blank line, the line with the ID, and the indented notes; nothing for a module without notes.
#
notes_print() {
    local module_id
    local file
    local line

    for module_id in "$@"; do
        file="$MP_MODULES/$module_id/NOTES.txt"

        if [[ ! -f "$file" || -L "$file" ]]; then
            continue
        fi

        printf '\nNotes for %s:\n' "$module_id"

        while IFS= read -r line || [[ -n "$line" ]]; do
            printf '%s\n' "${line:+  $line}"
        done < "$file"
    done
}
