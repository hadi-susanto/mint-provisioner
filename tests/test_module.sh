#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

# Writes modules/<id>/module.conf with the given text, as is.
__write_module() {
    mkdir -p -- "$MP_MODULES/$1"
    printf '%s' "$2" > "$MP_MODULES/$1/module.conf"
}

# Writes a valid native/package module; extra lines are appended.
__valid_module() {
    local id="$1"
    local extra="${2:-}"

    __write_module "$id" "NAME=\"$id\""$'\nDESCRIPTION="A module."\nCATEGORY=cli\nSOURCE=native\nSTRATEGY=package\nPACKAGE='"$id"$'\n'"$extra"
}

__setup() {
    use_lib core/module.sh
    printf 'NAME=CLI\nDESCRIPTION="Command-line tools."\n' > "$MP_CATEGORIES/cli.conf"
}

# Loads one module into the caller's `config` and checks it fails with the given error among the logged ones.
__assert_invalid() {
    local id="$1"
    local message="$2"

    run_cmd module_load "$id" config

    assert_status 1
    assert_contains "$RUN_STDERR" "$message"
}

test_ids_list_valid_folders_in_byte_order() {
    __setup
    local -a ids
    local id

    for id in vscode a-b 9x Bad bad_id .hidden; do
        __valid_module "$id"
    done

    ln -s -- "$MP_MODULES/vscode" "$MP_MODULES/link"
    printf 'x\n' > "$MP_MODULES/README.md"

    run_cmd module_ids ids

    assert_status 0
    assert_eq "9x a-b vscode" "${ids[*]}"
}

test_ids_leave_out_folders_without_module_conf() {
    __setup
    local -a ids

    __valid_module htop
    mkdir -p -- "$MP_MODULES"/{leftover,linked,folder/module.conf}
    printf 'x\n' > "$MP_MODULES/leftover/notes.txt"
    ln -s -- "$MP_MODULES/htop/module.conf" "$MP_MODULES/linked/module.conf"

    run_cmd module_ids ids

    assert_status 0
    assert_eq "htop" "${ids[*]}"
    assert_eq "" "$RUN_STDERR"
}

test_ids_ignore_caller_glob_options() {
    __setup
    local -a ids

    run_cmd module_ids ids
    assert_status 0
    assert_eq 0 "${#ids[@]}"

    shopt -s nullglob dotglob
    __valid_module .hidden
    __valid_module htop

    run_cmd module_ids ids
    assert_eq "htop" "${ids[*]}"
}

test_load_reads_a_valid_module() {
    __setup
    local -A config

    __valid_module htop $'TAG=monitor\nTAG=tui\nALIAS=top2\nVENDOR=hisham\nHOMEPAGE="https://htop.dev"\nCLI=htop\nPURGE_PATH=".config/htop"\n'

    run_cmd module_load htop config

    assert_status 0
    assert_eq "" "$RUN_STDERR"
    assert_eq "htop" "${config[NAME]}"
    assert_eq $'monitor\ntui' "${config[TAG]}"
    assert_eq "https://htop.dev" "${config[HOMEPAGE]}"
}

test_load_missing_or_symlinked_module_fails() {
    __setup
    local -A config

    __assert_invalid htop "[htop] module not found"

    mkdir -p -- "$MP_MODULES/empty"
    __assert_invalid empty "[empty] module not found"

    __valid_module real
    ln -s -- "$MP_MODULES/real" "$MP_MODULES/linked"
    __assert_invalid linked "[linked] module not found"

    mkdir -p -- "$MP_MODULES/conflink"
    ln -s -- "$MP_MODULES/real/module.conf" "$MP_MODULES/conflink/module.conf"
    __assert_invalid conflink "[conflink] module not found"
}

test_load_refuses_invalid_ids() {
    __setup
    local -A config
    local id

    for id in "../x" "VSCode" "" "a/b"; do
        run_cmd module_load "$id" config

        assert_status 1
        assert_eq "[ERR ] invalid module ID: $id" "$RUN_STDERR"
    done
}

