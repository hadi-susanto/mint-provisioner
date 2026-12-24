# Shared by the programs that print answers. Not run on its own: use `jq -L lib/jq` and `include "native";`.
#
# Example: "3307" | native("number") gives 3307, and "shell,router" | native("multi") gives ["shell","router"].

# Answer text in the JSON type of the question.
def native($type):
    if $type == "number" then tonumber
    elif $type == "confirm" then . == "1"
    elif $type == "multi" then split(",")
    else . end;
