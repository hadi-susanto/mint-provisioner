#!/usr/bin/env bash
set -euo pipefail

# The hooks of the real modules, through mp and with mocks. test_contract.sh checks everything else of a module.

# shellcheck source=tests/lib/harness.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/lib/harness.sh"

readonly __FINGERPRINT=D89C66D0E31FEA2874EBD20561922AB60068FCD6

# Uses the real catalog, and makes every command succeed. Every package has version 2.
__setup() {
    export MP_MODULES="$HARNESS_REPO_DIR/modules"
    export MP_CATEGORIES="$HARNESS_REPO_DIR/categories"
    REGISTRY="$MP_STATE_DIR/registry"

    mock_missing apt-fast
    mkdir -p -- "$SANDBOX/root/var/lib/apt/lists/partial" "$REGISTRY"
    mock_reply sudo 0
    mock_reply systemctl 0
    mock_reply apt-get 0
    mock_reply dpkg-query 0 --stdout $'installed\t2\n'
}

# Records a module of native packages with version 1: __record <id> <package>...
__record() {
    printf '%s\n' VERSION=1 INSTALLED_AT=2026-01-01T00:00:00Z SOURCE=native STRATEGY=package "${@:2}" \
        > "$REGISTRY/$1.conf"
}

test_tlp_starts_its_service_in_an_install_only() {
    __setup

    mp_run install tlp -y

    assert_status 0
    assert_contains "$(cat -- "$MOCK_LOG")" "sudo systemctl enable --now tlp.service"

    : > "$MOCK_LOG"
    __record tlp PACKAGE=tlp PACKAGE=tlp-rdw
    mock_reply dpkg 0 --args "--compare-versions 2 gt 1"
    mock_reply apt-cache 0 --stdout $'tlp:\n  Candidate: 2\ntlp-rdw:\n  Candidate: 2\n'
    mock_reply dpkg-query 0 --args "*Status-Want*" \
        --stdout $'tlp\tinstall\tinstalled\t1\ntlp-rdw\tinstall\tinstalled\t1\n'

    mp_run upgrade tlp -y

    assert_status 0
    assert_contains "$(cat -- "$MOCK_LOG")" "--only-upgrade -- tlp"
    assert_not_contains "$(cat -- "$MOCK_LOG")" systemctl
}

test_tlp_says_how_to_get_the_power_modes_back() {
    __setup
    __record tlp PACKAGE=tlp PACKAGE=tlp-rdw

    mp_run remove tlp -y

    assert_status 0
    assert_contains "$RUN_STDOUT$RUN_STDERR" "sudo apt-get install power-profiles-daemon"
}

# Makes /sbin/resolvconf a link to a program: __resolvconf <name>.
__resolvconf() {
    mkdir -p -- "$SANDBOX/root/sbin" "$SANDBOX/root/bin"
    : > "$SANDBOX/root/bin/$1"
    ln -sfn -- "../bin/$1" "$SANDBOX/root/sbin/resolvconf"
}

test_dnscrypt_proxy_masks_the_helper_that_fails_with_systemd_resolved() {
    __setup
    __resolvconf resolvectl

    mp_run install dnscrypt-proxy -y

    assert_status 0
    assert_contains "$(cat -- "$MOCK_LOG")" "sudo systemctl mask dnscrypt-proxy-resolvconf.service"
    # It is masked before the package is there, so it never starts.
    assert_contains "$(grep -E 'systemctl mask|apt-get install' "$MOCK_LOG" | head -n 1)" "systemctl mask"
}

test_dnscrypt_proxy_keeps_the_helper_with_another_resolvconf() {
    __setup

    mp_run install dnscrypt-proxy -y

    assert_status 0
    assert_not_contains "$(cat -- "$MOCK_LOG")" systemctl

    __resolvconf resolvconf-real
    mp_run install dnscrypt-proxy -y --force

    assert_status 0
    assert_not_contains "$(cat -- "$MOCK_LOG")" systemctl
}

