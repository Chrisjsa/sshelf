#!/usr/bin/env bats
# Tests for menu.sh. Everything runs against a throwaway HOME: no real
# scripts or SSH config are read. A fake `ssh` on PATH records its arguments.

MENU="$BATS_TEST_DIRNAME/../menu.sh"

setup() {
    export HOME="$BATS_TEST_TMPDIR/home"
    export XDG_CONFIG_HOME="$HOME/.config"
    unset SCRIPT_SELECTOR_DIR SCRIPT_SELECTOR_CONFIG SCRIPT_SELECTOR_NO_FZF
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
    cp "$MENU" "$HOME/scripts/menu.sh"
    run bash -c "printf 'q\n' | '$HOME/scripts/menu.sh' -n"
    [ "$status" -eq 0 ]
    [[ "$output" == *"1) backup"* ]]
    [[ "$output" == *"6) ssh/lab-01"* ]]
    [[ "$output" != *"menu"* ]]
}

@test "numbered choice runs the script from the scripts directory" {
    run bash -c "printf '1\n' | '$MENU' -n"
    [ "$status" -eq 0 ]
    [[ "$output" == *"ran backup in $HOME/scripts"* ]]
}

@test "invalid choices re-prompt instead of running anything" {
    run bash -c "printf '0\n9\nabc\n2\n' | '$MENU' -n"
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
    run bash -c "printf '4\n' | '$MENU' -n"
    [[ "$output" == *"ssh -- bastion"* ]]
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
    mkdir -p "$XDG_CONFIG_HOME/script-selector"
    printf '# comment\nSCRIPTS_DIR = "~/c"  # trailing\nSSH_CONFIG=none\n' \
        > "$XDG_CONFIG_HOME/script-selector/config"

    run "$MENU" -l
    [ "$output" = "from-config" ]

    SCRIPT_SELECTOR_DIR="$HOME/b" run "$MENU" -l
    [ "$output" = "from-env" ]

    SCRIPT_SELECTOR_DIR="$HOME/b" run "$MENU" -l -d "$HOME/a"
    [ "$output" = "from-flag" ]
}

@test "config file is read as data, never executed" {
    mkdir -p "$XDG_CONFIG_HOME/script-selector"
    printf 'touch %s/marker1\nSCRIPTS_DIR=$(touch %s/marker2)\n' "$HOME" "$HOME" \
        > "$XDG_CONFIG_HOME/script-selector/config"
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
    [ "$(stat -c %a "$HOME/.ssh/config.d/access.conf")" = "600" ]
    [[ "$output" == *"Include config.d/access.conf"* ]]

    run "$MENU" import -o "$HOME/.ssh/config.d/access.conf" "$HOME/access"
    [ "$status" -eq 1 ]
    [[ "$output" == *"already exists"* ]]

    SCRIPT_SELECTOR_DIR="$HOME/empty" run "$MENU" -l -d "$HOME/scripts" ssh/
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