test_load_reports_parser_errors_with_lines() {
    __setup
    local -A config

    __valid_module htop $'PACKAGES=htop\n'

    __assert_invalid htop "$MP_MODULES/htop/module.conf:7: unknown key PACKAGES"
}

test_load_reports_missing_source_and_strategy() {
    __setup
    local -A config

    __write_module htop $'NAME=htop\nDESCRIPTION=x\nCATEGORY=cli\nPACKAGE=htop\n'

    run_cmd module_load htop config

    assert_status 1
    assert_eq "[ERR ] [htop] module.conf: missing required key SOURCE"$'\n'"[ERR ] [htop] module.conf: missing required key STRATEGY" "$RUN_STDERR"
}

test_load_reports_unknown_values_and_invalid_pair() {
    __setup
    local -A config

    __write_module a $'NAME=a\nDESCRIPTION=x\nCATEGORY=cli\nSOURCE=snap\nSTRATEGY=package\n'
    __assert_invalid a "[a] module.conf: unknown SOURCE snap (valid: native, ppa, apt, github, gitlab, external, pypi, git)"

    __write_module b $'NAME=b\nDESCRIPTION=x\nCATEGORY=cli\nSOURCE=native\nSTRATEGY=flatpak\n'
    __assert_invalid b "[b] module.conf: unknown STRATEGY flatpak"

    __write_module c $'NAME=c\nDESCRIPTION=x\nCATEGORY=cli\nSOURCE=native\nSTRATEGY=deb\nDEB_PACKAGE=c\n'
    run_cmd module_load c config
    assert_status 1
    assert_eq "[ERR ] [c] module.conf: invalid SOURCE/STRATEGY pair: native/deb" "$RUN_STDERR"
}

test_load_reports_key_not_valid_for_the_pair() {
    __setup
    local -A config

    __valid_module htop $'ASSET="htop-*.deb"\nBIN=htop\n'

    run_cmd module_load htop config

    assert_status 1
    assert_contains "$RUN_STDERR" "[ERR ] [htop] module.conf: key ASSET is not valid with SOURCE=native STRATEGY=package (allowed: NAME, DESCRIPTION, CATEGORY, TAG, VENDOR, HOMEPAGE, ALIAS, CLI, SOURCE, STRATEGY, PURGE_PATH, PACKAGE)"
    assert_contains "$RUN_STDERR" "[ERR ] [htop] module.conf: key BIN is not valid with SOURCE=native STRATEGY=package"
    assert_not_contains "$RUN_STDERR" "module.conf:7"
}

test_load_reports_repeated_key_outside_its_pair() {
    __setup
    local -A config

    __write_module tool $'NAME=tool\nDESCRIPTION=x\nCATEGORY=cli\nSOURCE=github\nSTRATEGY=binary\nREPOSITORY=o/r\nASSET=a\nBIN=t\nPACKAGE=x\nPACKAGE=y\n'

    __assert_invalid tool "[tool] module.conf: key PACKAGE is not valid with SOURCE=github STRATEGY=binary"

    __write_module tool2 $'NAME=tool2\nDESCRIPTION=x\nCATEGORY=cli\nSOURCE=pypi\nSTRATEGY=venv\nPIP_PACKAGE=t\nBIN=a\nKEEP_PATH=a\nKEEP_PATH=b\n'
    __assert_invalid tool2 "key KEEP_PATH is not valid with SOURCE=pypi STRATEGY=venv"

    __write_module tool3 $'NAME=tool3\nDESCRIPTION=x\nCATEGORY=cli\nSOURCE=git\nSTRATEGY=git\nREPOSITORY_URL=https://example.com/r\nREQUIRES_PACKAGE=a\nREQUIRES_PACKAGE=b\nPIP_PACKAGE=t\n'
    __assert_invalid tool3 "key PIP_PACKAGE is not valid with SOURCE=git STRATEGY=git"

    __write_module tool4 $'NAME=tool4\nDESCRIPTION=x\nCATEGORY=cli\nSOURCE=github\nSTRATEGY=venv\nREPOSITORY=o/r\nASSET=a\nPIP_PACKAGE=t\nBIN=a\n'
    __assert_invalid tool4 "invalid SOURCE/STRATEGY pair: github/venv"
}

