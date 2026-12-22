#!/usr/bin/env bash
#
# install.sh - install sshelf for the current user (no sudo).
#
#   ./install.sh               interactive install
#   ./install.sh --dry-run     show what would be done, change nothing
#   ./install.sh --uninstall   remove the command (your data is kept)
#
# The command is a symlink to sshelf in this repository, so "git pull"
# updates it. Running the installer again is safe: nothing is duplicated.

if [ -z "${BASH_VERSINFO-}" ] || [ "${BASH_VERSINFO[0]}" -lt 4 ]; then
    printf 'install.sh: needs bash 4 or newer (this is %s).\n' "${BASH_VERSION:-not bash}" >&2
    printf '  macOS: brew install bash, then run: bash ./install.sh\n' >&2
    exit 1
fi

set -euo pipefail

case $(uname -s) in
    Darwin) readonly PLATFORM=macos ;;
    *)      readonly PLATFORM=linux ;;
esac

# real_path PATH: absolute path with symlinks resolved (GNU and BSD alike).
real_path() {
    local p=$1 target dir n=0
    while [[ -L $p ]] && (( n++ < 40 )); do
        target=$(readlink -- "$p")
        if [[ $target == /* ]]; then p=$target; else p=$(dirname -- "$p")/$target; fi
    done
    if [[ -d $p ]]; then (cd -P -- "$p" 2>/dev/null && pwd -P); return; fi
    dir=$(cd -P -- "$(dirname -- "$p")" 2>/dev/null && pwd -P) || return 1
    printf '%s/%s\n' "${dir%/}" "${p##*/}"
}

# sed_inplace SED_ARGS... FILE: "sed -i" for GNU and BSD sed.
sed_inplace() {
    local file=${*: -1}
    sed -i.sshelf-tmp "$@" && rm -f -- "$file.sshelf-tmp"
}

readonly PROG=${0##*/}
REPO_DIR=$(cd -- "$(dirname -- "$(real_path "${BASH_SOURCE[0]}")")" && pwd)
readonly REPO_DIR
readonly MENU="$REPO_DIR/sshelf"
readonly CONFIG_FILE="${SSHELF_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/sshelf/config}"
readonly BASHRC="$HOME/.bashrc"
# The startup file of the login shell gets the block: ~/.zshrc for zsh
# (the macOS default), ~/.bashrc otherwise. SSHELF_RC overrides it.
if [[ -n ${SSHELF_RC:-} ]]; then RC_FILE=$SSHELF_RC
elif [[ ${SHELL##*/} == zsh ]]; then RC_FILE=$HOME/.zshrc
else RC_FILE=$BASHRC; fi
readonly RC_FILE
readonly MARK_BEGIN="# >>> sshelf >>>"
readonly MARK_END="# <<< sshelf <<<"
readonly OLD_NAMES=(ssh-menu.sh ssh-menu menu.sh)
# Before 3.0 the project was called Script Selector (script-selector, menu.sh).
readonly LEGACY=script-selector
readonly LEGACY_MARK_BEGIN="# >>> script-selector >>>"
readonly LEGACY_MARK_END="# <<< script-selector <<<"

dry_run=0 assume_yes=0 action=install opt_name="" opt_dir=""

usage() {
    cat <<EOF
Usage: ./$PROG [options]

Install sshelf as a command for the current user. No sudo needed.

  -n NAME       Command name (asked if not given; default sshelf).
  -d DIR        Folder for the command (default ~/.local/bin).
  -y            Accept the default answer to every question.
  --dry-run     Show what would be done; change nothing.
  --uninstall   Remove the command and the PATH line. Config, hosts,
                keys and keyring passwords are kept.
  -h            Show this help.
EOF
}

say()  { printf '%s\n' "$*" >&2; }
warn() { printf '%s: %s\n' "$PROG" "$*" >&2; }
die()  { warn "$*"; exit 1; }

# shellcheck disable=SC2088  # a literal "~/" is the point here
tilde() { if [[ $1 == "$HOME"/* ]]; then printf '~/%s' "${1#"$HOME"/}"; else printf '%s' "$1"; fi; }

# Run a command, or only print it in dry-run mode.
do_run() {
    if (( dry_run )); then
        say "  [dry-run] $*"
    else
        "$@"
    fi
}

ask() {   # ask VAR "Question" default
    local reply
    if (( assume_yes || dry_run )); then
        printf -v "$1" '%s' "$3"
        say "$2 [$3]: $3"
        return
    fi
    printf '%s [%s]: ' "$2" "$3" >&2
    IFS= read -r reply || { say ""; die "cancelled"; }
    reply=${reply#"${reply%%[![:space:]]*}"}
    reply=${reply%"${reply##*[![:space:]]}"}
    printf -v "$1" '%s' "${reply:-$3}"
}

confirm() {   # confirm "Question" y|n
    local reply hint="y/N"
    [[ $2 == y ]] && hint="Y/n"
    if (( assume_yes || dry_run )); then
        say "$1 [$hint]: $2"
        [[ $2 == y ]]
        return
    fi
    printf '%s [%s]: ' "$1" "$hint" >&2
    IFS= read -r reply || { say ""; die "cancelled"; }
    reply=${reply,,}
    reply=${reply:-$2}
    [[ $reply == y || $reply == yes || $reply == s || $reply == si ]]
}

in_path() {
    local dir=$1 entry
    local -a entries
    IFS=: read -r -a entries <<< "$PATH"
    for entry in "${entries[@]}"; do
        [[ ${entry/#\~/$HOME} == "$dir" ]] && return 0
    done
    return 1
}

points_to_us() { [[ -L $1 && $(real_path "$1" 2>/dev/null) == "$(real_path "$MENU")" ]]; }

expand() { local p=${1/#\~/$HOME}; printf '%s' "${p%/}"; }

# Old copies: executables named like the menu, in PATH, that are not our symlink.
find_old_copies() {
    local entry name f
    local -a entries
    local -A seen=()
    IFS=: read -r -a entries <<< "$PATH"
    for entry in "${entries[@]}"; do
        entry=${entry/#\~/$HOME}
        for name in "${OLD_NAMES[@]}"; do
            f=$entry/$name
            [[ -f $f && -x $f && -z ${seen[$f]:-} ]] || continue
            seen[$f]=1
            points_to_us "$f" && continue
            grep -q 'SSH_DIRECTORY=' "$f" 2>/dev/null && printf '%s\n' "$f"
        done
    done
}

# Folder hardcoded in an old copy (SSH_DIRECTORY="..."), if any.
old_scripts_dir() {
    local line
    line=$(grep -m1 -E '^[[:space:]]*SSH_DIRECTORY=' "$1" 2>/dev/null) || return 1
    line=${line#*=}
    line=${line%%#*}
    line=${line//\"/}
    line=${line//\'/}
    line=${line//[[:space:]]/}
    [[ -n $line ]] && printf '%s' "${line%/}"
}

# Commands installed before the rename: symlinks to this repo's old menu.sh.
find_old_links() {
    local entry f
    local -a entries
    local -A seen=()
    IFS=: read -r -a entries <<< "$PATH"
    for entry in "${entries[@]}" "$HOME/.local/bin" "$HOME/bin"; do
        entry=${entry/#\~/$HOME}
        [[ -d $entry && -z ${seen[$entry]:-} ]] || continue
        seen[$entry]=1
        for f in "$entry"/*; do
            [[ -L $f && $(readlink -- "$f") == "$REPO_DIR/menu.sh" ]] && printf '%s\n' "$f"
        done
    done
    return 0
}

# Move settings saved under the old name to the new one. Each step asks first.
migrate_legacy() {
    local old_cfg_dir=${XDG_CONFIG_HOME:-$HOME/.config}/$LEGACY
    local new_cfg_dir old_hosts=$HOME/.ssh/config.d/$LEGACY.conf new_hosts=$HOME/.ssh/config.d/sshelf.conf
    local f stamp host pw n=0
    local -a files=() hosts=()
    new_cfg_dir=$(dirname -- "$CONFIG_FILE")
    stamp=$(date +%Y%m%d-%H%M%S)

    if [[ -d $old_cfg_dir && -z ${SSHELF_CONFIG:-} ]]; then
        if [[ -e $new_cfg_dir ]]; then
            warn "both $(tilde "$old_cfg_dir") and $(tilde "$new_cfg_dir") exist; keeping both, using the new one"
        elif confirm "Move the old config folder $(tilde "$old_cfg_dir") to $(tilde "$new_cfg_dir")?" y; then
            do_run mv -- "$old_cfg_dir" "$new_cfg_dir"
            if [[ -f $CONFIG_FILE ]]; then
                do_run sed_inplace "s#config\.d/$LEGACY\.conf#config.d/sshelf.conf#g" "$CONFIG_FILE"
            fi
        fi
    fi

    if [[ -f $old_hosts && ! -e $new_hosts ]] &&
        confirm "Rename $(tilde "$old_hosts") to sshelf.conf (and its Include line)?" y; then
        do_run mv -- "$old_hosts" "$new_hosts"
        if [[ -f $HOME/.ssh/config ]] && grep -q "config\.d/$LEGACY\.conf" "$HOME/.ssh/config"; then
            do_run cp -p -- "$HOME/.ssh/config" "$HOME/.ssh/config.bak-$stamp"
            do_run sed_inplace "s#config\.d/$LEGACY\.conf#config.d/sshelf.conf#g" "$HOME/.ssh/config"
        fi
    fi

    mapfile -t files < <(grep -lsxF "    # $LEGACY: keyring" "$HOME/.ssh/config" "$HOME"/.ssh/config.d/* 2>/dev/null || true)
    if (( ${#files[@]} > 0 )) && confirm "Update the keyring marker in ${#files[@]} ssh config file(s)?" y; then
        for f in "${files[@]}"; do
            do_run sed_inplace "s/^    # $LEGACY: keyring\$/    # sshelf: keyring/" "$f"
        done
    fi

    if command -v secret-tool >/dev/null; then
        mapfile -t hosts < <(secret-tool search --all service "$LEGACY" 2>&1 |
                             sed -n 's/^attribute\.host = //p' | sort -u)
    fi
    if (( ${#hosts[@]} > 0 )) && confirm "Move ${#hosts[@]} keyring password(s) to the new name?" y; then
        for host in "${hosts[@]}"; do
            if (( dry_run )); then say "  [dry-run] keyring: move $host"; continue; fi
            pw=$(secret-tool lookup service "$LEGACY" host "$host") || continue
            if [[ -z $(secret-tool lookup service sshelf host "$host" 2>/dev/null) ]]; then
                printf '%s' "$pw" | secret-tool store --label="sshelf: $host" service sshelf host "$host"
            fi
            if [[ $(secret-tool lookup service sshelf host "$host") == "$pw" ]]; then
                secret-tool clear service "$LEGACY" host "$host"
                n=$((n + 1))
            else
                warn "keyring: kept the old entry for $host (the new one differs)"
            fi
        done
        (( dry_run )) || say "Moved $n password(s)."
    fi

    if [[ -f $BASHRC ]] && grep -qxF "$LEGACY_MARK_BEGIN" "$BASHRC" &&
        confirm "Rename the PATH block in ~/.bashrc to the new name?" y; then
        do_run cp -p -- "$BASHRC" "$BASHRC.bak-$stamp"
        do_run sed_inplace "s/^$LEGACY_MARK_BEGIN\$/$MARK_BEGIN/; s/^$LEGACY_MARK_END\$/$MARK_END/" "$BASHRC"
    fi
    return 0
}

check_dependencies() {
    local cmd missing=() optional=()
    for cmd in find sort awk sed ssh; do
        command -v "$cmd" >/dev/null || missing+=("$cmd")
    done
    (( ${#missing[@]} == 0 )) || die "missing required commands: ${missing[*]}"

    say "Optional tools:"
    report() {   # report CMD PACKAGE "what for"
        if command -v "$1" >/dev/null; then
            say "  ok       $1  ($3)"
        else
            say "  missing  $1  ($3)"
            optional+=("$2")
        fi
    }
    report fzf fzf "fuzzy search in the menu"
    report tmux tmux "open several accesses at once (-m)"
    if [[ $PLATFORM == macos ]]; then
        report sshpass hudochenkov/sshpass/sshpass "log in with keyring passwords (third-party tap)"
        report security - "Keychain passwords (part of macOS)"
        report pbcopy - "copy passwords to the clipboard (part of macOS)"
        local -a brew_pkgs=()
        for cmd in "${optional[@]}"; do [[ $cmd != - ]] && brew_pkgs+=("$cmd"); done
        (( ${#brew_pkgs[@]} == 0 )) || say "  Install them with: brew install ${brew_pkgs[*]}"
    else
        report sshpass sshpass "log in with keyring passwords"
        report secret-tool libsecret-tools "keyring passwords"
        if [[ -n ${WAYLAND_DISPLAY:-} ]]; then
            report wl-copy wl-clipboard "copy passwords to the clipboard"
        else
            report xclip xclip "copy passwords to the clipboard"
        fi
        (( ${#optional[@]} == 0 )) || say "  Install them with: sudo apt install ${optional[*]}"
    fi
    say ""
}

# The marked block in the shell startup file (RC_FILE): the PATH line (only when DIR is not in PATH
# already) and the Tab completion for NAME. Replaced as a whole, after asking.
ensure_bashrc_block() {
    local dir=$1 name=$2 path_line="" comp_file comp_line current="" wanted stamp line
    if [[ -f $RC_FILE ]] && grep -qxF "$MARK_BEGIN" "$RC_FILE"; then
        current=$(sed -n "/^$MARK_BEGIN\$/,/^$MARK_END\$/{/^$MARK_BEGIN\$/d;/^$MARK_END\$/d;p;}" "$RC_FILE")
    fi
    # Keep a PATH line we added before (removing it would break the next shell).
    path_line=$(grep -m1 '^export PATH=' <<< "$current" || true)
    if [[ -z $path_line ]] && ! in_path "$dir"; then
        if [[ $dir == "$HOME"/* ]]; then
            path_line="export PATH=\"\$HOME/${dir#"$HOME"/}:\$PATH\""
        else
            path_line="export PATH=\"$dir:\$PATH\""
        fi
        say "$(tilde "$dir") is not in your PATH."
    fi
    comp_file=$REPO_DIR/completions/sshelf.bash
    if [[ $comp_file == "$HOME"/* ]]; then comp_file="\$HOME/${comp_file#"$HOME"/}"; fi
    comp_line="[[ -r \"$comp_file\" ]] && . \"$comp_file\" && complete -F _sshelf $name   # Tab completion"
    if [[ $RC_FILE == *zshrc ]]; then
        # zsh runs the bash completion through bashcompinit (needs compinit first).
        comp_line="(( \$+functions[compdef] )) || { autoload -Uz compinit && compinit -i; }; autoload -U +X bashcompinit && bashcompinit
$comp_line"
    fi
    wanted=$(printf '%s\n%s' "$path_line" "$comp_line" | sed '/^$/d')

    [[ $current == "$wanted" ]] && return 0
    say "Block for $name in $(tilde "$RC_FILE") (PATH and Tab completion):"
    while IFS= read -r line; do say "  $line"; done <<< "$wanted"
    if ! confirm "Write it to $(tilde "$RC_FILE")?" y; then
        say "Add these lines to your shell startup file yourself:"
        while IFS= read -r line; do say "  $line"; done <<< "$wanted"
        return 0
    fi
    if (( dry_run )); then
        say "  [dry-run] write the block to $(tilde "$RC_FILE")"
        return 0
    fi
    if [[ -n $current ]]; then
        stamp=$(date +%Y%m%d-%H%M%S)
        cp -p -- "$RC_FILE" "$RC_FILE.bak-$stamp"
        sed_inplace "/^$MARK_BEGIN\$/,/^$MARK_END\$/d" "$RC_FILE"
    fi
    printf '\n%s\n%s\n%s\n' "$MARK_BEGIN" "$wanted" "$MARK_END" >> "$RC_FILE"
    say "Written. Open a new terminal, or run: source $(tilde "$RC_FILE")"
}

write_config() {
    local rescued=$1
    if [[ -f $CONFIG_FILE ]]; then
        if [[ -n $rescued ]] && ! grep -qE '^[[:space:]]*SCRIPTS_DIR[[:space:]]*=' "$CONFIG_FILE"; then
            if confirm "Add SCRIPTS_DIR=$(tilde "$rescued") to $(tilde "$CONFIG_FILE")?" y; then
                if (( dry_run )); then
                    say "  [dry-run] append SCRIPTS_DIR to $(tilde "$CONFIG_FILE")"
                else
                    printf 'SCRIPTS_DIR=%s\n' "$(tilde "$rescued")" >> "$CONFIG_FILE"
                fi
            fi
        else
            say "Config kept as it is: $(tilde "$CONFIG_FILE")"
        fi
        return
    fi
    local dir_line="# SCRIPTS_DIR=~/scripts"
    [[ -n $rescued ]] && dir_line="SCRIPTS_DIR=$(tilde "$rescued")"
    if (( dry_run )); then
        say "  [dry-run] create $(tilde "$CONFIG_FILE") with: $dir_line"
        return
    fi
    ( umask 077; mkdir -p -- "$(dirname -- "$CONFIG_FILE")" )
    cat > "$CONFIG_FILE" <<EOF
# sshelf settings (KEY=value; read as data, never executed).
$dir_line
# SSH_CONFIG=~/.ssh/config
# USE_FZF=auto
# HOSTS_FILE=~/.ssh/config.d/sshelf.conf
# KEYS_DIR=~/.ssh/keys
# HIDE_HOSTS=github.com* gitlab.com*
EOF
    say "Created $(tilde "$CONFIG_FILE")"
}

do_install() {
    local -a old=()
    local f name dir target rescued="" stamp
    [[ -f $MENU ]] || die "sshelf not found next to $PROG"
    check_dependencies

    migrate_legacy
    local -a old_links=()
    mapfile -t old_links < <(find_old_links)
    mapfile -t old < <(find_old_copies)
    for f in "${old[@]}"; do
        say "Found an old copy of the menu: $(tilde "$f")"
        if [[ -z $rescued ]] && rescued=$(old_scripts_dir "$f"); then
            say "  it lists the scripts in $(tilde "$rescued")"
        fi
    done
    (( ${#old[@]} == 0 )) || say ""

    # Defaults follow the old copy, so the command you are used to keeps working.
    name=$opt_name dir=$opt_dir
    if [[ -z $name ]]; then
        local default_name=sshelf
        (( ${#old[@]} > 0 )) && default_name=${old[0]##*/}
        ask name "Command name" "$default_name"
    fi
    [[ $name =~ ^[A-Za-z0-9._-]+$ ]] || die "invalid command name: $name"
    if [[ -z $dir ]]; then
        local default_dir=$HOME/.local/bin
        (( ${#old[@]} > 0 )) && default_dir=$(dirname -- "${old[0]}")
        ask dir "Install in" "$(tilde "$default_dir")"
    fi
    dir=$(expand "$dir")
    target=$dir/$name
    say ""

    if points_to_us "$target"; then
        say "Already installed: $(tilde "$target") -> $(tilde "$MENU")"
    else
        if [[ -L $target && $(readlink -- "$target") == "$REPO_DIR/menu.sh" ]]; then
            do_run rm -- "$target"            # our own link from before the rename
        elif [[ -e $target || -L $target ]]; then
            say "$(tilde "$target") already exists and is not this installation."
            stamp=$(date +%Y%m%d-%H%M%S)
            confirm "Replace it? It is kept as $(tilde "$target").bak-$stamp" y ||
                die "nothing changed"
            do_run mv -- "$target" "$target.bak-$stamp"
        fi
        [[ -d $dir ]] || do_run mkdir -p -- "$dir"
        do_run ln -s -- "$MENU" "$target"
        (( dry_run )) || say "Installed: $(tilde "$target") -> $(tilde "$MENU")"
    fi

    # Commands from before the rename point to menu.sh, which no longer exists.
    for f in "${old_links[@]}"; do
        [[ $f == "$target" ]] && continue
        if confirm "Remove the old command $(tilde "$f") (it pointed to menu.sh, now sshelf)?" y; then
            do_run rm -- "$f"
        fi
    done

    # Old copies under another name would keep running the outdated script.
    for f in "${old[@]}"; do
        [[ $f == "$target" || ! -e $f ]] && continue
        stamp=$(date +%Y%m%d-%H%M%S)
        if confirm "Rename the old copy $(tilde "$f") to ${f##*/}.bak-$stamp so it stops running?" y; then
            do_run mv -- "$f" "$f.bak-$stamp"
        fi
    done

    write_config "$rescued"
    ensure_bashrc_block "$dir" "$name"
    say ""
    say "Done. Run: $name        (help: $name -h)"
}

do_uninstall() {
    local entry f removed=0 bak
    local -a entries dirs=()
    if [[ -n $opt_dir ]]; then
        dirs=("$(expand "$opt_dir")")
    else
        IFS=: read -r -a entries <<< "$PATH"
        for entry in "${entries[@]}" "$HOME/.local/bin" "$HOME/bin"; do
            dirs+=("${entry/#\~/$HOME}")
        done
    fi
    local -A seen=()
    for entry in "${dirs[@]}"; do
        [[ -d $entry && -z ${seen[$entry]:-} ]] || continue
        seen[$entry]=1
        for f in "$entry"/*; do
            [[ -n $opt_name && ${f##*/} != "$opt_name" ]] && continue
            points_to_us "$f" || continue
            say "Removing $(tilde "$f")"
            do_run rm -- "$f"
            removed=1
            bak=$(compgen -G "$f.bak-*" | LC_ALL=C sort | tail -n 1 || true)
            if [[ -n $bak ]] && confirm "Restore the previous version $(tilde "$bak")?" n; then
                do_run mv -- "$bak" "$f"
            fi
        done
    done
    (( removed )) || say "No installed command found."

    if [[ -f $BASHRC ]] && grep -qxF "$LEGACY_MARK_BEGIN" "$BASHRC"; then
        do_run sed_inplace "/^$LEGACY_MARK_BEGIN\$/,/^$LEGACY_MARK_END\$/d" "$BASHRC"
    fi
    local rc
    for rc in "$BASHRC" "$HOME/.zshrc"; do
        if [[ ! -f $rc ]] || ! grep -qxF "$MARK_BEGIN" "$rc"; then continue; fi
        say "Removing the sshelf block (PATH, Tab completion) from $(tilde "$rc") (backup: $(tilde "$rc").bak)"
        if (( dry_run )); then
            say "  [dry-run] delete the sshelf block from $(tilde "$rc")"
        else
            cp -p -- "$rc" "$rc.bak"
            sed_inplace "/^$MARK_BEGIN\$/,/^$MARK_END\$/d" "$rc"
        fi
    done
    say "Kept: $(tilde "$CONFIG_FILE"), your ssh config, keys and keyring passwords."
}

main() {
    while (( $# )); do
        case $1 in
            -n) opt_name=${2:?-n needs a name}; shift ;;
            -d) opt_dir=${2:?-d needs a folder}; shift ;;
            -y) assume_yes=1 ;;
            --dry-run) dry_run=1 ;;
            --uninstall) action=uninstall ;;
            -h|--help) usage; exit 0 ;;
            *) die "unknown option: $1 (see -h)" ;;
        esac
        shift
    done
    (( dry_run )) && say "Dry run: nothing will be changed."
    if [[ $action == install ]]; then do_install; else do_uninstall; fi
}

main "$@"
