#!/usr/bin/env bats
# backup/restore round trips with real gpg, a fake keyring and throwaway HOMEs.
# "home" plays the old computer, "home2" the new one.

MENU="$BATS_TEST_DIRNAME/../menu.sh"

use_home() {   # use_home DIR: point HOME and the fake tools at DIR
    export HOME="$1" XDG_CONFIG_HOME="$1/.config" GNUPGHOME="$1/.gnupg"
    mkdir -p "$HOME/bin" "$GNUPGHOME"
    chmod 700 "$GNUPGHOME"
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
    chmod +x "$HOME/bin/secret-tool"
    export PATH="$HOME/bin:$ORIG_PATH"
}

setup() {
    export ORIG_PATH=${ORIG_PATH:-$PATH}
    unset SCRIPT_SELECTOR_DIR SCRIPT_SELECTOR_CONFIG
    PASS="$BATS_TEST_TMPDIR/passphrase"
    printf 'correct horse battery staple\n' > "$PASS"
    BACKUP="$BATS_TEST_TMPDIR/accesses.gpg"

    use_home "$BATS_TEST_TMPDIR/home"
    mkdir -p "$HOME/.ssh/config.d" "$HOME/.ssh/keys" "$HOME/scripts" "$XDG_CONFIG_HOME/script-selector"
    printf 'Include config.d/*.conf\n\nHost *\n    ServerAliveInterval 30\n' > "$HOME/.ssh/config"
    printf 'Host app-01\n    HostName 192.0.2.11\n    IdentityFile ~/.ssh/keys/team-a.pem\n\nHost qa-shop\n    HostName 192.0.2.50\n    # script-selector: keyring\n' \
        > "$HOME/.ssh/config.d/script-selector.conf"
    printf -- '-----BEGIN RSA PRIVATE KEY-----\nKEYMATERIAL-123\n-----END RSA PRIVATE KEY-----\n' > "$HOME/.ssh/keys/team-a.pem"
    printf 'ssh-rsa AAAA team-a\n' > "$HOME/.ssh/keys/team-a.pem.pub"
    chmod 600 "$HOME/.ssh/keys/team-a.pem"
    printf 'SCRIPTS_DIR=~/scripts\n' > "$XDG_CONFIG_HOME/script-selector/config"
    printf 'echo task\n' > "$HOME/scripts/task.sh"
    mkdir -p "$HOME/.keyring"
    printf 'qa-PASSWORD-456' > "$HOME/.keyring/qa-shop"
}

teardown() {
    for h in "$BATS_TEST_TMPDIR/home" "$BATS_TEST_TMPDIR/home2"; do
        [[ -d $h/.gnupg ]] && GNUPGHOME="$h/.gnupg" gpgconf --kill gpg-agent 2>/dev/null || true
    done
}

