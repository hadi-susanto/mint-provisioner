# Reads a registry/<id>.answers.json file. Prints the name and value of every answer, each NUL-terminated. Fails without
# records when the file is anything but one object of NAME: "text" pairs.
#
# Usage: jq -sj -f registry-read.jq <id>.answers.json
#
# Example, with | for NUL:
#   {"CHANNEL": "code", "TOOLS": ""}
# prints:
#   CHANNEL|code|TOOLS||

if length == 1 and (.[0] | type == "object" and (to_entries | all(
    (.key | test("^[A-Z][A-Z0-9_]*$"))
    and (.value | type == "string" and (explode | all(. != 0)))
)))
then .[0] | to_entries[] | .key, "\u0000", .value, "\u0000"
else error("not an object of answers")
end