test_dnscrypt_proxy_says_how_to_get_dns_back() {
    __setup
    __record dnscrypt-proxy PACKAGE=dnscrypt-proxy

    mp_run remove dnscrypt -y

    assert_status 0
    assert_contains "$RUN_STDOUT$RUN_STDERR" "set it back to automatic DNS"
}

# Makes debconf-set-selections write what it reads to $SANDBOX/debconf.
__debconf() {
    # shellcheck disable=SC2016 # expanded by the script
    printf '#!/usr/bin/env bash\ncat > "$SANDBOX/debconf"\n' > "$SANDBOX/debconf-mock"
    chmod +x "$SANDBOX/debconf-mock"
    ln -sfn -- "$SANDBOX/debconf-mock" "$SANDBOX/bin/debconf-set-selections"
}

# Makes a repository work, whose key has this fingerprint, and debconf: __repository <id> <url> <suite>.
__repository() {
    mock_reply curl 0 --stdout "armored key"
    mock_reply dpkg 0 --stdout $'amd64\n'
    mock_reply gpg 0 --args "*--dearmor*" --stdout "binary key"
    mock_reply gpg 0 --args "*--show-keys*" --stdout $'pub:-:\nfpr:::::::::'"$__FINGERPRINT"$':\n'
    mock_reply apt-get 0 --args "indextargets --format *" \
        --stdout "$2|$3|main|/etc/apt/sources.list.d/mp-$1.sources:1"$'\n'
    __debconf
}

# Makes the PPA of apt-fast work on Ubuntu noble.
__ppa() {
    mkdir -p -- "$SANDBOX/root/etc"
    printf 'UBUNTU_CODENAME=noble\n' > "$SANDBOX/root/etc/os-release"
    __repository apt-fast https://ppa.launchpadcontent.net/apt-fast/stable/ubuntu/ noble
    mock_reply curl 0 --args "*api.launchpad.net*" \
        --stdout "{\"private\": false, \"signing_key_fingerprint\": \"$__FINGERPRINT\"}"
    mock_reply dpkg-reconfigure 0
    mock_reply apt 0
}

test_apt_fast_answers_the_questions_of_its_package() {
    __setup
    __ppa

    mp_run install apt-fast -y

    assert_status 0
    assert_eq "apt-fast apt-fast/aptmanager select apt-get
apt-fast apt-fast/maxdownloads string 5
apt-fast apt-fast/dlflag boolean false" "$(cat -- "$SANDBOX/debconf")"

    mp_run install apt-fast -y --force --set apt-fast.package_manager=apt --set apt-fast.connections=8 \
        --set apt-fast.skip_confirm=true

    assert_status 0
    assert_eq "apt-fast apt-fast/aptmanager select apt
apt-fast apt-fast/maxdownloads string 8
apt-fast apt-fast/dlflag boolean true" "$(cat -- "$SANDBOX/debconf")"
    # APT alone would leave the configuration of an installed package as it is.
    assert_contains "$(tail -n 5 -- "$MOCK_LOG")" "sudo dpkg-reconfigure --frontend=noninteractive apt-fast"
}

test_apt_fast_refuses_a_package_manager_that_is_not_installed() {
    __setup
    __ppa
    mock_missing aptitude

    mp_run install apt-fast -y --set apt-fast.package_manager=aptitude

    assert_status 1
    assert_contains "$RUN_STDERR" "aptitude is not installed"
    assert_no_file "$SANDBOX/debconf"
    assert_not_contains "$(cat -- "$MOCK_LOG")" "apt-get install"
}

test_apt_fast_keeps_changed_answers_in_an_upgrade() {
    __setup
    __ppa
    __record apt-fast PACKAGE=apt-fast
    mock_reply dpkg 0 --args "--compare-versions 2 gt 1"
    mock_reply apt-cache 0 --stdout $'apt-fast:\n  Candidate: 2\n'
    mock_reply dpkg-query 0 --args "*Status-Want*" --stdout $'apt-fast\tinstall\tinstalled\t1\n'

    mp_run upgrade apt-fast -y

    assert_status 0
    assert_contains "$(cat -- "$MOCK_LOG")" "--only-upgrade -- apt-fast"
    assert_no_file "$SANDBOX/debconf"
    assert_not_contains "$(cat -- "$MOCK_LOG")" dpkg-reconfigure
}