test_load_reports_missing_required_keys() {
    __setup
    local -A config

    __write_module pg $'NAME=pg\nDESCRIPTION=x\nCATEGORY=cli\nSOURCE=pypi\nSTRATEGY=venv\nBIN=bin/pg\n'
    __assert_invalid pg "[pg] module.conf: missing required key PIP_PACKAGE"

    __write_module code $'NAME=code\nCATEGORY=cli\nSOURCE=apt\nSTRATEGY=package\nPACKAGE=code\n'
    run_cmd module_load code config
    assert_status 1
    assert_contains "$RUN_STDERR" "missing required key DESCRIPTION"
    assert_contains "$RUN_STDERR" "missing required key REPO_KEY_URL"
    assert_contains "$RUN_STDERR" "missing required key REPO_SUITE"
}

# Writes the module "repo" with the given suite and component lines.
__repo_module() {
    __write_module repo $'NAME=repo\nDESCRIPTION=x\nCATEGORY=cli\nSOURCE=apt\nSTRATEGY=package\nPACKAGE=x\n'"REPO_KEY_URL=https://x/key
REPO_URL=https://x/apt
$1
"
}

test_load_checks_the_component_of_a_repository() {
    __setup
    local -A config
    local lines

    __repo_module $'REPO_SUITE=stable'
    __assert_invalid repo "[repo] module.conf: missing required key REPO_COMPONENT"

    __repo_module $'REPO_SUITE=/\nREPO_COMPONENT=main'
    __assert_invalid repo "[repo] module.conf: REPO_COMPONENT is not valid with a REPO_SUITE that ends in /"

    # The Ubuntu release does not matter for it.
    __repo_module $'REPO_SUITE="{UBUNTU_CODENAME}-pgdg"'
    __assert_invalid repo "[repo] module.conf: missing required key REPO_COMPONENT"
    __repo_module $'REPO_SUITE="{UBUNTU_VERSION}/"\nREPO_COMPONENT=main'
    __assert_invalid repo "[repo] module.conf: REPO_COMPONENT is not valid with a REPO_SUITE that ends in /"

    # The answer decides about the last two, so apt_repo_add checks them.
    for lines in $'REPO_SUITE=stable\nREPO_COMPONENT=main' 'REPO_SUITE=/' \
        $'REPO_SUITE="{UBUNTU_CODENAME}"\nREPO_COMPONENT=main' 'REPO_SUITE="{UBUNTU_VERSION}/"' \
        'REPO_SUITE="{SUITE}"' 'REPO_SUITE="{UBUNTU_CODENAME}{SUITE}"'; do
        __repo_module "$lines"
        run_cmd module_load repo config
        assert_status 0
        assert_eq "" "$RUN_STDERR"
    done
}

test_load_checks_the_name_of_a_binary() {
    __setup
    local -A config
    local name
    local lines=$'NAME=tool\nDESCRIPTION=x\nCATEGORY=cli\nSOURCE=github\nSTRATEGY=binary\nREPOSITORY=o/r\nASSET=a\n'

    for name in bin/yq ../yq .. .yq -yq "y q"; do
        __write_module tool "${lines}BIN=\"$name\""$'\n'
        __assert_invalid tool "[tool] module.conf: the program BIN=$name must be a file name"
    done

    # The answer decides about the last one, so binary_check_install checks it.
    for name in yq kubectl-convert g++ yq_4.1 "{CHANNEL}"; do
        __write_module tool "${lines}BIN=\"$name\""$'\n'
        run_cmd module_load tool config
        assert_status 0
    done

    # Only the first one is the program, and its link may have another name.
    __write_module tool "${lines}"$'BIN=yq:yq4\nBIN=lib/wrapper\n'
    run_cmd module_load tool config
    assert_status 0

    __write_module tool "$lines"
    __assert_invalid tool "[tool] module.conf: missing required key BIN"

    # For post-install.sh (D147).
    __write_module tool "${lines}BIN=yq"$'\nASSET_EXTRA=x\n'
    run_cmd module_load tool config
    assert_status 0

    __write_module tool "${lines}BIN=yq"$'\nDESKTOP_EXEC=yq\nDESKTOP_TERMINAL=1\n'
    run_cmd module_load tool config
    assert_status 0

    for name in 0 true "{CHANNEL}"; do
        __write_module tool "${lines}BIN=yq"$'\nDESKTOP_TERMINAL='"$name"$'\n'
        __assert_invalid tool "[tool] module.conf: DESKTOP_TERMINAL must be 1"
    done

    for name in script pipx; do
        __write_module tool "${lines/STRATEGY=binary/STRATEGY=$name}"
        __assert_invalid tool \
            "[tool] module.conf: unknown STRATEGY $name (valid: package, deb, archive, binary, venv, git)"
    done
}

