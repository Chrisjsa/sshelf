#!/usr/bin/env bats
# Tests for sshelf. Everything runs against a throwaway HOME: no real
# scripts or SSH config are read. A fake `ssh` on PATH records its arguments.

MENU="$BATS_TEST_DIRNAME/../sshelf"
load helpers

setup() {
    export HOME="$BATS_TEST_TMPDIR/home"
    export XDG_CONFIG_HOME="$HOME/.config"
    unset SSHELF_DIR SSHELF_CONFIG SSHELF_NO_FZF
    export SSHELF_ETC_HOSTS="$HOME/etc-hosts"   # never the real /etc/hosts
    export TMUX_TMPDIR="$BATS_TEST_TMPDIR/tmux"  # a real tmux never reaches your server
    mkdir -p "$TMUX_TMPDIR"
    unset TMUX SSHELF_TMUX
    mkdir -p "$HOME/scripts/prod" "$HOME/scripts/qa" "$HOME/scripts/.hidden" \
             "$HOME/.ssh" "$HOME/bin"

    printf 'echo "ran backup in $PWD"\n' > "$HOME/scripts/backup.sh"
    printf 'echo "ran prod web"\n'       > "$HOME/scripts/prod/web.sh"
    printf 'echo "ran qa api"\n'         > "$HOME/scripts/qa/api.sh"
    printf 'echo hidden\n'               > "$HOME/scripts/.hidden/skip.sh"
    printf 'not a script\n'              > "$HOME/scripts/notes.txt"

    cat > "$HOME/.ssh/config" <<'CFG'
Host *
    ServerAliveInterval 30

Host bastion jump.example.test
    HostName bastion.example.test

host lab-01   # lower-case keyword and trailing comment
    HostName 192.0.2.10

Host db-?? !db-00
    User admin
CFG

    printf '#!/bin/sh\necho "ssh $*"\n' > "$HOME/bin/ssh"
    chmod +x "$HOME/bin/ssh"
    export PATH="$HOME/bin:$PATH"
}

flat_menu() {
    mkdir -p "$XDG_CONFIG_HOME/sshelf"
    printf 'MENU=flat\n' >> "$XDG_CONFIG_HOME/sshelf/config"
}

@test "lists scripts and concrete ssh hosts, skipping hidden dirs and patterns" {
    run "$MENU" -l
    [ "$status" -eq 0 ]
    [ "$output" = "backup
prod/web
qa/api
ssh/bastion
ssh/jump.example.test
ssh/lab-01" ]
}

@test "numbering is contiguous and the menu does not list itself" {
    flat_menu
    cp "$MENU" "$HOME/scripts/sshelf"
    run bash -c "printf 'q\n' | '$HOME/scripts/sshelf' -n"
    [ "$status" -eq 0 ]
    [[ "$output" == *"1)  backup"* ]]
    [[ "$output" == *"6)  ssh/lab-01"* ]]
    [[ "$output" != *"menu"* ]]
}

@test "numbered choice runs the script from the scripts directory" {
    flat_menu
    run bash -c "printf '1\ny\n' | '$MENU' -n"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Run backup?"* ]]
    [[ "$output" == *"ran backup in $HOME/scripts"* ]]
}

@test "invalid choices re-prompt instead of running anything" {
    flat_menu
    run bash -c "printf '0\n9\nabc\n2\ny\n' | '$MENU' -n"
    [ "$status" -eq 0 ]
    [[ "$output" == *"invalid choice: '0'"* ]]
    [[ "$output" == *"invalid choice: '9'"* ]]
    [[ "$output" == *"invalid choice: 'abc'"* ]]
    [[ "$output" == *"ran prod web"* ]]
}

@test "end of input exits cleanly" {
    run bash -c "'$MENU' -n < /dev/null"
    [ "$status" -eq 0 ]
}

@test "filter narrows the menu, case-insensitive" {
    run "$MENU" -l PROD
    [ "$output" = "prod/web" ]
}

@test "exact name runs directly: script by short name" {
    run "$MENU" web
    [ "$output" = "ran prod web" ]
}

@test "exact name runs directly: ssh host" {
    run "$MENU" lab-01
    [ "$output" = "ssh -- lab-01" ]
}

@test "numbered choice connects to an ssh host" {
    flat_menu
    run bash -c "printf '4\n' | '$MENU' -n"
    [[ "$output" == *"ssh -- bastion"* ]]
    [[ "$output" != *"Run ssh/bastion?"* ]]
}

@test "no match is an error" {
    run "$MENU" -l nothing-here
    [ "$status" -eq 1 ]
    [[ "$output" == *"no entries match"* ]]
}

@test "missing explicit directory fails instead of using the current one" {
    cd "$HOME/scripts"
    run "$MENU" -l -d "$HOME/does-not-exist"
    [ "$status" -eq 1 ]
    [[ "$output" == *"scripts directory not found"* ]]
}

@test "directory priority: -d over env over config file" {
    mkdir -p "$HOME/a" "$HOME/b" "$HOME/c"
    touch "$HOME/a/from-flag.sh" "$HOME/b/from-env.sh" "$HOME/c/from-config.sh"
    mkdir -p "$XDG_CONFIG_HOME/sshelf"
    printf '# comment\nSCRIPTS_DIR = "~/c"  # trailing\nSSH_CONFIG=none\n' \
        > "$XDG_CONFIG_HOME/sshelf/config"

    run "$MENU" -l
    [ "$output" = "from-config" ]

    SSHELF_DIR="$HOME/b" run "$MENU" -l
    [ "$output" = "from-env" ]

    SSHELF_DIR="$HOME/b" run "$MENU" -l -d "$HOME/a"
    [ "$output" = "from-flag" ]
}

@test "config file is read as data, never executed" {
    mkdir -p "$XDG_CONFIG_HOME/sshelf"
    printf 'touch %s/marker1\nSCRIPTS_DIR=$(touch %s/marker2)\n' "$HOME" "$HOME" \
        > "$XDG_CONFIG_HOME/sshelf/config"
    run "$MENU" -l
    [ ! -e "$HOME/marker1" ]
    [ ! -e "$HOME/marker2" ]
}

@test "works with only ssh hosts when the default directory is absent" {
    rm -rf "$HOME/scripts"
    run "$MENU" -l
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "ssh/bastion" ]
}

@test "nothing to show is an error" {
    rm -rf "$HOME/scripts" "$HOME/.ssh/config"
    run "$MENU" -l
    [ "$status" -eq 1 ]
    [[ "$output" == *"nothing to show"* ]]
}

@test "bad option prints an error" {
    run "$MENU" -x
    [ "$status" -eq 1 ]
    [[ "$output" == *"unknown option -x"* ]]
}

# --- Include ---------------------------------------------------------------

