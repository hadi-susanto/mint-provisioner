# Prints the `mp questions --json` entry of one module: its questions as written in questions.json (D71), with the
# choices from choices.sh and the current defaults.
#
# Variables:
#   $id         Module ID.
#   $records    NUL-terminated kind, question name and text, repeated. The kind is "choices", with "value<TAB>label"
#               lines, or "default", with the answer as text.
#
# Usage: jq -nc --arg id <id> --rawfile records <file> -f questions-entry.jq [questions.json] </dev/null
# Without the file, the module has no questions.
#
# Example, with the ID fonts and these records, with | for NUL and \n for a newline:
#   choices|FAMILY|Hack<TAB>Hack\nMeslo<TAB>Meslo LG|default|FAMILY|Meslo|
# and this file:
#   {"questions": [{"name": "FAMILY", "type": "choice", "prompt": "Which family?", "default": "Hack"}]}
# prints, on one line:
#   {"id":"fonts","questions":[{"name":"FAMILY","type":"choice","prompt":"Which family?","default":"Meslo",
#   "choices":[{"value":"Hack","label":"Hack"},{"value":"Meslo","label":"Meslo LG"}]}]}

# Answer text in the JSON type of the question.
def native($type):
    if $type == "number" then tonumber
    elif $type == "confirm" then . == "1"
    elif $type == "multi" then split(",")
    else . end;

# The records as { "choices": { NAME: text }, "default": { NAME: text } }.
($records | split("\u0000")) as $fields
| (reduce range(0; ($fields | length) - 2; 3) as $index ({};
    .[$fields[$index]][$fields[$index + 1]] = $fields[$index + 2])) as $current
| { id: $id, questions: [inputs | .questions[]
    | .type as $type
    | $current.choices[.name] as $choices
    | $current.default[.name] as $default
    | if has("choices") or $choices == null then .
        else .choices = [$choices | split("\n")[] | split("\t") | { value: .[0], label: .[1] }] end
    | if $default == null then del(.default) else .default = ($default | native($type)) end] }