test_vscode_keeps_its_package_from_adding_the_repository_again() {
    __setup
    __repository vscode https://packages.microsoft.com/repos/code/ stable

    mp_run install vscode -y

    assert_status 0
    assert_eq "code code/add-microsoft-repo boolean false" "$(cat -- "$SANDBOX/debconf")"

    mp_run install vscode -y --force --set vscode.channel=code-insiders

    assert_status 0
    assert_eq "code-insiders code-insiders/add-microsoft-repo boolean false" "$(cat -- "$SANDBOX/debconf")"
}

# The package must not add its repository beside that of mp: __assert_defaults <id> <url> <channel>...
__assert_defaults() {
    local defaults
    local channel

    __setup
    __repository "$1" "$2" stable
    mkdir -p -- "$SANDBOX/root/etc/default"

    for channel in "${@:3}"; do
        defaults="/etc/default/$1-$channel"

        mp_run install "$1" -y --force --set "$1.channel=$channel"

        assert_status 0
        assert_eq 'repo_add_once="false"' "$(cat -- "$SANDBOX/root${defaults%-stable}")"
        assert_contains "$(cat -- "$REGISTRY/$1.conf")" "${defaults%-stable}"
    done
}

test_google_chrome_keeps_its_package_from_adding_the_repository_again() {
    __assert_defaults google-chrome https://dl.google.com/linux/chrome-stable/deb/ stable beta unstable canary
}

test_microsoft_edge_keeps_its_package_from_adding_the_repository_again() {
    __assert_defaults microsoft-edge https://packages.microsoft.com/repos/edge/ stable beta dev canary
}

# Makes the repository of Mozilla work.
__mozilla() {
    __repository firefox https://packages.mozilla.org/apt/ mozilla
    mkdir -p -- "$SANDBOX/root/etc/apt/preferences.d" "$SANDBOX/root/etc/apt/apt.conf.d"
}

test_firefox_allows_an_older_version_only_while_it_is_installed() {
    local steps

    __setup
    __mozilla

    mp_run install firefox -y

    assert_status 0
    assert_contains "$(cat -- "$SANDBOX/root/etc/apt/preferences.d/mozilla.pref")" "Pin-Priority: 1000"
    steps="$(grep -oE 'sudo (install .*99mp-firefox|apt-get install|rm .*99mp-firefox)' "$MOCK_LOG")"
    assert_eq "install apt-get rm" "$(awk '{ print $2 }' <<< "$steps" | paste -sd' ')"
    assert_no_file "$SANDBOX/root/etc/apt/apt.conf.d/99mp-firefox"
}

test_firefox_leaves_no_option_of_apt_after_a_failure() {
    __setup
    __mozilla
    mock_reply apt-get 100 --args "install *"

    mp_run install firefox -y

    assert_status 1
    assert_no_file "$SANDBOX/root/etc/apt/apt.conf.d/99mp-firefox"
    assert_no_file "$SANDBOX/root/etc/apt/preferences.d/mozilla.pref"
}

test_firefox_needs_its_own_pin() {
    __setup
    __mozilla
    echo "of the user" > "$SANDBOX/root/etc/apt/preferences.d/mozilla.pref"

    mp_run install firefox -y

    assert_status 1
    assert_eq "of the user" "$(cat -- "$SANDBOX/root/etc/apt/preferences.d/mozilla.pref")"
    assert_not_contains "$(cat -- "$MOCK_LOG")" "apt-get install"
}