test_load_checks_a_python_application_from_git() {
    __setup
    local -A config
    local lines=$'NAME=tool\nDESCRIPTION=x\nCATEGORY=cli\nSOURCE=git\nSTRATEGY=venv\nBIN=bin/tool\n'
    local url="REPOSITORY_URL=https://example.com/o/tool.git"$'\n'

    __write_module tool "$lines$url"$'RELEASE_TAG="v{VERSION}"\nPIP_PACKAGE="tool[gui]"\nPIP_PACKAGE=other\n'
    run_cmd module_load tool config
    assert_status 0

    __write_module tool "$lines$url"$'RELEASE_TAG="v{VERSION}"\nBRANCH=main\nPIP_PACKAGE=tool\n'
    __assert_invalid tool "[tool] module.conf: RELEASE_TAG and BRANCH cannot be set together"

    __write_module tool "$lines$url"$'PIP_PACKAGE=tool\nPIP_PACKAGE=other==2\n'
    __assert_invalid tool "[tool] module.conf: PIP_PACKAGE other==2 must be a name"

    __write_module tool "$lines"$'PIP_PACKAGE=tool\n'
    __assert_invalid tool "[tool] module.conf: missing required key REPOSITORY_URL"
}

# Writes a module with a repository and loads it: __load_repository <source> <repository>
__load_repository() {
    __write_module tool "NAME=tool
DESCRIPTION=x
CATEGORY=cli
SOURCE=$1
STRATEGY=binary
REPOSITORY=\"$2\"
ASSET=a
BIN=t
"
    run_cmd module_load tool config
}

test_load_checks_the_repository() {
    __setup
    local -A config
    local repository

    for repository in cli/cli Sammy-T/avda a/.github mongodb-js/x_y.z; do
        __load_repository github "$repository"
        assert_status 0
    done

    for repository in cli a/b/c /cli cli/ a//b "a/b c" a/.. ./b "a/b?x" "acme/{CHANNEL}" https://github.com/cli/cli; do
        __load_repository github "$repository"
        assert_status 1
        assert_eq '[ERR ] [tool] module.conf: REPOSITORY must be <owner>/<name> (letters, digits, ".", "_" and "-")' \
            "$RUN_STDERR" "$repository"
    done

    for repository in gitlab-org/cli group/sub/deep/project; do
        __load_repository gitlab "$repository"
        assert_status 0
    done

    for repository in cli a/../b a/b/ "a/{CHANNEL}"; do
        __load_repository gitlab "$repository"
        assert_status 1
        assert_contains "$RUN_STDERR" "REPOSITORY must be <group>/<project>, with any subgroups in between"
    done
}

test_load_checks_id_format_values() {
    __setup
    local -A config
    local line

    for line in 'ALIAS=Code' 'TAG="code editor"' 'VENDOR=Microsoft' 'TAG=-x'; do
        __valid_module htop "$line"$'\n'
        __assert_invalid htop "[htop] module.conf: ${line%%=*} "
        assert_contains "$RUN_STDERR" "is not a valid ID"
    done

    # The name becomes part of a system path.
    __write_module shared 'NAME=x
DESCRIPTION=x
CATEGORY=cli
SOURCE=apt
REPO_KEY_URL=https://example.com/key
REPO_URL=https://example.com
REPO_SUITE=stable
REPO_COMPONENT=main
APT_SOURCE_NAME=../x
STRATEGY=package
PACKAGE=x
'
    __assert_invalid shared "[shared] module.conf: APT_SOURCE_NAME ../x is not a valid ID"

    __write_module bad $'NAME=bad\nDESCRIPTION=x\nCATEGORY=Cli\nSOURCE=native\nSTRATEGY=package\nPACKAGE=bad\n'
    run_cmd module_load bad config
    assert_status 1
    assert_eq "[ERR ] [bad] module.conf: CATEGORY Cli is not a valid ID (lowercase letters, digits and -, starting with a letter or digit)" "$RUN_STDERR"
}