@test "Include is followed: relative to ~/.ssh, globs, no infinite loops" {
    mkdir -p "$HOME/.ssh/config.d"
    printf 'Include config.d/*.conf\n' > "$HOME/.ssh/config.top"
    cat "$HOME/.ssh/config" >> "$HOME/.ssh/config.top"
    mv "$HOME/.ssh/config.top" "$HOME/.ssh/config"
    printf 'Host app-01 app-02\n' > "$HOME/.ssh/config.d/a.conf"
    printf 'Include ~/.ssh/config\nHost=app-03\n' > "$HOME/.ssh/config.d/b.conf"
    run "$MENU" -l ssh/
    [ "$status" -eq 0 ]
    [ "$output" = "ssh/app-01
ssh/app-02
ssh/app-03
ssh/bastion
ssh/jump.example.test
ssh/lab-01" ]
}

# --- import ----------------------------------------------------------------

make_access_scripts() {
    local d="$HOME/access"
    mkdir -p "$d/keys" "$d/prod"
    touch "$d/keys/team-a.pem" "$d/keys/solo.pem"
    printf '#!/bin/bash\ncd %s/keys\nssh -i "team-a.pem" deploy@192.0.2.11\n' "$d" > "$d/app-01.sh"
    printf '#!/bin/bash\nssh -i %s/keys/team-a.pem deploy@192.0.2.12 -p 2222\n' "$d" > "$d/app-02.sh"
    printf '#!/bin/bash\nssh -p2200 -l admin -i "$HOME/access/keys/solo.pem" db.example.test\n' > "$d/prod/db.sh"
    printf '#!/bin/bash\nsshpass -p s3cr3t-value ssh -p 2022 ops@legacy.example.test\n' > "$d/legacy.sh"
    printf '#!/bin/bash\nssh -L 8080:localhost:80 web.example.test\n' > "$d/tunnel.sh"
    printf '#!/bin/bash\nssh web.example.test uptime\n' > "$d/remote-cmd.sh"
    printf '#!/bin/bash\necho hello\n' > "$d/not-ssh.sh"
}

@test "import builds Host blocks and a shared block for a shared key" {
    make_access_scripts
    run "$MENU" import "$HOME/access"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Host app-01
    HostName 192.0.2.11
    User deploy"* ]]
    [[ "$output" == *"Host app-02
    HostName 192.0.2.12
    User deploy
    Port 2222"* ]]
    [[ "$output" == *"Host prod-db
    HostName db.example.test
    User admin
    Port 2200
    IdentityFile ~/access/keys/solo.pem
    IdentitiesOnly yes"* ]]
    [[ "$output" == *"# Shared key: 2 hosts use ~/access/keys/team-a.pem
Host app-01 app-02
    IdentityFile ~/access/keys/team-a.pem"* ]]
    [[ "$output" == *"Imported 4 host(s), 3 skipped."* ]]
    [[ "$output" == *"skipped  tunnel.sh: unsupported option -L"* ]]
    [[ "$output" == *"skipped  remote-cmd.sh: runs a remote command"* ]]
    [[ "$output" == *"skipped  not-ssh.sh: no ssh command"* ]]
}

@test "import never copies sshpass passwords" {
    make_access_scripts
    run "$MENU" import "$HOME/access"
    [[ "$output" == *"Host legacy
    HostName legacy.example.test
    User ops
    Port 2022
    # Used sshpass: the password was NOT copied."* ]]
    [[ "$output" != *"s3cr3t-value"* ]]
}

@test "import -k points keys at a new folder" {
    make_access_scripts
    run "$MENU" import -k "$HOME/.ssh/keys" "$HOME/access"
    [[ "$output" == *"IdentityFile ~/.ssh/keys/team-a.pem"* ]]
    [[ "$output" == *"IdentityFile ~/.ssh/keys/solo.pem"* ]]
    [[ "$output" != *"~/access/keys/"*"IdentityFile"* ]]
}

@test "import -o writes a private file, never overwrites, and the menu picks it up" {
    make_access_scripts
    printf 'Include config.d/*.conf\n' > "$HOME/.ssh/config"
    run "$MENU" import -o "$HOME/.ssh/config.d/access.conf" "$HOME/access"
    [ "$status" -eq 0 ]
    [ "$(mode "$HOME/.ssh/config.d/access.conf")" = "600" ]
    [[ "$output" == *"Include config.d/access.conf"* ]]

    run "$MENU" import -o "$HOME/.ssh/config.d/access.conf" "$HOME/access"
    [ "$status" -eq 1 ]
    [[ "$output" == *"already exists"* ]]

    SSHELF_DIR="$HOME/empty" run "$MENU" -l -d "$HOME/scripts" ssh/
    [[ "$output" == *"ssh/app-01"* ]]
    [[ "$output" == *"ssh/prod-db"* ]]
}

@test "import warns about names that already exist in the ssh config" {
    make_access_scripts
    printf 'Host legacy\n' >> "$HOME/.ssh/config"
    run "$MENU" import "$HOME/access"
    [[ "$output" == *"note     Host 'legacy' already exists"* ]]
}

@test "import flags missing keys" {
    make_access_scripts
    rm "$HOME/access/keys/solo.pem"
    run "$MENU" import "$HOME/access"
    [[ "$output" == *"note     prod-db: key not found at ~/access/keys/solo.pem"* ]]
}

# --- keyring, pass and new -------------------------------------------------
# Fakes: secret-tool keeps passwords in files, sshpass and wl-copy record calls.

fake_keyring_tools() {
    cat > "$HOME/bin/secret-tool" <<'SH'
#!/bin/bash
cmd=$1; shift
while (( $# )); do [[ $1 == host ]] && host=$2; shift; done
mkdir -p "$HOME/.keyring"
case $cmd in
    store)  cat > "$HOME/.keyring/$host" ;;
    lookup) cat "$HOME/.keyring/$host" 2>/dev/null ;;
    clear)  rm "$HOME/.keyring/$host" 2>/dev/null ;;
esac
SH
    printf '#!/bin/sh\necho "sshpass $* SSHPASS=$SSHPASS"\n' > "$HOME/bin/sshpass"
    cat > "$HOME/bin/wl-copy" <<'SH'
#!/bin/sh
if [ "$1" = --clear ]; then : > "$HOME/.clip"; else cat > "$HOME/.clip"; fi
SH
    printf '#!/bin/sh\ncat "$HOME/.clip"\n' > "$HOME/bin/wl-paste"
    chmod +x "$HOME/bin/secret-tool" "$HOME/bin/sshpass" "$HOME/bin/wl-copy" "$HOME/bin/wl-paste"
    export WAYLAND_DISPLAY=test-display
}

fake_private_key() {
    mkdir -p "$(dirname "$1")"
    printf -- '-----BEGIN RSA PRIVATE KEY-----\nfake\n-----END RSA PRIVATE KEY-----\n' > "$1"
}

@test "new with a keyring password: writes the entry, stores the password, adds Include, logs in" {
    fake_keyring_tools
    run bash -c "printf 'qa-shop\n192.0.2.50\nops\n2222\n3\ns3cret\ns3cret\ny\ny\n' | '$MENU' new"
    [ "$status" -eq 0 ]
    [[ "$output" != *"s3cret"* ]]
    conf="$HOME/.ssh/config.d/sshelf.conf"
    [ "$(mode "$conf")" = "600" ]
    [ "$(cat "$conf")" = "
Host qa-shop
    HostName 192.0.2.50
    User ops
    Port 2222
    PreferredAuthentications password,keyboard-interactive
    # sshelf: keyring" ]
    [ "$(cat "$HOME/.keyring/qa-shop")" = "s3cret" ]
    [ "$(head -1 "$HOME/.ssh/config")" = "Include config.d/sshelf.conf" ]
    ls "$HOME"/.ssh/config.bak-* >/dev/null

    run "$MENU" qa-shop
    [ "$output" = "sshpass -e ssh -o StrictHostKeyChecking=accept-new -- qa-shop SSHPASS=s3cret" ]
}

@test "new with a new key file: moves it to ~/.ssh/keys with mode 600" {
    fake_keyring_tools
    fake_private_key "$HOME/Downloads/client-x.pem"
    run bash -c "printf 'client-x\nclient.example.test\ndeploy\n\n2\n~/Downloads/client-x.pem\n\ny\nn\n' | '$MENU' new"
    [ "$status" -eq 0 ]
    [ ! -e "$HOME/Downloads/client-x.pem" ]
    [ "$(mode "$HOME/.ssh/keys/client-x.pem")" = "600" ]
    [ "$(mode "$HOME/.ssh/keys")" = "700" ]
    [ "$(cat "$HOME/.ssh/config.d/sshelf.conf")" = "
Host client-x
    HostName client.example.test
    User deploy
    IdentityFile ~/.ssh/keys/client-x.pem
    IdentitiesOnly yes" ]
    [[ "$output" == *"Include config.d/sshelf.conf"* ]]
}

@test "new rejects a file that is not a private key" {
    fake_keyring_tools
    printf 'hello\n' > "$HOME/notes.txt"
    run bash -c "printf 'x1\nh1\n\n\n2\n$HOME/notes.txt\n' | '$MENU' new"
    [ "$status" -eq 1 ]
    [[ "$output" == *"does not look like a private key"* ]]
}

@test "new with an existing shared key joins its shared block" {
    fake_keyring_tools
    fake_private_key "$HOME/.ssh/keys/team-a.pem"
    mkdir -p "$HOME/.ssh/config.d"
    printf 'Host app-01\n    HostName 192.0.2.11\nHost app-02\n    HostName 192.0.2.12\n\nHost app-01 app-02\n    IdentityFile ~/.ssh/keys/team-a.pem\n    IdentitiesOnly yes\n' \
        > "$HOME/.ssh/config.d/sshelf.conf"
    printf 'Include config.d/*.conf\n' > "$HOME/.ssh/config"
    run bash -c "printf 'app-03\n192.0.2.13\n\n\n1\n1\ny\n' | '$MENU' new"
    [ "$status" -eq 0 ]
    [[ "$output" == *"~/.ssh/keys/team-a.pem  (used by 2 host(s))"* ]]
    [[ "$output" == *"joined the shared block"* ]]
    grep -qx 'Host app-01 app-02 app-03' "$HOME/.ssh/config.d/sshelf.conf"
    [ "$(grep -c IdentityFile "$HOME/.ssh/config.d/sshelf.conf")" = "1" ]
}

@test "new re-prompts for a name that already exists and changes nothing if cancelled" {
    fake_keyring_tools
    fake_private_key "$HOME/Downloads/k.pem"
    run bash -c "printf 'bastion\nfresh\nh.example.test\n\n\n2\n$HOME/Downloads/k.pem\ny\nn\n' | '$MENU' new"
    [ "$status" -eq 1 ]
    [[ "$output" == *"'bastion' already exists"* ]]
    [[ "$output" == *"nothing was changed"* ]]
    [ -e "$HOME/Downloads/k.pem" ]
    [ ! -e "$HOME/.ssh/config.d/sshelf.conf" ]
}

@test "pass -e stores a password and marks an imported host" {
    fake_keyring_tools
    mkdir -p "$HOME/.ssh/config.d"
    printf 'Host legacy\n    HostName legacy.example.test\n' > "$HOME/.ssh/config.d/access.conf"
    printf 'Include config.d/*.conf\n' > "$HOME/.ssh/config"
    run bash -c "printf 'pw-1\npw-1\n' | '$MENU' pass -e legacy"
    [ "$status" -eq 0 ]
    [ "$(sed -n 2p "$HOME/.ssh/config.d/access.conf")" = "    # sshelf: keyring" ]
    [ -e "$HOME/.ssh/config.d/access.conf.bak" ]

    run "$MENU" legacy
    [[ "$output" == *"SSHPASS=pw-1" ]]
}

@test "pass copies to the clipboard and clears it; -p prints; -r removes" {
    fake_keyring_tools
    mkdir -p "$HOME/.keyring"
    printf 'pw-2' > "$HOME/.keyring/lab-01"
    SSHELF_CLIP_SECONDS=1 run "$MENU" pass lab-01
    [ "$status" -eq 0 ]
    [ "$(cat "$HOME/.clip")" = "pw-2" ]
    [[ "$output" != *"pw-2"* ]]
    sleep 2
    [ -z "$(cat "$HOME/.clip")" ]

    run "$MENU" pass -p lab-01
    [ "$output" = "pw-2" ]

    run "$MENU" pass -r lab-01
    [ "$status" -eq 0 ]
    run "$MENU" pass -p lab-01
    [ "$status" -eq 1 ]
    [[ "$output" == *"no password stored for 'lab-01'"* ]]
}

@test "pass -e refuses mismatched passwords" {
    fake_keyring_tools
    run bash -c "printf 'one\ntwo\n' | '$MENU' pass -e lab-01"
    [ "$status" -eq 1 ]
    [[ "$output" == *"passwords do not match"* ]]
    [ ! -e "$HOME/.keyring/lab-01" ]
}

@test "a keyring host without a stored password falls back to plain ssh" {
    fake_keyring_tools
    printf 'Host qa-old\n    # sshelf: keyring\n' >> "$HOME/.ssh/config"
    run "$MENU" qa-old
    [[ "$output" == *"no password stored for 'qa-old'"* ]]
    [[ "$output" == *"ssh -- qa-old" ]]
}

@test "pass explains how to install secret-tool when it is missing" {
    if command -v secret-tool >/dev/null; then skip "secret-tool is installed here"; fi
    run "$MENU" pass lab-01
    [ "$status" -eq 1 ]
    [[ "$output" == *"sudo apt install libsecret-tools"* ]]
}

# --- HIDE_HOSTS ------------------------------------------------------------

@test "HIDE_HOSTS keeps matching hosts out of the menu; -a shows them" {
    printf 'Host github.com-work gitlab.com\n    HostName github.com\n' >> "$HOME/.ssh/config"
    mkdir -p "$XDG_CONFIG_HOME/sshelf"
    printf 'HIDE_HOSTS=github.com* gitlab.com  jump.*\n' > "$XDG_CONFIG_HOME/sshelf/config"
    run "$MENU" -l ssh/
    [ "$output" = "ssh/bastion
ssh/lab-01" ]
    run "$MENU" -a -l ssh/
    [[ "$output" == *"ssh/github.com-work"* ]]
    [[ "$output" == *"ssh/jump.example.test"* ]]
}

@test "hidden hosts still count as existing for new" {
    mkdir -p "$XDG_CONFIG_HOME/sshelf"
    printf 'HIDE_HOSTS=bastion\n' > "$XDG_CONFIG_HOME/sshelf/config"
    run bash -c "printf 'bastion\n' | '$MENU' new"
    [[ "$output" == *"'bastion' already exists"* ]]
}

# --- share -----------------------------------------------------------------

share_setup() {
    fake_keyring_tools
    fake_private_key "$HOME/.ssh/keys/team-a.pem"
    fake_private_key "$HOME/.ssh/keys/solo.pem"
    cat >> "$HOME/.ssh/config" <<'CFG'

Host qa-shop
    HostName 192.0.2.50
    User ops
    Port 2222
    # sshelf: keyring

Host db
    HostName db.example.test
    User admin
    Port 2200
    IdentityFile ~/.ssh/keys/solo.pem

Host app-01 app-02
    User deploy
    IdentityFile ~/.ssh/keys/team-a.pem

Host app-01
    HostName 192.0.2.11
    ProxyJump bastion
CFG
    mkdir -p "$HOME/.keyring"
    printf 's3cret' > "$HOME/.keyring/qa-shop"
}

@test "share of a keyring host prints the command and hands over the password" {
    share_setup
    run "$MENU" share -p qa-shop
    [ "$status" -eq 0 ]
    [[ "$output" == *"ssh -p 2222 ops@192.0.2.50"* ]]
    [[ "$output" == *"Password: s3cret"* ]]

    run "$MENU" share qa-shop
    [[ "$output" != *"s3cret"* ]]
    [ "$(cat "$HOME/.clip")" = "s3cret" ]
}

@test "share of a host without key or stored password prints only the command" {
    share_setup
    run "$MENU" share lab-01
    [ "$status" -eq 0 ]
    [[ "$output" == *"  ssh 192.0.2.10"* ]]
    [[ "$output" != *"''"* ]]
    [[ "$output" == *"share the password yourself"* ]]
}

@test "share of an unknown host fails" {
    run "$MENU" share nope
    [ "$status" -eq 1 ]
    [[ "$output" == *"unknown host 'nope'"* ]]
}

@test "share of a key host: encrypted 7z with the key and a working connect.sh" {
    has_7z || skip "7z not installed"
    share_setup
    run bash -c "printf 'y\n' | '$MENU' share -p -o '$BATS_TEST_TMPDIR/db.7z' db"
    [ "$status" -eq 0 ]
    [ "$(mode "$BATS_TEST_TMPDIR/db.7z")" = "600" ]
    pw=$(sed -n 's/^Archive password: //p' <<< "$output")
    [ ${#pw} -eq 24 ]

    # file names are hidden without the password
    run sevenzip l -pwrong "$BATS_TEST_TMPDIR/db.7z"
    [ "$status" -ne 0 ]

    mkdir "$BATS_TEST_TMPDIR/x"
    sevenzip x -p"$pw" -o"$BATS_TEST_TMPDIR/x" "$BATS_TEST_TMPDIR/db.7z" >/dev/null
    d="$BATS_TEST_TMPDIR/x/db"
    cmp "$d/solo.pem" "$HOME/.ssh/keys/solo.pem"
    grep -q 'ssh -i solo.pem -o IdentitiesOnly=yes -p 2200 admin@db.example.test' "$d/README.txt"
    chmod 644 "$d/solo.pem"            # as after a careless unzip
    run "$d/connect.sh"
    [ "$output" = "ssh -i solo.pem -o IdentitiesOnly=yes -p 2200 admin@db.example.test" ]
    [ "$(mode "$d/solo.pem")" = "600" ]
}

@test "share warns when the key opens other hosts, and stops if you say no" {
    has_7z || skip "7z not installed"
    share_setup
    run bash -c "printf 'n\n' | '$MENU' share -o '$BATS_TEST_TMPDIR/a.7z' app-02"
    [ "$status" -eq 1 ]
    [[ "$output" == *"this key also opens 1 other host(s): app-01"* ]]
    [ ! -e "$BATS_TEST_TMPDIR/a.7z" ]
}

@test "share keeps ProxyJump and warns about it" {
    has_7z || skip "7z not installed"
    share_setup
    run bash -c "printf 'y\ny\n' | '$MENU' share -p -o '$BATS_TEST_TMPDIR/b.7z' app-01"
    [ "$status" -eq 0 ]
    [[ "$output" == *"ProxyJump 'bastion'"* ]]
    [[ "$output" == *"ssh -J bastion deploy@192.0.2.11"* ]]
}

@test "share never overwrites an existing archive" {
    has_7z || skip "7z not installed"
    share_setup
    touch "$BATS_TEST_TMPDIR/db.7z"
    run "$MENU" share -o "$BATS_TEST_TMPDIR/db.7z" db
    [ "$status" -eq 1 ]
    [[ "$output" == *"already exists"* ]]
}

# --- settings from before the rename (Script Selector) ---------------------

@test "a not-yet-migrated setup keeps working: old config, hosts file and marker" {
    fake_keyring_tools
    mkdir -p "$XDG_CONFIG_HOME/script-selector" "$HOME/.ssh/config.d"
    printf 'SSH_CONFIG=~/.ssh/legacy-config\n' > "$XDG_CONFIG_HOME/script-selector/config"
    printf 'Include config.d/script-selector.conf\n' > "$HOME/.ssh/legacy-config"
    printf 'Host old-qa\n    HostName 192.0.2.60\n    # script-selector: keyring\n' \
        > "$HOME/.ssh/config.d/script-selector.conf"
    mkdir -p "$HOME/.keyring"
    printf 'pw-old' > "$HOME/.keyring/old-qa"
    run "$MENU" -l ssh/
    [ "$output" = "ssh/old-qa" ]
    run "$MENU" old-qa
    [[ "$output" == *"SSHPASS=pw-old" ]]
}

@test "old environment variable names still work" {
    SCRIPT_SELECTOR_DIR="$HOME/scripts/qa" run "$MENU" -l
    [ "${lines[0]}" = "api" ]
}

# --- etc-hosts -------------------------------------------------------------

etc_setup() {
    printf '127.0.0.1\tlocalhost\n127.0.1.1\tmybox\n\n# IPv6\n::1\tip6-localhost ip6-loopback\n' > "$SSHELF_ETC_HOSTS"
    cp "$SSHELF_ETC_HOSTS" "$BATS_TEST_TMPDIR/etc-hosts.orig"
}

@test "etc-hosts add writes a marked block and keeps the rest of the file" {
    etc_setup
    run bash -c "printf 'y\n' | '$MENU' etc-hosts add qa-shop.internal 192.0.2.50"
    [ "$status" -eq 0 ]
    [[ "$output" == *"+192.0.2.50"*"qa-shop.internal"* ]]
    head -5 "$SSHELF_ETC_HOSTS" | cmp - "$BATS_TEST_TMPDIR/etc-hosts.orig"
    grep -q '^# BEGIN sshelf' "$SSHELF_ETC_HOSTS"
    grep -qx "192.0.2.50"$'\t'"qa-shop.internal" "$SSHELF_ETC_HOSTS"
    grep -qx '# END sshelf' "$SSHELF_ETC_HOSTS"
    ls "$SSHELF_ETC_HOSTS".sshelf-bak-* >/dev/null

    run "$MENU" etc-hosts list
    [[ "$output" == "192.0.2.50"*"qa-shop.internal" ]]
}

@test "etc-hosts add again is a no-op; a new IP asks and replaces" {
    etc_setup
    printf 'y\n' | "$MENU" etc-hosts add qa-shop.internal 192.0.2.50 2>/dev/null
    run "$MENU" etc-hosts add qa-shop.internal 192.0.2.50
    [[ "$output" == *"already points to 192.0.2.50"* ]]
    run bash -c "printf 'y\ny\n' | '$MENU' etc-hosts add qa-shop.internal 192.0.2.51"
    [ "$status" -eq 0 ]
    [ "$(grep -c qa-shop.internal "$SSHELF_ETC_HOSTS")" = "1" ]
    grep -q '192.0.2.51' "$SSHELF_ETC_HOSTS"
}

@test "etc-hosts never touches names defined outside its block" {
    etc_setup
    run "$MENU" etc-hosts add mybox 192.0.2.9
    [ "$status" -eq 1 ]
    [[ "$output" == *"outside the sshelf block"* ]]
    cmp "$SSHELF_ETC_HOSTS" "$BATS_TEST_TMPDIR/etc-hosts.orig"
}

@test "etc-hosts validates the IP and the name, and warns about .local" {
    etc_setup
    run "$MENU" etc-hosts add good.internal 192.0.2.300
    [[ "$output" == *"not an IP address"* ]]
    run "$MENU" etc-hosts add 'bad name' 192.0.2.1
    [[ "$output" == *"invalid name"* ]]
    run bash -c "printf 'n\n' | '$MENU' etc-hosts add box.local 192.0.2.1"
    [[ "$output" == *"mDNS"* ]]
    [ "$status" -eq 1 ]
    cmp "$SSHELF_ETC_HOSTS" "$BATS_TEST_TMPDIR/etc-hosts.orig"
}

@test "etc-hosts add takes the IP from the ssh host of the same base name" {
    etc_setup
    run bash -c "printf 'y\n' | '$MENU' etc-hosts add lab-01.internal"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Using the IP of ssh host lab-01: 192.0.2.10"* ]]
    grep -q 'lab-01.internal' "$SSHELF_ETC_HOSTS"
}

@test "etc-hosts remove deletes the name and the empty block, restoring the file" {
    etc_setup
    printf 'y\n' | "$MENU" etc-hosts add qa-shop.internal 192.0.2.50 2>/dev/null
    run bash -c "printf 'y\n' | '$MENU' etc-hosts remove qa-shop.internal"
    [ "$status" -eq 0 ]
    cmp "$SSHELF_ETC_HOSTS" "$BATS_TEST_TMPDIR/etc-hosts.orig"
}

@test "cancelling leaves the hosts file untouched" {
    etc_setup
    run bash -c "printf 'n\n' | '$MENU' etc-hosts add qa-shop.internal 192.0.2.50"
    [ "$status" -eq 1 ]
    cmp "$SSHELF_ETC_HOSTS" "$BATS_TEST_TMPDIR/etc-hosts.orig"
}

@test "new offers an /etc/hosts name when the address is an IP" {
    fake_keyring_tools
    etc_setup
    run bash -c "printf 'qa-api\n192.0.2.70\n\n\n4\ny\ny\ny\n\ny\n' | '$MENU' new"
    [ "$status" -eq 0 ]
    grep -qx "192.0.2.70"$'\t'"qa-api.internal" "$SSHELF_ETC_HOSTS"
}

@test "etc-hosts notes loopback addresses but still adds them (tunnels)" {
    etc_setup
    run bash -c "printf 'y\n' | '$MENU' etc-hosts add tunnel.internal 127.0.0.1"
    [ "$status" -eq 0 ]
    [[ "$output" == *"loopback"* ]]
    grep -qx "127.0.0.1"$'\t'"tunnel.internal" "$SSHELF_ETC_HOSTS"
}

# --- doctor ----------------------------------------------------------------

doctor_setup() {
    fake_keyring_tools
    mkdir -p "$HOME/.ssh/config.d" "$HOME/.ssh/keys"
    chmod 700 "$HOME/.ssh" "$HOME/.ssh/keys"
    ssh-keygen -q -t ed25519 -N '' -f "$HOME/.ssh/keys/open.pem" -C test        # no passphrase
    ssh-keygen -q -t ed25519 -N 'pp-123' -f "$HOME/.ssh/keys/locked.pem" -C test
    ssh-keygen -q -t ed25519 -N 'pp-123' -f "$HOME/.ssh/keys/spare.pem" -C test # used by nobody
    printf 'Include config.d/sshelf.conf\n' > "$HOME/.ssh/config"
    cat > "$HOME/.ssh/config.d/sshelf.conf" <<'CFG'
Host app-01 app-02
    IdentityFile ~/.ssh/keys/open.pem
Host db
    IdentityFile ~/.ssh/keys/locked.pem
Host gone
    IdentityFile ~/.ssh/keys/missing.pem
Host qa-shop
    HostName 192.0.2.50
    # sshelf: keyring
CFG
    chmod 600 "$HOME/.ssh/config" "$HOME/.ssh/config.d/sshelf.conf"
    printf '#!/bin/bash\nsshpass -p hunter2 ssh ops@192.0.2.9\n' > "$HOME/scripts/legacy.sh"
}

@test "doctor reports problems without printing secrets, and changes nothing" {
    doctor_setup
    chmod 664 "$HOME/.ssh/config"
    before=$(tree_modes "$HOME/.ssh")
    run "$MENU" doctor
    [ "$status" -eq 2 ]
    [[ "$output" == *"warn  ssh config ~/.ssh/config is 664; should be 600"* ]]
    [[ "$output" == *"FAIL  ~/.ssh/keys/missing.pem is used by gone but does not exist"* ]]
    [[ "$output" == *"warn  ~/.ssh/keys/open.pem has no passphrase"* ]]
    [[ "$output" != *"locked.pem has no passphrase"* ]]
    [[ "$output" == *"info  ~/.ssh/keys/open.pem opens 2 hosts: app-01 app-02"* ]] ||
        [[ "$output" == *"info  ~/.ssh/keys/open.pem opens 2 hosts: app-02 app-01"* ]]
    [[ "$output" == *"info  ~/.ssh/keys/spare.pem is not used by any host"* ]]
    [[ "$output" == *"warn  qa-shop is marked for the keyring but has no password"* ]]
    [[ "$output" == *"warn  ~/scripts/legacy.sh has a password written in it"* ]]
    [[ "$output" != *"hunter2"* ]]
    [ "$before" = "$(tree_modes "$HOME/.ssh")" ]
}

@test "doctor --fix repairs permissions only after asking" {
    doctor_setup
    chmod 664 "$HOME/.ssh/config"
    chmod 644 "$HOME/.ssh/keys/locked.pem"
    run bash -c "printf 'n\n' | '$MENU' doctor --fix"
    [ "$(mode "$HOME/.ssh/config")" = "664" ]
    run bash -c "printf 'y\n' | '$MENU' doctor --fix"
    [[ "$output" == *"Fixed 2 permission(s)."* ]]
    [ "$(mode "$HOME/.ssh/config")" = "600" ]
    [ "$(mode "$HOME/.ssh/keys/locked.pem")" = "600" ]
}

@test "doctor scans extra folders and spots pasted private keys" {
    doctor_setup
    mkdir -p "$HOME/old"
    printf '#!/bin/bash\ncat <<K\n-----BEGIN OPENSSH PRIVATE KEY-----\nabc\nK\n' > "$HOME/old/k.sh"
    run "$MENU" doctor "$HOME/old"
    [[ "$output" == *"FAIL  ~/old/k.sh contains a private key"* ]]
    fake_private_key "$HOME/old/pems/loose.pem"
    run "$MENU" doctor "$HOME/old"
    [[ "$output" == *"warn  ~/old/pems/loose.pem is a private key outside ~/.ssh"* ]]
}

@test "doctor flags a hosts file that ~/.ssh/config does not include, and old-name leftovers" {
    doctor_setup
    : > "$HOME/.ssh/config"
    mkdir -p "$XDG_CONFIG_HOME/script-selector"
    run "$MENU" doctor
    [[ "$output" == *"sshelf.conf is not included by ~/.ssh/config"* ]]
    [[ "$output" == *"script-selector still exists"* ]]
}

@test "doctor is quiet and exits 0 on a healthy setup" {
    fake_keyring_tools
    rm -f "$HOME/scripts"/*.sh "$HOME/scripts"/*/*.sh
    mkdir -p "$HOME/.ssh/config.d" "$HOME/.ssh/keys"
    chmod 700 "$HOME/.ssh" "$HOME/.ssh/keys"
    ssh-keygen -q -t ed25519 -N 'pp-123' -f "$HOME/.ssh/keys/k.pem" -C test
    printf 'Include config.d/sshelf.conf\n' > "$HOME/.ssh/config"
    printf 'Host web\n    HostName 192.0.2.5\n    IdentityFile ~/.ssh/keys/k.pem\n' > "$HOME/.ssh/config.d/sshelf.conf"
    chmod 600 "$HOME/.ssh/config" "$HOME/.ssh/config.d/sshelf.conf"
    run "$MENU" doctor
    [[ "$output" == *"Summary: 0 problem(s), 0 warning(s)."* ]]
    [ "$status" -eq 0 ]
}

# --- types and the two-level menu ------------------------------------------

@test "the menu asks for the type first: access, then folders, with counts" {
    run bash -c "printf 'q\n' | '$MENU' -n"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Choose a type"* ]]
    [[ "$output" == *"1)  access   3 entries"*"2)  prod     1 entry"*"3)  qa       1 entry"*"4)  tasks    1 entry"* ]]
    [[ "$output" != *"ssh/bastion"* ]]
}

@test "picking a type lists its entries; an access connects without asking" {
    run bash -c "printf '1\n3\n' | '$MENU' -n"
    [[ "$output" == *"access  ·  3 entries"* ]]
    [[ "$output" == *"1)  bastion"* ]]
    [[ "$output" == *"ssh -- lab-01"* ]]
    [[ "$output" != *"Run "* ]]
}

@test "other types ask before running, and no is the default" {
    run bash -c "printf '2\n1\n\n' | '$MENU' -n"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Run prod/web? [y/N]"* ]]
    [[ "$output" != *"ran prod web"* ]]
    run bash -c "printf '2\n1\ny\n' | '$MENU' -n"
    [[ "$output" == *"ran prod web"* ]]
}

@test "b goes back to the types" {
    run bash -c "printf '1\nb\n4\n1\ny\n' | '$MENU' -n"
    [[ "$output" == *"(b back, q quit)"* ]]
    [[ "$output" == *"ran backup"* ]]
}

@test "a header sets the type and a summary shown in the menu" {
    printf '#!/bin/bash\n# type: Access\n# summary: Tunnel to the QA database\necho tunnel\n' > "$HOME/scripts/qa/db-tunnel.sh"
    run bash -c "printf '1\nq\n' | '$MENU' -n"
    [[ "$output" == *"1)  access   4 entries"* ]]
    [[ "$output" =~ qa/db-tunnel\ +Tunnel\ to\ the\ QA\ database ]]
    run bash -c "printf '1\n1\n' | '$MENU' -n"
    [[ "$output" == *"tunnel"* ]]
    [[ "$output" != *"Run qa/db-tunnel?"* ]]
}

@test "-t opens a type directly and filters -l; unknown types list the known ones" {
    run "$MENU" -l -t access
    [ "$output" = "ssh/bastion
ssh/jump.example.test
ssh/lab-01" ]
    run bash -c "printf '1\ny\n' | '$MENU' -n -t prod"
    [[ "$output" == *"ran prod web"* ]]
    run "$MENU" -l -t nope
    [ "$status" -eq 1 ]
    [[ "$output" == *"types: access prod qa tasks"* ]]
}

@test "a filter or a single type skips the type step; exact names never ask" {
    run bash -c "printf '1\ny\n' | '$MENU' -n web"
    [[ "$output" != *"(1)"* ]]
    rm -rf "$HOME/scripts"
    run bash -c "printf '1\n' | '$MENU' -n"
    [[ "$output" == *"access  ·  3 entries"* ]]
    [[ "$output" == *"1)  bastion"* ]]
    [[ "$output" == *"ssh -- bastion"* ]]
    run "$MENU" lab-01
    [ "$output" = "ssh -- lab-01" ]
}

@test "MENU=flat keeps one list; a bad MENU value warns and falls back" {
    flat_menu
    run bash -c "printf 'q\n' | '$MENU' -n"
    [[ "$output" == *"1)  backup"* ]]
    printf 'MENU=tree\n' > "$XDG_CONFIG_HOME/sshelf/config"
    run bash -c "printf 'q\n' | '$MENU' -n"
    [[ "$output" == *"MENU must be grouped or flat"* ]]
    [[ "$output" == *"access   3 entries"* ]]
}

# --- arguments for scripts -------------------------------------------------

args_setup() {
    printf '#!/bin/bash\n# summary: Restart a service\n# args: SERVICE [--dry-run]\nprintf "arg=[%%s]\\n" "$@"\n' > "$HOME/scripts/restart.sh"
}

@test "NAME -- ARGS passes the arguments to the script, spaces and all" {
    args_setup
    run "$MENU" restart -- nginx --dry-run 'two words'
    [ "$status" -eq 0 ]
    [ "$output" = "arg=[nginx]
arg=[--dry-run]
arg=[two words]" ]
}

@test "arguments are refused for SSH hosts and without --" {
    run "$MENU" lab-01 -- uptime
    [ "$status" -eq 1 ]
    [[ "$output" == *"arguments after -- are for scripts"* ]]
    run "$MENU" lab-01 uptime
    [ "$status" -eq 1 ]
    [[ "$output" == *"NAME -- ARGS"* ]]
}

@test "a filter with -- passes the arguments to the script picked in the menu" {
    args_setup
    printf 'echo other\n' > "$HOME/scripts/restart-all.sh"
    run bash -c "printf '2\ny\n' | '$MENU' -n rest -- redis"
    [[ "$output" == *"Run restart redis? [y/N]"* ]]
    [[ "$output" == *"arg=[redis]"* ]]
}

@test "the menu asks for arguments when the script declares # args:" {
    args_setup
    run bash -c "printf '4\n2\nnginx --dry-run\ny\n' | '$MENU' -n"
    [[ "$output" == *"restart takes: SERVICE [--dry-run]"* ]]
    [[ "$output" == *"Run restart nginx --dry-run? [y/N]"* ]]
    [[ "$output" == *"arg=[nginx]"*"arg=[--dry-run]"* ]]
    run bash -c "printf '4\n2\n\ny\n' | '$MENU' -n"
    [[ "$output" == *"Run restart? [y/N]"* ]]
    [[ "$output" == *"arg=[]"* ]]          # printf with no arguments: none were passed
    [[ "$output" != *"arg=[nginx]"* ]]
}

@test "scripts without # args: are not asked for arguments" {
    run bash -c "printf '4\n1\ny\n' | '$MENU' -n"
    [[ "$output" != *"Arguments"* ]]
    [[ "$output" == *"ran backup"* ]]
}

# --- shebang ---------------------------------------------------------------

which_shell='if [ -n "$BASH_VERSION" ]; then echo "shell=bash"; else echo "shell=other"; fi'

@test "a script without #! runs with bash" {
    printf '%s\n' "$which_shell" > "$HOME/scripts/plain.sh"
    run "$MENU" plain
    [ "$output" = "shell=bash" ]
}

@test "a #!/bin/sh script runs with sh, executable or not" {
    command -v sh >/dev/null || skip "no sh"
    [ "$(rpath "$(command -v sh)")" != "$(rpath "$(command -v bash)")" ] || skip "sh is bash here"
    printf '#!/bin/sh\n%s\n' "$which_shell" > "$HOME/scripts/posix.sh"
    run "$MENU" posix
    [ "$output" = "shell=other" ]
    chmod +x "$HOME/scripts/posix.sh"
    run "$MENU" posix
    [ "$output" = "shell=other" ]
}

@test "#!/usr/bin/env python3 runs Python, with arguments and from the scripts folder" {
    command -v python3 >/dev/null || skip "no python3"
    printf '#!/usr/bin/env python3\n# summary: Python task\nimport os, sys\nprint("py", sys.argv[1:], os.getcwd())\n' > "$HOME/scripts/report.sh"
    run "$MENU" report -- a 'b c'
    [ "$output" = "py ['a', 'b c'] $HOME/scripts" ]
}

@test "a shebang with an argument passes it as one argument" {
    printf '#!/bin/bash -e\nfalse\necho "not reached"\n' > "$HOME/scripts/strict.sh"
    run "$MENU" strict
    [ "$status" -ne 0 ]
    [[ "$output" != *"not reached"* ]]
}

@test "Windows line endings in the #! line still work" {
    printf '#!/bin/bash\r\necho "crlf ok"\n' > "$HOME/scripts/win.sh"
    chmod +x "$HOME/scripts/win.sh"
    run "$MENU" win
    [ "$output" = "crlf ok" ]
}

@test "a missing interpreter is a clear error" {
    printf '#!/opt/nowhere/interp\necho x\n' > "$HOME/scripts/broken.sh"
    run "$MENU" broken
    [ "$status" -eq 1 ]
    [[ "$output" == *"broken.sh: interpreter not found: /opt/nowhere/interp"* ]]
    printf '#!/usr/bin/env no-such-lang\necho x\n' > "$HOME/scripts/broken.sh"
    run "$MENU" broken
    [ "$status" -eq 1 ]
    [[ "$output" == *"'no-such-lang' is not installed"* ]]
}

# --- Tab completion ----------------------------------------------------------

# complete WORD... : what Tab offers for the last word, one per line
complete_words() {
    bash -c 'source "$1"; shift; COMP_WORDS=("$@"); COMP_CWORD=$(( $# - 1 )); _sshelf; printf "%s\n" "${COMPREPLY[@]}"' \
        _ "$BATS_TEST_DIRNAME/../completions/sshelf.bash" "$MENU" "$@"
}

@test "Tab completes subcommands and entry names, full and short" {
    run complete_words ""
    [[ "$output" == *"doctor"* && "$output" == *"etc-hosts"* ]]
    [[ "$output" == *"prod/web"* && "$output" == *"lab-01"* && "$output" == *"ssh/lab-01"* ]]
    run complete_words we
    [ "$output" = "web" ]
    run complete_words prod/
    [ "$output" = "prod/web" ]
}

@test "Tab completes types after -t, options after -, and only -- after a name" {
    run complete_words -t ""
    [ "$output" = "access
prod
qa
tasks" ]
    run complete_words -l
    [ "$output" = "-l" ]
    run complete_words web ""
    [ "$output" = "--" ]
}

@test "Tab completes hosts for pass and share, hidden hosts included" {
    mkdir -p "$XDG_CONFIG_HOME/sshelf"
    printf 'HIDE_HOSTS=bastion\n' > "$XDG_CONFIG_HOME/sshelf/config"
    run complete_words pass ""
    [ "$output" = "bastion
jump.example.test
lab-01" ]
    run complete_words share la
    [ "$output" = "lab-01" ]
    run complete_words pass -
    [[ "$output" == *"-e"* ]]
}

@test "Tab completes etc-hosts actions, names to add and names to remove" {
    printf '127.0.0.1\tlocalhost\n\n# BEGIN sshelf (managed by sshelf etc-hosts; edit with care)\n192.0.2.10\tlab-01.internal\n# END sshelf\n' > "$SSHELF_ETC_HOSTS"
    run complete_words etc-hosts ""
    [ "$output" = "list
add
remove
-h" ]
    run complete_words etc-hosts add la
    [ "$output" = "lab-01.internal" ]
    run complete_words etc-hosts remove ""
    [ "$output" = "lab-01.internal" ]
}

@test "after -- Tab offers files, and __complete prints nothing on errors" {
    touch "$HOME/scripts/input.txt"
    cd "$HOME/scripts"
    run complete_words web -- inp
    [ "$output" = "input.txt" ]
    run "$MENU" __complete nonsense
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

# --- -m: several accesses in tmux ---------------------------------------------

# A fake tmux: logs every call (one line, %q-quoted) and hands out ids.
fake_tmux() {
    cat > "$HOME/bin/tmux" <<'T'
#!/usr/bin/env bash
log=$HOME/tmux.log
printf '%q ' "$@" >> "$log"; printf '\n' >> "$log"
n=$(( $(cat "$HOME/tmux.n" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$HOME/tmux.n"
case $1 in
    has-session) [[ -e $HOME/tmux.session ]]; exit $? ;;
    list-keys)   [[ -e $HOME/tmux.keyS ]] && echo "bind-key -T prefix S something"; exit 0 ;;
    new-session|new-window)
        printf '%s' "${@: -1}" > "$HOME/tmux.cmd"      # the pane's command, unquoted
        if [[ $1 == new-window && $2 == -d ]]; then echo "@$n %$n"; else echo "\$1 @$n %$n"; fi ;;
    split-window) echo "%$n" ;;
esac
exit 0
T
    chmod +x "$HOME/bin/tmux"
}

@test "-m without tmux says how to install it" {
    SSHELF_TMUX=no-such-tmux run "$MENU" -m lab-01
    [ "$status" -eq 1 ]
    [[ "$output" == *"apt install tmux"* && "$output" == *"brew install tmux"* ]]
}

@test "-m NAME NAME opens a new tmux session with one pane each, tiled, and attaches" {
    fake_tmux
    run "$MENU" -m lab-01 bastion
    [ "$status" -eq 0 ]
    log=$(cat "$HOME/tmux.log")
    [[ "$log" == *"new-session -d -s sshelf -n lab-01"* ]]
    [ "$(grep -c '^split-window' "$HOME/tmux.log")" = "1" ]
    [[ "$log" == *"select-layout"*"tiled"* ]]
    [[ "$log" == *"rename-window -t @2 2\ accesses"* ]]
    [[ "$log" == *"pane-border-format"*"SYNC\ ON"* ]]
    [[ "$log" == *"@sshelf lab-01"* && "$log" == *"@sshelf bastion"* ]]
    [[ "$log" == *"bind-key -T prefix S set-window-option synchronize-panes"* ]]
    [[ "$log" == *"attach-session -t =sshelf"* ]]
    [[ "$output" == *"Opened 2 accesses in tmux (panes)"* && "$output" == *"Ctrl-b S"* ]]
}

@test "each pane runs sshelf for its host and stays open after the connection ends" {
    fake_tmux
    "$MENU" -m lab-01 >/dev/null 2>&1
    cmd=$(cat "$HOME/tmux.cmd")
    [[ "$cmd" == *"bash -c"* ]]
    run bash -c "printf '\n' | { $cmd ; }"
    [[ "$output" == *"ssh -- lab-01"* ]]
    [[ "$output" == *"[lab-01 closed (exit 0). Press Enter to close this pane.]"* ]]
}

@test "-m with a filter that matches several asks first; scripts are not accesses" {
    fake_tmux
    run bash -c "printf 'n\n' | '$MENU' -m t"
    [[ "$output" == *"Open 2 accesses: bastion jump.example.test?"* ]]
    [ ! -e "$HOME/tmux.log" ] || ! grep -q new-session "$HOME/tmux.log"
    run "$MENU" -m web
    [ "$status" -eq 1 ]
    [[ "$output" == *"no access matches 'web'"* ]]
}

@test "-m menu takes several numbers and ranges, and re-prompts on bad input" {
    fake_tmux
    run bash -c "printf '9\nx\n1 3\n' | '$MENU' -n -m"
    [[ "$output" == *"open several"* ]]
    [[ "$output" == *"one or more"* ]]
    [[ "$output" == *"invalid choice: '9'"* && "$output" == *"invalid choice: 'x'"* ]]
    grep -q 'new-session -d -s sshelf -n bastion' "$HOME/tmux.log"
    grep -q '@sshelf lab-01' "$HOME/tmux.log"
    ! grep -q '@sshelf jump.example.test' "$HOME/tmux.log"
    : > "$HOME/tmux.log"
    run bash -c "printf '1-3\n' | '$MENU' -n -m"
    [ "$(grep -c '^split-window' "$HOME/tmux.log")" = "2" ]
}

@test "more than 4, or MULTI_LAYOUT=tabs, opens tabs instead of panes" {
    fake_tmux
    mkdir -p "$XDG_CONFIG_HOME/sshelf"
    printf 'MULTI_LAYOUT=tabs\n' > "$XDG_CONFIG_HOME/sshelf/config"
    run "$MENU" -m lab-01 bastion
    ! grep -q '^split-window' "$HOME/tmux.log"
    [ "$(grep -c '^new-window' "$HOME/tmux.log")" = "1" ]
    [[ "$output" == *"(tabs)"* ]]
    printf 'Host h1\nHost h2\nHost h3\nHost h4\nHost h5\n' >> "$HOME/.ssh/config"
    : > "$XDG_CONFIG_HOME/sshelf/config"; : > "$HOME/tmux.log"
    run "$MENU" -m h1 h2 h3 h4 h5
    [ "$(grep -c '^new-window' "$HOME/tmux.log")" = "4" ]
}

@test "inside tmux, -m adds a window to the current session and does not attach" {
    fake_tmux
    TMUX=/tmp/fake,1,0 run "$MENU" -m lab-01 bastion
    [ "$status" -eq 0 ]
    ! grep -q '^new-session' "$HOME/tmux.log"
    grep -q '^new-window -n lab-01' "$HOME/tmux.log"
    ! grep -q '^attach-session' "$HOME/tmux.log"
}

@test "an open sshelf session is offered back; a taken Ctrl-b S is left alone" {
    fake_tmux
    touch "$HOME/tmux.session" "$HOME/tmux.keyS"
    run bash -c "printf 'y\n' | '$MENU' -n -m"
    [[ "$output" == *"Go back to it?"* ]]
    grep -q '^attach-session -t =sshelf' "$HOME/tmux.log"
    ! grep -q '^new-window' "$HOME/tmux.log"
    : > "$HOME/tmux.log"
    run "$MENU" -m lab-01
    grep -q '^new-window -t =sshelf: -n lab-01' "$HOME/tmux.log"
    ! grep -q '^bind-key' "$HOME/tmux.log"
    [[ "$output" == *"setw synchronize-panes"* ]]
}

@test "Tab after -m keeps offering accesses (several names), never scripts" {
    run complete_words -m lab-01 ""
    [ "$output" = "bastion
jump.example.test
lab-01" ]
}

# --- macOS ---------------------------------------------------------------------
# A fake uname makes sshelf take its macOS paths on any system.

fake_macos() {
    printf '#!/bin/sh\necho Darwin\n' > "$HOME/bin/uname"
    chmod +x "$HOME/bin/uname"
    unset SSHELF_KEYRING
}

@test "on macOS, install hints name brew packages" {
    fake_macos
    SSHELF_TMUX=no-such-tmux run "$MENU" -m lab-01
    [[ "$output" == *"brew install tmux"* ]]
    [[ "$output" != *"apt install"* ]]
    run "$MENU" doctor
    [[ "$output" != *"apt install"* ]]
    [[ "$output" != *"secret-tool"* ]]
}

@test "on macOS, passwords go to the Keychain through stdin, never on the command line" {
    fake_macos
    fake_keyring_tools                     # for sshpass; secret-tool must stay unused
    cat > "$HOME/bin/security" <<'SH'
#!/bin/bash
printf '%s\n' "$*" >> "$HOME/security.argv"
case $1 in
    -i) cat >> "$HOME/security.stdin" ;;
    find-generic-password) [[ -s $HOME/security.stdin ]] && printf 'pw "with" \\ odd chars\n' || exit 44 ;;
    delete-generic-password) : > "$HOME/security.stdin" ;;
esac
SH
    chmod +x "$HOME/bin/security"
    run bash -c "printf '%s\n%s\n' 'pw \"with\" \\ odd chars' 'pw \"with\" \\ odd chars' | '$MENU' pass -e lab-01"
    [ "$status" -eq 0 ]
    grep -qF -- '-w "pw \"with\" \\ odd chars"' "$HOME/security.stdin"
    grep -qF -- '-a "lab-01"' "$HOME/security.stdin"
    ! grep -q 'odd chars' "$HOME/security.argv"
    [ ! -e "$HOME/.keyring/lab-01" ]
    run "$MENU" pass -p lab-01
    [ "$output" = 'pw "with" \ odd chars' ]
    run "$MENU" pass -r lab-01
    [ "$status" -eq 0 ]
    grep -q '^delete-generic-password -s sshelf -a lab-01' "$HOME/security.argv"
}

@test "on macOS, the clipboard is pbcopy" {
    fake_macos
    fake_keyring_tools
    export SSHELF_KEYRING=secret-tool
    unset SSHELF_CLIPBOARD
    printf 'pw-9' | "$HOME/bin/secret-tool" store service sshelf host lab-01
    printf '#!/bin/sh\ncat > "$HOME/pbcopy.out"\n' > "$HOME/bin/pbcopy"
    printf '#!/bin/sh\ncat "$HOME/pbcopy.out"\n' > "$HOME/bin/pbpaste"
    chmod +x "$HOME/bin/pbcopy" "$HOME/bin/pbpaste"
    SSHELF_CLIP_SECONDS=1 run "$MENU" pass lab-01
    [ "$status" -eq 0 ]
    [ "$(cat "$HOME/pbcopy.out")" = "pw-9" ]
}

@test "the real Keychain stores, finds and removes a password (macOS only)" {
    [ "$(command uname -s)" = Darwin ] || skip "macOS only"
    kc="$BATS_TEST_TMPDIR/sshelf-test.keychain-db"
    security create-keychain -p test-pass "$kc"
    security unlock-keychain -p test-pass "$kc"
    export SSHELF_KEYRING=keychain SSHELF_KEYCHAIN="$kc"
    fake_keyring_tools
    tricky='p a"ss\word $HOME'
    run bash -c "printf '%s\n%s\n' '$tricky' '$tricky' | '$MENU' pass -e lab-01"
    [ "$status" -eq 0 ]
    run "$MENU" pass -p lab-01
    [ "$output" = "$tricky" ]
    run "$MENU" doctor
    [[ "$output" == *"lab-01 has a stored password"* ]]
    run "$MENU" pass -r lab-01
    run "$MENU" pass -p lab-01
    [ "$status" -ne 0 ]
    security delete-keychain "$kc"
}

@test "Tab completion also works in zsh through bashcompinit" {
    command -v zsh >/dev/null || skip "zsh not installed"
    run zsh -fc "autoload -Uz compinit && compinit -u -d '$BATS_TEST_TMPDIR/zcomp'; autoload -U +X bashcompinit && bashcompinit
        source '$BATS_TEST_DIRNAME/../completions/sshelf.bash'
        COMP_WORDS=('$MENU' pass ''); COMP_CWORD=2; _sshelf; print -r -- \"\${COMPREPLY[*]}\""
    [ "$output" = "bastion jump.example.test lab-01" ]
}