# What a remove without --purge says, and what it deletes with it: __assert_data <id> <text> <folder>...
__assert_data() {
    local folder

    __setup
    __debconf

    for folder in "${@:3}"; do
        mkdir -p -- "$SANDBOX/root$folder"
        : > "$SANDBOX/root$folder/data"
    done

    __record "$1" PACKAGE=server
    mp_run remove "$1" -y

    assert_status 0
    assert_contains "$RUN_STDOUT$RUN_STDERR" "$2"
    assert_no_file "$SANDBOX/debconf"

    for folder in "${@:3}"; do
        assert_file "$SANDBOX/root$folder/data"
    done

    __record "$1" PACKAGE=server
    mp_run remove "$1" -y --purge

    assert_status 0
    assert_not_contains "$RUN_STDOUT$RUN_STDERR" "$2"

    for folder in "${@:3}"; do
        assert_no_file "$SANDBOX/root$folder"
    done
}

test_docker_deletes_its_data_only_with_purge() {
    __assert_data docker "stay in /var/lib/docker and /var/lib/containerd" /var/lib/docker /var/lib/containerd
}

test_mongodb_deletes_its_data_only_with_purge() {
    __assert_data mongodb-community "stay in /var/lib/mongodb" /var/lib/mongodb /var/log/mongodb
}

test_mysql_deletes_its_data_only_with_purge() {
    __assert_data mysql "stay in /var/lib/mysql" /var/lib/mysql

    assert_eq "mysql-community-server mysql-community-server/remove-data-dir boolean true" \
        "$(cat -- "$SANDBOX/debconf")"
}

test_pgadmin_web_deletes_its_data_only_with_purge() {
    __assert_data pgadmin-web "stay in /var/lib/pgadmin" /var/lib/pgadmin /var/log/pgadmin
}

test_pgadmin_web_is_disabled_in_apache_before_it_is_removed() {
    local enabled="$SANDBOX/root/etc/apache2/conf-enabled"

    __setup
    mock_reply a2disconf 0
    __record pgadmin-web PACKAGE=pgadmin4-web

    # Nobody has run its setup.
    mp_run remove pgadmin-web -y

    assert_status 0
    assert_not_contains "$(cat -- "$MOCK_LOG")" a2disconf

    mkdir -p -- "$enabled"
    ln -s -- ../conf-available/pgadmin4.conf "$enabled/pgadmin4.conf"
    : > "$MOCK_LOG"
    __record pgadmin-web PACKAGE=pgadmin4-web

    mp_run remove pgadmin-web -y

    assert_status 0
    assert_eq "a2disconf systemctl apt-get" \
        "$(grep -oE 'sudo (a2disconf|systemctl|apt-get remove)' "$MOCK_LOG" | awk '{ print $2 }' | paste -sd' ')"
}

test_postgresql_deletes_its_data_only_with_purge() {
    __assert_data postgresql "stay in /var/lib/postgresql/18" /var/lib/postgresql/18

    assert_eq "postgresql-18 postgresql-18/postrm_purge_data boolean true" "$(cat -- "$SANDBOX/debconf")"
}

test_redis_deletes_its_data_only_with_purge() {
    __assert_data redis "stays in /var/lib/redis" /var/lib/redis /var/log/redis
}

test_insync_leaves_no_key_behind() {
    local key="$SANDBOX/root/etc/apt/trusted.gpg.d/insynchq.gpg"

    __setup
    mkdir -p -- "${key%/*}" "$SANDBOX/root/etc/apt/sources.list.d"
    : > "$key"
    __record insync PACKAGE=insync

    mp_run remove insync -y

    assert_status 0
    assert_no_file "$key"

    # A source file of the user needs the key.
    : > "$key"
    echo "deb [signed-by=/etc/apt/trusted.gpg.d/insynchq.gpg] http://apt.insync.io/mint zena non-free contrib" \
        > "$SANDBOX/root/etc/apt/sources.list.d/insync.list"
    __record insync PACKAGE=insync

    mp_run remove insync -y

    assert_status 0
    assert_file "$key"
}

