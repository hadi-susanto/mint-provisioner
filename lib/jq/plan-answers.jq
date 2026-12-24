# Prints the answers of one module as one JSON object, for the answers column of `mp plan --porcelain` (D62). Each value
# has the JSON type of its question (D72).
#
# Variables:
#   $records    NUL-terminated question name, type and answer text, repeated. The type "missing" stands for a question
#               without an answer. The text of a secret is already masked.
#
# Usage: jq -L lib/jq -nc --rawfile records <file> -f plan-answers.jq
#
# Example, with these records, with | for NUL:
#   PORT|number|3307|TOOLS|multi|shell,router|PASSWORD|secret|***|DATA_DIR|missing||
# prints:
#   {"PORT":3307,"TOOLS":["shell","router"],"PASSWORD":"***","DATA_DIR":null}

include "native";

($records | split("\u0000")) as $fields
| reduce range(0; ($fields | length) - 2; 3) as $index ({};
    $fields[$index + 1] as $type
    | .[$fields[$index]] = if $type == "missing" then null else ($fields[$index + 2] | native($type)) end)
