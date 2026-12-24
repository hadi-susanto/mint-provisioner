# Checks the names of local variables (AGENTS.md, "Nameref Shadowing") and prints one line per problem.
#
# Usage: awk -f naming.awk <bash file>...

function report(text) {
    printf "%s: %s: %s\n", file, name, text
}

# Whether the body passes a variable to a command by its bare name.
function passed_on(variable) {
    return match(body, "(^|[ \n])" variable "([ ;)\n]|$)") > 0
}

function check_function(    i, variable, receives) {
    receives = refs > 0

    for (i = 1; i <= count; i++) {
        if (locals[i] ~ /^_.*_name$/) {
            receives = 1
        }
    }

    for (i = 1; i <= count; i++) {
        variable = locals[i]

        if (variable ~ /_ref$/) {
            report(variable " is not a nameref, so it must not end in _ref")
        } else if (variable ~ /^(module|category)_id$/) {
            if (passed_on(variable)) {
                report(variable " must not be passed by name")
            }
        } else if (variable ~ /^_/) {
            if (!receives) {
                report(variable " needs no underscore: the function receives no variable name")
            } else if (passed_on(variable)) {
                report(variable " must not be passed by name; use two words without an underscore")
            }
        } else if (receives && !(variable ~ /_/ && passed_on(variable))) {
            report(variable " must start with an underscore, because the function receives a variable name")
        }
    }

    for (i = 1; i <= refs; i++) {
        if (nameref[i] !~ /^[a-z].*_ref$/) {
            report(nameref[i] " is a nameref, so it must end in _ref")
        } else if (passed_on(nameref[i])) {
            report(nameref[i] " must not be passed by name; pass the original name")
        }
    }
}

FNR == 1 {
    file = FILENAME
    name = ""
}

/^[a-z_][a-z0-9_]*\(\) \{$/ {
    name = $1
    sub(/\(\)/, "", name)
    body = ""
    count = 0
    refs = 0
    next
}

name == "" {
    next
}

/^\}$/ {
    check_function()
    name = ""
    next
}

/^[ ]*#/ {
    next
}

/^[ ]*local / {
    line = $0
    sub(/^[ ]*local /, "", line)
    is_ref = line ~ /^-n /
    sub(/^-[a-zA-Z]+ /, "", line)
    sub(/[^a-zA-Z0-9_].*$/, "", line)

    if (is_ref) {
        nameref[++refs] = line
    } else if (line ~ /^[a-z_]/) {
        locals[++count] = line
    }

    next
}

{
    line = $0

    # Builtins and arithmetic use bare names of the current function, which cannot be shadowed.
    gsub(/\(\([^"]*\)\)/, "", line)
    sub(/(^|[^a-z_])(read( -[a-z]+| "[^"]*")*|mapfile( -[a-z]+| '')*|printf -v|unset|for) [a-z_][a-z0-9_ ]*/, "", line)
    body = body "\n" line
}
