#!/usr/bin/env bats
# Tests for install.sh, run against a throwaway HOME and a controlled PATH.

INSTALL="$BATS_TEST_DIRNAME/../install.sh"
load helpers
MENU_REAL="$(rpath "$BATS_TEST_DIRNAME/../sshelf")"

setup() {
    export HOME="$BATS_TEST_TMPDIR/home"
    export XDG_CONFIG_HOME="$HOME/.config"
    unset SSHELF_CONFIG
    mkdir -p "$HOME/bin" "$HOME/access"
    touch "$HOME/.bashrc"
    # The desktop keyring does not depend on $HOME: an empty fake keeps the
    # installer's keyring migration away from the real one.
    printf '#!/bin/sh\nexit 0\n' > "$HOME/bin/secret-tool"
    chmod +x "$HOME/bin/secret-tool"
    export PATH="$HOME/bin:$BASH_DIR:/usr/local/bin:/usr/bin:/bin"
    export SHELL=/bin/bash             # the block goes to ~/.bashrc unless a test says zsh
}

old_copy() {   # an outdated menu with a hardcoded folder, like the 2024 version
    printf '#!/bin/bash\nSSH_DIRECTORY="%s/access/" # Change this\ncd $SSH_DIRECTORY\n' "$HOME" \
        > "$HOME/bin/$1"
    chmod +x "$HOME/bin/$1"
}

@test "fresh install: link in ~/.local/bin, PATH line, config created" {
    run "$INSTALL" -y
    [ "$status" -eq 0 ]
    [ "$(rpath "$HOME/.local/bin/sshelf")" = "$MENU_REAL" ]
    grep -qxF 'export PATH="$HOME/.local/bin:$PATH"' "$HOME/.bashrc"
    grep -qx '# SCRIPTS_DIR=~/scripts' "$XDG_CONFIG_HOME/sshelf/config"
    [ "$(mode "$XDG_CONFIG_HOME/sshelf")" = "700" ]
}

@test "running it twice changes nothing and does not duplicate the PATH line" {
    run "$INSTALL" -y
    run "$INSTALL" -y
    [ "$status" -eq 0 ]
    [[ "$output" == *"Already installed"* ]]
    [ "$(grep -c '>>> sshelf >>>' "$HOME/.bashrc")" = "1" ]
}

@test "an old copy is replaced in place, backed up, and its folder rescued" {
    old_copy ssh-menu.sh
    run "$INSTALL" -y
    [ "$status" -eq 0 ]
    [[ "$output" == *"Found an old copy of the menu: ~/bin/ssh-menu.sh"* ]]
    [[ "$output" == *"Command name [ssh-menu.sh]"* ]]
    [ "$(rpath "$HOME/bin/ssh-menu.sh")" = "$MENU_REAL" ]
    ls "$HOME"/bin/ssh-menu.sh.bak-* >/dev/null
    grep -qx 'SCRIPTS_DIR=~/access' "$XDG_CONFIG_HOME/sshelf/config"
    # ~/bin is already in PATH: the block only loads the Tab completion
    ! grep -q 'export PATH' "$HOME/.bashrc"
    grep -q 'complete -F _sshelf ssh-menu.sh' "$HOME/.bashrc"
}

@test "with a new name, the old copy is renamed so it stops running" {
    old_copy ssh-menu.sh
    run "$INSTALL" -y -n ssh-menu -d "$HOME/bin"
    [ "$status" -eq 0 ]
    [ "$(rpath "$HOME/bin/ssh-menu")" = "$MENU_REAL" ]
    [ ! -e "$HOME/bin/ssh-menu.sh" ]
    ls "$HOME"/bin/ssh-menu.sh.bak-* >/dev/null
}

@test "an existing config is kept; only a missing SCRIPTS_DIR is added" {
    old_copy ssh-menu.sh
    mkdir -p "$XDG_CONFIG_HOME/sshelf"
    printf 'USE_FZF=never\n' > "$XDG_CONFIG_HOME/sshelf/config"
    run "$INSTALL" -y
    [ "$(cat "$XDG_CONFIG_HOME/sshelf/config")" = "USE_FZF=never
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
    [ ! -e "$XDG_CONFIG_HOME/sshelf/config" ]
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
    [ ! -e "$HOME/.local/bin/sshelf" ]
    [ -e "$HOME/.local/bin/other-tool" ]
    ! grep -q 'sshelf' "$HOME/.bashrc"
    [ -e "$XDG_CONFIG_HOME/sshelf/config" ]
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

# --- migration from the old name (Script Selector) -------------------------

legacy_setup() {
    # keyring fake that knows about services and supports "search"
    mkdir -p "$HOME/.kr"
    cat > "$HOME/bin/secret-tool" <<'SH'
#!/bin/bash
cmd=$1; shift
if [[ $1 == --all ]]; then shift; fi
while (( $# )); do case $1 in service) svc=$2; shift;; host) host=$2; shift;; --label=*) ;; esac; shift; done
case $cmd in
    store)  cat > "$HOME/.kr/$svc@$host" ;;
    lookup) cat "$HOME/.kr/$svc@$host" 2>/dev/null ;;
    clear)  rm "$HOME/.kr/$svc@$host" 2>/dev/null ;;
    search) for f in "$HOME"/.kr/"$svc"@*; do [ -e "$f" ] && echo "attribute.host = ${f##*@}"; done ;;
esac
SH
    chmod +x "$HOME/bin/secret-tool"
    printf 'pw-1' > "$HOME/.kr/script-selector@qa-1"

    mkdir -p "$XDG_CONFIG_HOME/script-selector" "$HOME/.ssh/config.d"
    printf '# HOSTS_FILE=~/.ssh/config.d/script-selector.conf\n' > "$XDG_CONFIG_HOME/script-selector/config"
    printf 'Include config.d/script-selector.conf\n' > "$HOME/.ssh/config"
    printf 'Host qa-1\n    HostName 192.0.2.61\n    # script-selector: keyring\n' \
        > "$HOME/.ssh/config.d/script-selector.conf"
    printf '\n# >>> script-selector >>>\nexport PATH="$HOME/x:$PATH"\n# <<< script-selector <<<\n' >> "$HOME/.bashrc"
    # old command: a symlink to REPO/menu.sh, which no longer exists
    ln -s "$(dirname "$MENU_REAL")/menu.sh" "$HOME/bin/script-menu"
}