test_onedrive_warns_about_a_service_that_starts_for_every_user() {
    local wants="$SANDBOX/root/etc/systemd/user/default.target.wants"

    __setup
    __repository onedrive \
        https://download.opensuse.org/repositories/home:/npreining:/debian-ubuntu-onedrive/xUbuntu_24.04/ /
    __ubuntu

    mp_run install onedrive -y

    assert_status 0
    assert_not_contains "$RUN_STDERR" "starts for every user"

    mkdir -p -- "$wants"
    ln -s -- /usr/lib/systemd/user/onedrive.service "$wants/onedrive.service"
    mp_run install onedrive -y --force

    assert_status 0
    assert_contains "$RUN_STDERR" "sudo rm /etc/systemd/user/default.target.wants/onedrive.service"
}

# Makes the system Ubuntu noble.
__ubuntu() {
    mkdir -p -- "$SANDBOX/root/etc"
    printf 'UBUNTU_CODENAME=noble\nID=ubuntu\nVERSION_ID="24.04"\n' > "$SANDBOX/root/etc/os-release"
}

# Makes the repository of MySQL work, with no other server installed.
__mysql() {
    local url=https://repo.mysql.com/apt/ubuntu/

    __setup
    __ubuntu
    __repository mysql "$url" noble
    mock_reply apt-get 0 --args "indextargets --format *" \
        --stdout "$url|noble|mysql-9.7-lts|/etc/apt/sources.list.d/mp-mysql.sources:1"$'\n'
    mock_reply dpkg-query 1 --args "*mysql-server-core-*"
    mock_reply dpkg-query 1 --args "*mariadb-server-core*"
}

# The answers of debconf for a root password: __mysql_answers <password>.
__mysql_answers() {
    printf '%s\n' "mysql-community-server mysql-community-server/data-dir note" \
        "mysql-community-server mysql-community-server/root-pass password $1" \
        "mysql-community-server mysql-community-server/re-root-pass password $1"
}

test_mysql_answers_the_questions_of_its_package() {
    __mysql

    mp_run install mysql -y

    assert_status 0
    assert_eq "$(__mysql_answers "")" "$(cat -- "$SANDBOX/debconf")"

    printf '%s' "a 'b' \$c" > "$SANDBOX/password"
    mp_run install mysql -y --force --set mysql.set_root_password=true \
        --set-file "mysql.root_password=$SANDBOX/password"

    assert_status 0
    assert_eq "$(__mysql_answers "a 'b' \$c")" "$(cat -- "$SANDBOX/debconf")"
    assert_not_contains "$RUN_STDOUT$RUN_STDERR$(cat -- "$MOCK_LOG" "$REGISTRY"/mysql.*)" "a 'b'"
}

test_mysql_refuses_a_password_that_its_package_would_change() {
    local password

    __mysql

    for password in 'back\slash' 'pässword'; do
        printf '%s' "$password" > "$SANDBOX/password"
        mp_run install mysql -y --set mysql.set_root_password=true --set-file "mysql.root_password=$SANDBOX/password"

        assert_status 1
        assert_contains "$RUN_STDERR" "the root password may have only ASCII characters"
        assert_no_file "$SANDBOX/debconf"
    done

    assert_not_contains "$(cat -- "$MOCK_LOG")" "apt-get install"
}

test_mysql_keeps_the_accounts_of_databases_that_are_there() {
    __mysql
    mkdir -p -- "$SANDBOX/root/var/lib/mysql"
    printf secret > "$SANDBOX/password"

    mp_run install mysql -y --set mysql.set_root_password=true --set-file "mysql.root_password=$SANDBOX/password"

    assert_status 0
    assert_contains "$RUN_STDERR" "/var/lib/mysql is there already"
    assert_eq "$(__mysql_answers "")" "$(cat -- "$SANDBOX/debconf")"
}

test_mysql_refuses_the_server_of_the_distribution() {
    __mysql
    mock_reply dpkg-query 0 --args "*mariadb-server-core*" --stdout $'installed\t10\n'

    mp_run install mysql -y

    assert_status 1
    assert_contains "$RUN_STDERR" "(mariadb-server-core)"
    assert_no_file "$SANDBOX/debconf"
    assert_not_contains "$(cat -- "$MOCK_LOG")" "apt-get install"
}

run_tests