test_load_checks_homepage_and_tabs() {
    __setup
    local -A config

    __valid_module htop $'HOMEPAGE="http://htop.dev"\n'
    __assert_invalid htop "[htop] module.conf: HOMEPAGE must start with https://"

    __valid_module htop $'CLI="htop\ttop"\n'
    __assert_invalid htop "[htop] module.conf: CLI contains a tab"
}

test_load_reports_unknown_category() {
    __setup
    local -A config

    __write_module htop $'NAME=htop\nDESCRIPTION=x\nCATEGORY=tui\nSOURCE=native\nSTRATEGY=package\nPACKAGE=htop\n'

    run_cmd module_load htop config

    assert_status 1
    assert_eq "[ERR ] [htop] unknown category: tui" "$RUN_STDERR"
}

test_load_all_splits_valid_and_invalid_and_fills_results() {
    __setup
    local -a ids
    local -a errors

    __valid_module htop $'ALIAS=top2\nTAG=monitor\nTAG=tui\nVENDOR=hisham\n'
    __valid_module bat
    __write_module broken $'NAME=broken\n'

    run_cmd module_load_all ids errors

    assert_status 0
    assert_eq "bat htop" "${ids[*]}"
    assert_eq "broken" "${errors[*]}"
    assert_contains "$RUN_STDERR" "[broken] module.conf: missing required key SOURCE"
    assert_eq "htop" "${MODULE_NAME[htop]}"
    assert_eq "A module." "${MODULE_DESCRIPTION[htop]}"
    assert_eq "cli" "${MODULE_CATEGORY[htop]}"
    assert_eq "hisham" "${MODULE_VENDOR[htop]}"
    assert_eq $'monitor\ntui' "${MODULE_TAGS[htop]}"
    assert_eq "top2" "${MODULE_ALIASES[htop]}"
    assert_eq "native" "${MODULE_SOURCE[htop]}"
    assert_eq "package" "${MODULE_STRATEGY[htop]}"
    assert_eq "" "${MODULE_VENDOR[bat]}${MODULE_TAGS[bat]}${MODULE_ALIASES[bat]}"
    assert_eq "" "${MODULE_NAME[broken]+set}"
}

test_load_all_resets_results() {
    __setup
    local -a ids
    local -a errors

    __valid_module htop
    module_load_all ids errors
    rm -rf -- "${MP_MODULES:?}/htop"

    run_cmd module_load_all ids errors

    assert_eq 0 "$(( ${#ids[@]} + ${#errors[@]} + ${#MODULE_NAME[@]} ))"
}

test_alias_equal_to_an_id_invalidates_the_alias_owner() {
    __setup
    local -a ids
    local -a errors

    __valid_module vscode
    __valid_module code-oss $'ALIAS=vscode\n'
    __write_module broken $'NAME=broken\n'
    __valid_module other $'ALIAS=broken\n'

    run_cmd module_load_all ids errors

    assert_eq "vscode" "${ids[*]}"
    assert_eq "broken code-oss other" "${errors[*]}"
    assert_contains "$RUN_STDERR" "[code-oss] alias vscode is also the ID of module vscode"
    assert_contains "$RUN_STDERR" "[other] alias broken is also the ID of module broken"
    assert_eq "" "${MODULE_NAME[code-oss]+set}"
}

