# Reads an --answers file: one object of { "<id>": { "<NAME>": <value> } } (D55). Prints four NUL-terminated records per
# answer: module, name, JSON type and text; a list is comma-joined. A module that is not an object has the type
# "not-an-object", and a value that no question accepts keeps its type or is "invalid". Fails without output when the
# file is not one JSON object.
#
# Usage: jq -sj -f answers-read.jq answers.json
#
# Example, with | for NUL:
#   {"mysql": {"PORT": 3307, "TOOLS": ["shell", "router"]}, "vscode": 5}
# prints:
#   mysql|PORT|number|3307|mysql|TOOLS|array|shell,router|vscode||not-an-object||

# An item of a list that can be comma-joined.
def item: type == "string" and (contains(",") or contains("\u0000") | not);

def record($module; $name; $type; $text):
    ($module, $name, $type, $text) | gsub("\u0000"; "?"), "\u0000";

if length != 1 or (.[0] | type) != "object" then "" | halt_error(5) else .[0] end
| to_entries[] | .key as $module
| if .value | type != "object" then record($module; ""; "not-an-object"; "")
else .value | to_entries[] | .key as $name | .value
    | if type == "string" and (contains("\u0000") | not) then record($module; $name; "string"; .)
    elif type == "array" and all(.[]; item) and (length == 0 or . != [""]) then
        record($module; $name; "array"; join(","))
    elif type == "number" or type == "boolean" then record($module; $name; type; tostring)
    else record($module; $name; "invalid"; "") end
end