@test "install migrates a Script Selector setup to sshelf" {
    legacy_setup
    run "$INSTALL" -y
    [ "$status" -eq 0 ]
    # config folder, hosts file, Include, marker
    [ -f "$XDG_CONFIG_HOME/sshelf/config" ]
    [ ! -e "$XDG_CONFIG_HOME/script-selector" ]
    grep -q 'config.d/sshelf.conf' "$XDG_CONFIG_HOME/sshelf/config"
    [ -f "$HOME/.ssh/config.d/sshelf.conf" ]
    [ ! -e "$HOME/.ssh/config.d/script-selector.conf" ]
    [ "$(cat "$HOME/.ssh/config")" = "Include config.d/sshelf.conf" ]
    ls "$HOME"/.ssh/config.bak-* >/dev/null
    grep -qx '    # sshelf: keyring' "$HOME/.ssh/config.d/sshelf.conf"
    # keyring entry moved to the new service
    [ "$(cat "$HOME/.kr/sshelf@qa-1")" = "pw-1" ]
    [ ! -e "$HOME/.kr/script-selector@qa-1" ]
    # PATH block renamed, old command removed, new one installed
    grep -qx '# >>> sshelf >>>' "$HOME/.bashrc"
    ! grep -q 'script-selector' "$HOME/.bashrc"
    [ ! -L "$HOME/bin/script-menu" ]
    [ "$(rpath "$HOME/.local/bin/sshelf")" = "$MENU_REAL" ]
}

@test "migration dry run changes nothing" {
    legacy_setup
    before=$(find "$HOME" -path "$HOME/.kr" -prune -o -print | sort; cat "$HOME/.ssh/config" "$HOME/.bashrc"; ls "$HOME/.kr")
    run "$INSTALL" --dry-run
    [ "$status" -eq 0 ]
    [[ "$output" == *"[dry-run] keyring: move qa-1"* ]]
    [ "$before" = "$(find "$HOME" -path "$HOME/.kr" -prune -o -print | sort; cat "$HOME/.ssh/config" "$HOME/.bashrc"; ls "$HOME/.kr")" ]
}

# --- Tab completion ----------------------------------------------------------

@test "the bashrc block loads the Tab completion for the chosen name, and it works" {
    run "$INSTALL" -y -n shelf
    [ "$status" -eq 0 ]
    grep -q 'completions/sshelf.bash" && complete -F _sshelf shelf' "$HOME/.bashrc"
    run bash -c "source '$HOME/.bashrc' && complete -p shelf"
    [[ "$output" == *"-F _sshelf shelf"* ]]
}

@test "an old PATH-only block is upgraded in place, keeping the PATH line, with a backup" {
    printf '\n# >>> sshelf >>>\nexport PATH="$HOME/.local/bin:$PATH"\n# <<< sshelf <<<\n' >> "$HOME/.bashrc"
    run "$INSTALL" -y
    [ "$status" -eq 0 ]
    [ "$(grep -c '>>> sshelf >>>' "$HOME/.bashrc")" = "1" ]
    grep -qxF 'export PATH="$HOME/.local/bin:$PATH"' "$HOME/.bashrc"
    grep -q 'complete -F _sshelf sshelf' "$HOME/.bashrc"
    ls "$HOME"/.bashrc.bak-* >/dev/null
}

@test "declining the block leaves .bashrc untouched and prints the lines" {
    run bash -c "printf '\n\nn\nn\n' | '$INSTALL'"
    [[ "$output" == *"Add these lines to your shell startup file yourself"* ]]
    [ ! -s "$HOME/.bashrc" ]
}

# --- zsh -------------------------------------------------------------------------

@test "with zsh as the login shell the block goes to ~/.zshrc, with bashcompinit" {
    SHELL=/bin/zsh run "$INSTALL" -y
    [ "$status" -eq 0 ]
    grep -q 'bashcompinit' "$HOME/.zshrc"
    grep -q 'complete -F _sshelf sshelf' "$HOME/.zshrc"
    grep -qxF 'export PATH="$HOME/.local/bin:$PATH"' "$HOME/.zshrc"
    [ ! -s "$HOME/.bashrc" ]
    SHELL=/bin/zsh run "$INSTALL" -y --uninstall
    ! grep -q 'sshelf' "$HOME/.zshrc"
}

@test "zsh really loads the completion from the block" {
    command -v zsh >/dev/null || skip "zsh not installed"
    SHELL=/bin/zsh run "$INSTALL" -y
    run zsh -c "source '$HOME/.zshrc'; print -r -- \"comps=\${_comps[sshelf]}\""
    echo "zsh said: $output"           # shown by bats if the test fails
    [[ "$output" == *"comps=_bash_complete"*"_sshelf"* ]]
}