@test "round trip: files, permissions and keyring passwords arrive on a new computer" {
    run "$MENU" backup -o "$BACKUP" --passphrase-file "$PASS"
    [ "$status" -eq 0 ]
    [ "$(stat -c %a "$BACKUP")" = "600" ]

    use_home "$BATS_TEST_TMPDIR/home2"
    run "$MENU" restore --passphrase-file "$PASS" "$BACKUP"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Restored 5 file(s), 1 password(s)."* ]]
    old="$BATS_TEST_TMPDIR/home"
    cmp "$old/.ssh/config" "$HOME/.ssh/config"
    cmp "$old/.ssh/config.d/script-selector.conf" "$HOME/.ssh/config.d/script-selector.conf"
    cmp "$old/.ssh/keys/team-a.pem" "$HOME/.ssh/keys/team-a.pem"
    cmp "$old/.config/script-selector/config" "$HOME/.config/script-selector/config"
    [ "$(stat -c %a "$HOME/.ssh/keys/team-a.pem")" = "600" ]
    [ "$(stat -c %a "$HOME/.ssh/keys/team-a.pem.pub")" = "644" ]
    [ "$(stat -c %a "$HOME/.ssh")" = "700" ]
    [ "$(stat -c %a "$HOME/.ssh/keys")" = "700" ]
    [ "$(cat "$HOME/.keyring/qa-shop")" = "qa-PASSWORD-456" ]
    [ ! -e "$HOME/scripts/task.sh" ]

    mkdir -p "$HOME/scripts"     # restored config points here; scripts were not packed (no -s)
    run "$MENU" -l ssh/
    [ "$output" = "ssh/app-01
ssh/qa-shop" ]
}

@test "the backup file is encrypted: no key, password or host in clear" {
    "$MENU" backup -o "$BACKUP" --passphrase-file "$PASS" 2>/dev/null
    ! grep -aq 'KEYMATERIAL-123' "$BACKUP"
    ! grep -aq 'qa-PASSWORD-456' "$BACKUP"
    ! grep -aq "$(printf 'qa-PASSWORD-456' | base64 -w0)" "$BACKUP"
    ! grep -aq '192.0.2.11' "$BACKUP"
}

@test "-s also packs the scripts directory" {
    "$MENU" backup -s -o "$BACKUP" --passphrase-file "$PASS" 2>/dev/null
    use_home "$BATS_TEST_TMPDIR/home2"
    "$MENU" restore --passphrase-file "$PASS" "$BACKUP" 2>/dev/null
    [ "$(cat "$HOME/scripts/task.sh")" = "echo task" ]
}

@test "an existing backup file is never overwritten" {
    touch "$BACKUP"
    run "$MENU" backup -o "$BACKUP" --passphrase-file "$PASS"
    [ "$status" -eq 1 ]
    [[ "$output" == *"already exists"* ]]
    [ ! -s "$BACKUP" ]
}

@test "a wrong passphrase restores nothing" {
    "$MENU" backup -o "$BACKUP" --passphrase-file "$PASS" 2>/dev/null
    use_home "$BATS_TEST_TMPDIR/home2"
    printf 'wrong\n' > "$BATS_TEST_TMPDIR/wrong"
    run "$MENU" restore --passphrase-file "$BATS_TEST_TMPDIR/wrong" "$BACKUP"
    [ "$status" -eq 1 ]
    [[ "$output" == *"could not decrypt"* ]]
    [ ! -e "$HOME/.ssh" ]
}

@test "restore never overwrites: a different file is saved as .restored-<date>" {
    "$MENU" backup -o "$BACKUP" --passphrase-file "$PASS" 2>/dev/null
    printf 'Host mine\n' > "$HOME/.ssh/config"
    printf 'other-password' > "$HOME/.keyring/qa-shop"
    run "$MENU" restore --passphrase-file "$PASS" "$BACKUP"
    [ "$status" -eq 0 ]
    [[ "$output" == *"differs    ~/.ssh/config"* ]]
    [[ "$output" == *"kept the current one"* ]]
    [ "$(cat "$HOME/.ssh/config")" = "Host mine" ]
    ls "$HOME"/.ssh/config.restored-* >/dev/null
    [ "$(cat "$HOME/.keyring/qa-shop")" = "other-password" ]
}

@test "restore rejects archives with unsafe paths or links" {
    T="$BATS_TEST_TMPDIR/craft"
    mkdir -p "$T/home"
    printf 'x\n' > "$T/evil"
    tar -C "$T" -czf "$T/bad.tgz" --transform='s,^evil$,home/../../evil,' evil
    gpg --quiet --batch --pinentry-mode loopback --passphrase-file "$PASS" --symmetric -o "$T/bad.gpg" "$T/bad.tgz"
    run "$MENU" restore --passphrase-file "$PASS" "$T/bad.gpg"
    [ "$status" -eq 1 ]
    [[ "$output" == *"unsafe path"* ]]
    [ ! -e "$BATS_TEST_TMPDIR/evil" ]

    ln -s /etc/passwd "$T/home/link"
    tar -C "$T" -czf "$T/link.tgz" home
    gpg --quiet --batch --pinentry-mode loopback --passphrase-file "$PASS" --symmetric -o "$T/link.gpg" "$T/link.tgz"
    run "$MENU" restore --passphrase-file "$PASS" "$T/link.gpg"
    [ "$status" -eq 1 ]
    [[ "$output" == *"unexpected entry type"* ]]
}

@test "no unencrypted staging folder is left behind" {
    export XDG_RUNTIME_DIR="$BATS_TEST_TMPDIR/run"
    mkdir -p "$XDG_RUNTIME_DIR"
    "$MENU" backup -o "$BACKUP" --passphrase-file "$PASS" 2>/dev/null
    use_home "$BATS_TEST_TMPDIR/home2"
    "$MENU" restore --passphrase-file "$PASS" "$BACKUP" 2>/dev/null
    [ -z "$(ls -A "$XDG_RUNTIME_DIR")" ]
}
