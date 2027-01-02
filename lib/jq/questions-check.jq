# Validates a questions.json file for questions_load: prints one line per problem, and nothing when the file is valid.
# What needs Bash, a pattern and whether a default is a valid answer, is checked in questions.sh.
#
# Usage: jq -rs -f questions-check.jq questions.json
#
# Example:
#   {"questions": [{"name": "PORT", "type": "number", "prompt": "Port", "min": 9, "max": 1},
#                  {"name": "size", "type": "text", "prompt": "Size"}]}
# prints:
#   PORT: min is greater than max
#   size: name must be capital letters, digits and _, starting with a letter

# One line of text: not empty, no control characters.
def line: type == "string" and . != "" and (explode | all(. >= 32 and . != 127));

# A whole number that Bash can compare. tostring keeps 3306.0 and 1e3 recognizable.
def whole: type == "number" and (tostring | test("\\A(0|-?[1-9][0-9]{0,17})\\z"));
def count: whole and . >= 0;

# The fields each type may use, besides the common ones.
def fields: {
    choice: ["choices", "default"],
    multi: ["choices", "default", "min", "max"],
    text: ["default", "min", "max", "pattern"],
    number: ["default", "min", "max"],
    confirm: ["default"],
    secret: ["min", "max"]
};

# Input: the value of "choices".
def choice_problems:
    if type != "array" or length == 0 then "choices must be a list with at least one choice"
    else
        (.[]
            | if type != "object" or (keys != ["label", "value"]) then
                "a choice must have a value and a label, and nothing else"
            elif (.value | line | not) or (.value | contains(",")) then
                "a choice value must be one line of text without a comma"
            elif .label | line | not then "a choice label must be one line of text"
            else empty end),
        ([.[] | objects | .value | strings] | group_by(.)[] | select(length > 1)
            | "choice \(.[0] | tojson) is listed twice")
    end;

# Input: the value of "default". A parameter named $type would replace the function type in the body.
def default_problems($kind):
    if $kind == "choice" or $kind == "text" then
        if line then empty else "default must be one line of text" end
    elif $kind == "number" then if whole then empty else "default must be a whole number" end
    elif $kind == "confirm" then if type == "boolean" then empty else "default must be true or false" end
    elif type == "array" and all(.[]; line and (contains(",") | not)) then empty
    else "default must be a list of choice values" end;

# Input: the value of "when".
def when_problems($earlier):
    if type != "object" or length == 0 then "when must be an object with at least one question name"
    else to_entries[] | . as $entry
        | (first($earlier[] | select(.name == $entry.key)) // null) as $other
        | if $other == null then "when names \($entry.key | tojson), which is not an earlier question"
        elif $other.type == "secret" then "when cannot depend on \($entry.key), a secret"
        elif $other.type == "confirm" and ($entry.value | type != "boolean") then
            "when: \($entry.key) must be true or false"
        elif $other.type == "number" and ($entry.value | whole | not) then
            "when: \($entry.key) must be a whole number"
        elif ($other.type == "text" or $other.type == "choice" or $other.type == "multi")
            and ($entry.value | line | not) then "when: \($entry.key) must be one line of text"
        elif ($other.type == "choice" or $other.type == "multi") and ($other.choices | type == "array")
            and ([$other.choices[] | objects | .value] | index([$entry.value]) == null) then
            "when: \($entry.value | tojson) is not a choice of \($entry.key)"
        else empty end
    end;

# Input: a question.
def limit_problems($kind):
    . as $question
    | (["min", "max"][] as $name
        | select($question | has($name))
        | $question[$name]
        | if $kind == "number" then if whole then empty else "\($name) must be a whole number" end
        elif count then empty
        else "\($name) must be a whole number, 0 or more" end),
    (if (.min | type) == "number" and (.max | type) == "number" and .min > .max then "min is greater than max"
        else empty end);

# Input: a question with a known type.
def type_problems($earlier):
    .type as $type
    | (keys - ["name", "type", "prompt", "when"] - fields[$type] | .[]
        | "unknown field \(tojson) for the type \($type)"),
    (if has("choices") and ($type == "choice" or $type == "multi") then .choices | choice_problems
        else empty end),
    (if has("default") and $type != "secret" then .default | default_problems($type) else empty end),
    limit_problems($type),
    (if has("pattern") and $type == "text" and (.pattern | line | not) then
        "pattern must be one line of text" else empty end),
    (if has("when") then .when | when_problems($earlier) else empty end);

# Input: one item of the list. $earlier holds the questions before it.
def problems($earlier):
    if type != "object" then "must be an object"
    else
        (.name as $name
            | if ($name | type) != "string" or ($name | test("\\A[A-Z][A-Z0-9_]*\\z") | not) then
                "name must be capital letters, digits and _, starting with a letter"
            elif any("VERSION", "UBUNTU_CODENAME", "UBUNTU_VERSION"; . == $name) then "the name \($name) is reserved"
            elif any($earlier[]; .name == $name) then "the name is used twice"
            else empty end),
        (if .prompt | line then empty else "prompt must be one line of text" end),
        (if (.type | type) == "string" and (.type as $type | fields | has($type)) then
            type_problems($earlier)
        else "type must be one of \(fields | keys_unsorted | join(", "))" end)
    end;

if length != 1 or (.[0] | type) != "object" or (.[0] | keys) != ["questions"]
    or (.[0].questions | type) != "array" or (.[0].questions | length) == 0 then
    "must be one object with a \"questions\" list that is not empty"
else
    .[0].questions as $all
    | range($all | length) as $index
    | $all[$index]
    | (if type == "object" and (.name | line) then .name else "question \($index + 1)" end) as $label
    | "\($label): \(problems($all[:$index] | map(objects)))"
end