test_alias_may_be_the_id_of_a_folder_that_was_left_behind() {
    __setup
    local -a ids
    local -a errors

    # The module code was renamed to vscode, and Git left its folder behind.
    __valid_module vscode $'ALIAS=code\n'
    mkdir -p -- "$MP_MODULES/code"

    run_cmd module_load_all ids errors

    assert_status 0
    assert_eq "vscode" "${ids[*]}"
    assert_eq 0 "${#errors[@]}"
    assert_eq "" "$RUN_STDERR"
}

test_shared_alias_invalidates_every_owner() {
    __setup
    local -a ids
    local -a errors

    __valid_module a $'ALIAS=x\n'
    __valid_module b $'ALIAS=x\n'
    __valid_module c $'ALIAS=x\nALIAS=y\n'
    __valid_module d $'ALIAS=y\nALIAS=y\n'
    __valid_module e $'ALIAS=z\nALIAS=z\n'

    run_cmd module_load_all ids errors

    assert_eq "e" "${ids[*]}"
    assert_eq "a b c d" "${errors[*]}"
    assert_contains "$RUN_STDERR" "[a] alias x is also used by module b, c"
    assert_contains "$RUN_STDERR" "[b] alias x is also used by module a, c"
    assert_contains "$RUN_STDERR" "[c] alias x is also used by module a, b"
    assert_contains "$RUN_STDERR" "[c] alias y is also used by module d"
    assert_contains "$RUN_STDERR" "[d] alias y is also used by module c"
}

test_unset_modules_folder_is_an_error() {
    __setup
    local -a ids
    local -a errors
    local -A config

    unset MP_MODULES

    run_cmd module_ids ids
    assert_status 1
    assert_eq "[ERR ] MP_MODULES is not set" "$RUN_STDERR"

    run_cmd module_load htop config
    assert_status 1

    run_cmd module_load_all ids errors
    assert_status 1
    assert_eq "[ERR ] MP_MODULES is not set" "$RUN_STDERR"
}

# shellcheck disable=SC2034 # the arrays are filled through module_load_all's namerefs
test_other_caller_variable_names_work() {
    __setup
    local -a valid
    local -a invalid
    local -A result
    local -A module

    __valid_module htop

    run_cmd module_load_all valid invalid
    assert_eq "htop" "${valid[*]}"

    run_cmd module_load htop result
    assert_eq "htop" "${result[NAME]}"

    run_cmd module_load htop module
    assert_eq "htop" "${module[NAME]}"
}

test_module_folder_that_is_not_a_folder_is_an_error() {
    use_lib core/module.sh
    local -a ids
    local value

    : > "$SANDBOX/file"

    for value in "$SANDBOX/missing" "$SANDBOX/file"; do
        MP_MODULES="$value" run_cmd module_ids ids

        assert_status 1
        assert_contains "$RUN_STDERR" "MP_MODULES is not a folder: $value"
    done
}

test_a_module_exists_with_its_module_conf() {
    use_lib core/module.sh
    __valid_module htop
    mkdir -p -- "$MP_MODULES/leftover"
    ln -s htop "$MP_MODULES/linked"

    run_cmd module_exists htop
    assert_status 0

    for id in leftover linked absent; do
        run_cmd module_exists "$id"
        assert_status 1
    done

    assert_eq "" "$RUN_STDERR"
}

test_load_checks_the_resolver() {
    __setup
    local -A config
    local lines=$'NAME=ide\nDESCRIPTION=x\nCATEGORY=cli\nSOURCE=external\nSTRATEGY=archive\n'

    __write_module ide "${lines}"$'RESOLVER=jetbrains\nPRODUCT=IIU\n'
    run_cmd module_load ide config
    assert_status 0

    # A resolve.sh finds the release then; the contract tests check that there is one.
    __write_module ide "$lines"
    run_cmd module_load ide config
    assert_status 0

    __write_module ide "${lines}"$'RESOLVER=jetbrains\n'
    __assert_invalid ide "[ide] module.conf: missing required key PRODUCT"
    __write_module ide "${lines}"$'RESOLVER=jetbrains\nPRODUCT=IIU\nRELEASE_TYPE=eap\n'
    __assert_invalid ide "unknown key RELEASE_TYPE"
}

run_tests
