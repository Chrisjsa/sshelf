#!/usr/bin/env bats
# Tests for install.sh, run against a throwaway HOME and a controlled PATH.

INSTALL="$BATS_TEST_DIRNAME/../install.sh"
MENU_REAL="$(realpath "$BATS_TEST_DIRNAME/../menu.sh")"

setup() {
    export HOME="$BATS_TEST_TMPDIR/home"
    export XDG_CONFIG_HOME="$HOME/.config"
    unset SCRIPT_SELECTOR_CONFIG
    mkdir -p "$HOME/bin" "$HOME/access"
    touch "$HOME/.bashrc"
    export PATH="$HOME/bin:/usr/local/bin:/usr/bin:/bin"
}

old_copy() {   # an outdated menu with a hardcoded folder, like the 2024 version
    printf '#!/bin/bash\nSSH_DIRECTORY="%s/access/" # Change this\ncd $SSH_DIRECTORY\n' "$HOME" \
        > "$HOME/bin/$1"
    chmod +x "$HOME/bin/$1"
}

@test "fresh install: link in ~/.local/bin, PATH line, config created" {
    run "$INSTALL" -y
    [ "$status" -eq 0 ]
    [ "$(realpath "$HOME/.local/bin/ssh-menu")" = "$MENU_REAL" ]
    grep -qxF 'export PATH="$HOME/.local/bin:$PATH"' "$HOME/.bashrc"
    grep -qx '# SCRIPTS_DIR=~/scripts' "$XDG_CONFIG_HOME/script-selector/config"
    [ "$(stat -c %a "$XDG_CONFIG_HOME/script-selector")" = "700" ]
}

@test "running it twice changes nothing and does not duplicate the PATH line" {
    run "$INSTALL" -y
    run "$INSTALL" -y
    [ "$status" -eq 0 ]
    [[ "$output" == *"Already installed"* ]]
    [ "$(grep -c '>>> script-selector >>>' "$HOME/.bashrc")" = "1" ]
}

@test "an old copy is replaced in place, backed up, and its folder rescued" {
    old_copy ssh-menu.sh
    run "$INSTALL" -y
    [ "$status" -eq 0 ]
    [[ "$output" == *"Found an old copy of the menu: ~/bin/ssh-menu.sh"* ]]
    [[ "$output" == *"Command name [ssh-menu.sh]"* ]]
    [ "$(realpath "$HOME/bin/ssh-menu.sh")" = "$MENU_REAL" ]
    ls "$HOME"/bin/ssh-menu.sh.bak-* >/dev/null
    grep -qx 'SCRIPTS_DIR=~/access' "$XDG_CONFIG_HOME/script-selector/config"
    # ~/bin is already in PATH: .bashrc is left alone
    [ ! -s "$HOME/.bashrc" ]
}

@test "with a new name, the old copy is renamed so it stops running" {
    old_copy ssh-menu.sh
    run "$INSTALL" -y -n ssh-menu -d "$HOME/bin"
    [ "$status" -eq 0 ]
    [ "$(realpath "$HOME/bin/ssh-menu")" = "$MENU_REAL" ]
    [ ! -e "$HOME/bin/ssh-menu.sh" ]
    ls "$HOME"/bin/ssh-menu.sh.bak-* >/dev/null
}

@test "an existing config is kept; only a missing SCRIPTS_DIR is added" {
    old_copy ssh-menu.sh
    mkdir -p "$XDG_CONFIG_HOME/script-selector"
    printf 'USE_FZF=never\n' > "$XDG_CONFIG_HOME/script-selector/config"
    run "$INSTALL" -y
    [ "$(cat "$XDG_CONFIG_HOME/script-selector/config")" = "USE_FZF=never
SCRIPTS_DIR=~/access" ]
}

@test "dry run changes nothing" {
    old_copy ssh-menu.sh
    before=$(ls -la "$HOME/bin"; cat "$HOME/.bashrc")
    run "$INSTALL" --dry-run
    [ "$status" -eq 0 ]
    [[ "$output" == *"[dry-run] mv"* ]]
    [[ "$output" == *"[dry-run] ln -s"* ]]
    [ "$before" = "$(ls -la "$HOME/bin"; cat "$HOME/.bashrc")" ]
    [ ! -e "$XDG_CONFIG_HOME/script-selector/config" ]
}

@test "the installed command works through the symlink" {
    old_copy ssh-menu.sh
    touch "$HOME/access/app-01.sh"
    run "$INSTALL" -y
    run "$HOME/bin/ssh-menu.sh" -l
    [ "$status" -eq 0 ]
    [ "$output" = "app-01" ]
}

@test "uninstall removes only our link and the PATH block, keeps the config" {
    run "$INSTALL" -y
    printf '#!/bin/sh\n' > "$HOME/.local/bin/other-tool"
    run "$INSTALL" --uninstall -y
    [ "$status" -eq 0 ]
    [ ! -e "$HOME/.local/bin/ssh-menu" ]
    [ -e "$HOME/.local/bin/other-tool" ]
    ! grep -q 'script-selector' "$HOME/.bashrc"
    [ -e "$XDG_CONFIG_HOME/script-selector/config" ]
}

@test "uninstall can restore the old copy" {
    old_copy ssh-menu.sh
    run "$INSTALL" -y
    run bash -c "printf 'y\n' | '$INSTALL' --uninstall"
    [ "$status" -eq 0 ]
    [ -f "$HOME/bin/ssh-menu.sh" ] && [ ! -L "$HOME/bin/ssh-menu.sh" ]
    grep -q SSH_DIRECTORY "$HOME/bin/ssh-menu.sh"
}

@test "bad command name is refused" {
    run "$INSTALL" -y -n 'bad name'
    [ "$status" -eq 1 ]
    [[ "$output" == *"invalid command name"* ]]
}
