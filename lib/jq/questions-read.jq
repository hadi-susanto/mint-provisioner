# Reads a questions.json file that questions-check.jq accepted. Prints NUL-terminated tags and values for each question:
# "name", "type" and "prompt", then "choices", "default", "when" and "limits" when the question has them.
#
# Usage: jq -j -f questions-read.jq questions.json
#
# Example, with | for NUL:
#   {"questions": [{"name": "PORT", "type": "number", "prompt": "Port", "min": 1024, "default": 3306,
#                   "when": {"CUSTOM_PORT": true}}]}
# prints:
#   name|PORT|type|number|prompt|Port|default|3306|when|CUSTOM_PORT<TAB>1|limits|min<TAB>1024|

def record($tag; $value): $tag, "\u0000", $value, "\u0000";

# A JSON value as answer text.
def text: if type == "boolean" then (if . then "1" else "0" end) else tostring end;

# The given fields that the question has, as "field<TAB>value" lines.
def lines($names): . as $question
    | [$names[] | select(. as $name | $question | has($name)) | "\(.)\t\($question[.] | text)"] | join("\n");

# "name" must stay first: __questions_store files every tag after it under that question. The order of the keys in the
# JSON file does not matter.
def records:
    record("name"; .name), record("type"; .type), record("prompt"; .prompt),
    (if has("choices") then record("choices"; [.choices[] | "\(.value)\t\(.label)"] | join("\n"))
        else empty end),
    (if has("default") then
        record("default"; .default | if type == "array" then join(",") else text end) else empty end),
    (if has("when") then
        record("when"; [.when | to_entries[] | "\(.key)\t\(.value | text)"] | join("\n")) else empty end),
    (lines(["min", "max", "pattern"])
        | if . == "" then empty else record("limits"; .) end);

.questions[] | records
