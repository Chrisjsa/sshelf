#!/usr/bin/env bash
#
# menu.sh - pick and run a script or an SSH host from one menu.
#
# Entries come from two sources:
#   * *.sh files under the scripts directory (subfolders become groups)
#   * concrete Host entries of the SSH config, Include files too ("ssh" group)
#
# "menu.sh import" converts one-line access scripts into ssh config entries.
#
# Uses fzf when it is installed and the terminal is interactive,
# a numbered menu otherwise. Requires bash >= 4.

set -euo pipefail

readonly PROG=${0##*/}
readonly VERSION="2.2.0"

usage() {
    cat <<EOF
Usage: $PROG [options] [FILTER]
       $PROG new                                    add an SSH access step by step
       $PROG pass [-p|-e|-r] HOST                   keyring password of a host
       $PROG import [-o FILE] [-k KEYS_DIR] [DIR]   scripts -> ssh config entries
       $PROG backup [-o FILE] [-s]                  encrypted backup of your accesses
       $PROG restore BACKUP                         restore it on this computer
       (each command has its own -h)

Pick a script or SSH host and run it.

  FILTER          Exact name runs it directly (e.g. "prod/web" or "web");
                  anything else filters the menu (case-insensitive substring).

Options:
  -d DIR          Scripts directory (overrides env and config file).
  -a              Also show hosts hidden with HIDE_HOSTS.
  -l              List entries and exit.
  -n              Never use fzf; show the numbered menu.
  -h              Show this help.
  -V              Show version.

Settings, highest priority first:
  -d DIR  >  \$SCRIPT_SELECTOR_DIR  >  SCRIPTS_DIR in the config file  >  ~/scripts

Config file: \${SCRIPT_SELECTOR_CONFIG:-\${XDG_CONFIG_HOME:-~/.config}/script-selector/config}
  SCRIPTS_DIR=~/scripts       # folder with your *.sh scripts
  SSH_CONFIG=~/.ssh/config    # "none" disables SSH hosts
  USE_FZF=auto                # auto | never
  HOSTS_FILE=~/.ssh/config.d/script-selector.conf   # where "new" writes
  KEYS_DIR=~/.ssh/keys        # where "new" keeps key files
  HIDE_HOSTS=github.com* gitlab.com*   # hosts kept out of the menu (globs)
EOF
}

die()  { printf '%s: %s\n' "$PROG" "$*" >&2; exit 1; }
warn() { printf '%s: %s\n' "$PROG" "$*" >&2; }

expand_tilde() {
    local p=$1
    # shellcheck disable=SC2088  # matching a literal "~/" on purpose
    if [[ $p == "~" ]]; then
        p=$HOME
    elif [[ $p == "~/"* ]]; then
        p=$HOME/${p#"~/"}
    fi
    printf '%s' "$p"
}

trim() {
    local s=$1
    s=${s#"${s%%[![:space:]]*}"}
    s=${s%"${s##*[![:space:]]}"}
    printf '%s' "$s"
}

# Read KEY=value pairs without sourcing the file (it is data, not code).
cfg_scripts_dir="" cfg_ssh_config="" cfg_use_fzf="" cfg_hosts_file="" cfg_keys_dir="" cfg_hide_hosts=""
read_config() {
    local file=$1 line key value
    [[ -r $file ]] || return 0
    while IFS= read -r line || [[ -n $line ]]; do
        line=$(trim "$line")
        [[ -z $line || $line == \#* ]] && continue
        if [[ $line != *=* ]]; then
            warn "$file: ignoring line without '=': $line"
            continue
        fi
        key=$(trim "${line%%=*}")
        value=$(trim "${line#*=}")
        value=$(trim "${value%%[[:space:]]#*}")  # strip trailing comment
        value=${value#[\"\']}; value=${value%[\"\']}
        case $key in
            SCRIPTS_DIR) cfg_scripts_dir=$value ;;
            SSH_CONFIG)  cfg_ssh_config=$value ;;
            USE_FZF)     cfg_use_fzf=$value ;;
            HOSTS_FILE)  cfg_hosts_file=$value ;;
            KEYS_DIR)    cfg_keys_dir=$value ;;
            HIDE_HOSTS)  cfg_hide_hosts=$value ;;
            *)           warn "$file: unknown key '$key'" ;;
        esac
    done < "$file"
}

# Entry tables: parallel arrays indexed together.
labels=() kinds=() targets=()

add_entry() { labels+=("$1"); kinds+=("$2"); targets+=("$3"); }

collect_scripts() {
    local dir=$1 self path rel
    self=$(realpath -- "${BASH_SOURCE[0]}" 2>/dev/null || true)
    while IFS= read -r -d '' path; do
        [[ -n $self && $(realpath -- "$path") == "$self" ]] && continue
        rel=${path#"$dir"/}
        add_entry "${rel%.sh}" script "$path"
    done < <(find -L "$dir" -mindepth 1 -name '.*' -prune -o \
                  -type f -name '*.sh' -print0 | LC_ALL=C sort -z)
}

# Concrete host aliases only: patterns (*, ?, !) are skipped.
# Include is followed like OpenSSH does: globs allowed, relative paths
# are relative to ~/.ssh, at most 16 levels deep.
declare -A ssh_seen_hosts=() ssh_seen_files=() ssh_host_file=() ssh_keyring=() ssh_key_use=()
readonly KEYRING_MARKER="# script-selector: keyring"

collect_ssh_hosts() { parse_ssh_file "$1" 0; }

# HIDE_HOSTS: space-separated globs of hosts kept out of the menu (still known
# to ssh and to the other commands). -a shows them anyway.
hide_patterns=() show_hidden=0
is_hidden() {
    local pattern
    (( show_hidden )) && return 1
    for pattern in "${hide_patterns[@]}"; do
        # shellcheck disable=SC2053  # the pattern is a glob on purpose
        [[ $1 == $pattern ]] && return 0
    done
    return 1
}

parse_ssh_file() {
    local file=$1 depth=$2 line keyword rest name pattern inc key
    local -a words found block=()
    (( depth <= 16 )) || { warn "$file: Include nested too deeply"; return 0; }
    [[ -r $file && -z ${ssh_seen_files[$file]:-} ]] || return 0
    ssh_seen_files[$file]=1
    while IFS= read -r line || [[ -n $line ]]; do
        line=$(trim "$line")
        if [[ ${line,,} == "$KEYRING_MARKER" ]]; then
            for name in "${block[@]}"; do ssh_keyring[$name]=1; done
            continue
        fi
        [[ -z $line || $line == \#* ]] && continue
        keyword=${line%%[[:space:]=]*}
        rest=$(trim "${line:${#keyword}}")
        rest=$(trim "${rest#=}")
        read -r -a words <<< "$rest"
        case ${keyword,,} in
            host)
                block=()
                for name in "${words[@]}"; do
                    [[ $name == \#* ]] && break
                    [[ $name == *[\*\?\!]* ]] && continue
                    block+=("$name")
                    [[ -n ${ssh_seen_hosts[$name]:-} ]] && continue
                    ssh_seen_hosts[$name]=1
                    ssh_host_file[$name]=$file
                    is_hidden "$name" || add_entry "ssh/$name" ssh "$name"
                done
                ;;
            identityfile)
                key=$(expand_tilde "${words[0]:-}")
                [[ -n $key ]] && ssh_key_use[$key]=$(( ${ssh_key_use[$key]:-0} + ${#block[@]} ))
                ;;
            include)
                for pattern in "${words[@]}"; do
                    [[ $pattern == \#* ]] && break
                    pattern=$(expand_tilde "$pattern")
                    [[ $pattern == /* ]] || pattern=$HOME/.ssh/$pattern
                    mapfile -t found < <(compgen -G "$pattern" | LC_ALL=C sort)
                    for inc in "${found[@]}"; do
                        [[ -f $inc ]] && parse_ssh_file "$inc" $((depth + 1))
                    done
                done
                ;;
        esac
    done < "$file"
}

# ---------------------------------------------------------------------------
# Keyring: passwords live in the desktop keyring (libsecret), never in files.
# ---------------------------------------------------------------------------

keyring_available() { command -v secret-tool >/dev/null; }

keyring_require() {
    keyring_available ||
        die "secret-tool not found; install it with: sudo apt install libsecret-tools"
}

keyring_store() {
    printf '%s' "$2" | secret-tool store --label="script-selector: $1" \
        service script-selector host "$1"
}

keyring_lookup() { secret-tool lookup service script-selector host "$1" 2>/dev/null; }

keyring_clear() { secret-tool clear service script-selector host "$1" 2>/dev/null; }

# Connect to a host; hosts marked for the keyring get their password via sshpass.
# The password goes through the SSHPASS variable, never on the command line.
connect_ssh() {
    local host=$1 pw=""
    if [[ -n ${ssh_keyring[$host]:-} ]]; then
        if ! command -v sshpass >/dev/null; then
            warn "sshpass not found (sudo apt install sshpass); ssh will ask for the password"
        elif ! keyring_available; then
            warn "secret-tool not found (sudo apt install libsecret-tools); ssh will ask for the password"
        elif pw=$(keyring_lookup "$host") && [[ -n $pw ]]; then
            export SSHPASS=$pw
            exec sshpass -e ssh -o StrictHostKeyChecking=accept-new -- "$host"
        else
            warn "no password stored for '$host' (store it with: $PROG pass -e $host)"
        fi
    fi
    exec ssh -- "$host"
}

run_entry() {
    local i=$1
    case ${kinds[i]} in
        script)
            cd -- "$scripts_dir"
            exec bash -- "${targets[i]}"
            ;;
        ssh)
            connect_ssh "${targets[i]}"
            ;;
    esac
}

pick_fzf() {
    local choice
    choice=$(for i in "${!view[@]}"; do
                 printf '%s\t%s\n' "${view[i]}" "${labels[view[i]]}"
             done | fzf --delimiter=$'\t' --with-nth=2 --height=40% --reverse \
                        --prompt='run> ') || exit 0
    picked=${choice%%$'\t'*}
}

pick_numbered() {
    local n=${#view[@]} width=${#view[@]} i reply
    width=${#width}
    for i in "${!view[@]}"; do
        printf '%*d) %s\n' "$width" "$((i + 1))" "${labels[view[i]]}" >&2
    done
    while true; do
        printf 'Select [1-%d] or q to quit: ' "$n" >&2
        IFS= read -r reply || { printf '\n' >&2; exit 0; }
        reply=$(trim "$reply")
        case $reply in
            q|Q) exit 0 ;;
            ''|*[!0-9]*) ;;
            *) if (( 10#$reply >= 1 && 10#$reply <= n )); then
                   picked=${view[10#$reply - 1]}
                   return
               fi ;;
        esac
        warn "invalid choice: '$reply'"
    done
}

# ---------------------------------------------------------------------------
# import: turn one-line SSH access scripts into ~/.ssh/config Host blocks.
# ---------------------------------------------------------------------------

import_usage() {
    cat <<EOF
Usage: $PROG import [-o FILE] [-k KEYS_DIR] [DIR]

Read access scripts (*.sh) in DIR (default: the scripts directory) and print
equivalent ~/.ssh/config Host blocks. Nothing is changed unless -o is given.

Understood: optional "cd DIR", then one "[sshpass -p ...] ssh [-i KEY]
[-p PORT] [-l USER] [-J JUMP] [USER@]HOST" command. Scripts that do anything
else (remote commands, tunnels, -o options, variables) are skipped and listed.

  -o FILE       Write to FILE (created with mode 600; never overwritten).
  -k KEYS_DIR   Point IdentityFile at KEYS_DIR/<key name> instead of the
                key's current path (use after moving your keys).
  -h            Show this help.

Hosts that share a key get one common block, so rotating that key is a
one-line change. Passwords used with sshpass are never copied.
EOF
}

# Show a path with $HOME as ~.
# shellcheck disable=SC2088  # a literal "~/" is the point here
tilde_path() {
    local p=$1
    if [[ $p == "$HOME"/* ]]; then
        printf '~/%s' "${p#"$HOME"/}"
    else
        printf '%s' "$p"
    fi
}

# Expand ~ and a literal $HOME/${HOME}, then make relative paths absolute.
resolve_path() {
    local p=$1 base=$2
    p=${p/#\$\{HOME\}/$HOME}
    p=${p/#\$HOME/$HOME}
    p=$(expand_tilde "$p")
    [[ $p == /* ]] || p=$base/$p
    realpath -m -- "$p"
}

# Parse one access script. Sets p_* on success; p_err on failure.
p_host="" p_user="" p_port="" p_key="" p_jump="" p_pass=0 p_err=""
parse_access_script() {
    local file=$1 line cwd i j n t opt val dest="" has_ssh=0
    local -a tokens
    p_host="" p_user="" p_port="" p_key="" p_jump="" p_pass=0 p_err=""
    cwd=$(dirname -- "$(realpath -- "$file")")
    while IFS= read -r line || [[ -n $line ]]; do
        line=$(trim "$line")
        [[ -z $line || $line == \#* ]] && continue
        line=$(trim "${line%%[[:space:]]#*}")
        line=${line//\"/}
        line=${line//\'/}
        read -r -a tokens <<< "$line"
        n=${#tokens[@]}

        if [[ ${tokens[0]} == cd ]]; then
            cwd=$(resolve_path "${tokens[1]:-$HOME}" "$cwd")
            continue
        fi

        for (( i = 0; i < n; i++ )); do
            [[ ${tokens[i]##*/} == ssh ]] && break
        done
        (( i < n )) || continue          # not an ssh line (echo, clear, ...)
        if (( has_ssh )); then p_err="more than one ssh command"; return 1; fi
        has_ssh=1

        for (( j = 0; j < i; j++ )); do
            [[ ${tokens[j]##*/} == sshpass ]] && p_pass=1
        done

        for (( j = i + 1; j < n; j++ )); do
            t=${tokens[j]}
            # ssh accepts options after the host; any other word is a remote command.
            if [[ -n $dest && $t != -* ]]; then p_err="runs a remote command"; return 1; fi
            t=${t/#\$\{HOME\}/$HOME}
            t=${t/#\$HOME/$HOME}
            if [[ $t == *\$* ]]; then p_err="uses shell variables"; return 1; fi
            case $t in
                -[ipJl]*)
                    opt=${t:1:1} val=${t:2}
                    if [[ -z $val ]]; then
                        (( j + 1 < n )) || { p_err="option -$opt without a value"; return 1; }
                        j=$((j + 1)); val=${tokens[j]}
                    fi
                    case $opt in
                        i) p_key=$(resolve_path "$val" "$cwd") ;;
                        p) p_port=$val ;;
                        J) p_jump=$val ;;
                        l) p_user=$val ;;
                    esac
                    ;;
                -[46ACKTXYaqtvxy]*) ;;     # harmless flags
                -*) p_err="unsupported option $t"; return 1 ;;
                *)  dest=$t ;;
            esac
        done
        [[ -n $dest ]] || { p_err="ssh without a destination"; return 1; }
        if [[ $dest == *@* ]]; then
            p_user=${dest%@*}
            dest=${dest##*@}
        fi
        p_host=$dest
    done < "$file"
    (( has_ssh )) || { p_err="no ssh command"; return 1; }
    if [[ -n $p_port && $p_port == *[!0-9]* ]]; then p_err="invalid port '$p_port'"; return 1; fi
    return 0
}

cmd_import() {
    local out="" keys_dir="" opt src path rel alias k i
    local OPTIND=1
    while getopts ":o:k:h" opt; do
        case $opt in
            o) out=$(expand_tilde "$OPTARG") ;;
            k) keys_dir=$(expand_tilde "$OPTARG"); keys_dir=${keys_dir%/} ;;
            h) import_usage; exit 0 ;;
            :) die "import: option -$OPTARG needs an argument" ;;
            *) die "import: unknown option -$OPTARG" ;;
        esac
    done
    shift $((OPTIND - 1))
    (( $# <= 1 )) || die "import: too many arguments (see '$PROG import -h')"
    src=$(expand_tilde "${1:-$scripts_dir}")
    src=${src%/}
    [[ -d $src ]] || die "import: directory not found: $src"
    if [[ -n $out && -e $out ]]; then
        die "import: $out already exists; pick another name or remove it first"
    fi

    # Hosts already defined, to warn about name clashes.
    [[ $ssh_config == none ]] || collect_ssh_hosts "$ssh_config"

    local -a a_alias=() a_host=() a_user=() a_port=() a_jump=() a_key=() a_pass=()
    local -a skipped=() key_order=() notes=()
    local -A key_count=() used_alias=()
    while IFS= read -r -d '' path; do
        rel=${path#"$src"/}
        alias=${rel%.sh}
        alias=${alias//\//-}
        alias=${alias//[[:space:]]/-}
        if ! parse_access_script "$path"; then
            skipped+=("$rel: $p_err")
            continue
        fi
        if [[ -n ${used_alias[$alias]:-} ]]; then
            skipped+=("$rel: duplicate host name '$alias'")
            continue
        fi
        used_alias[$alias]=1
        if [[ -n ${ssh_seen_hosts[$alias]:-} ]]; then
            notes+=("Host '$alias' already exists in your ssh config: rename one of them")
        fi
        if [[ -n $p_key ]]; then
            [[ -f $p_key ]] || notes+=("$alias: key not found at $(tilde_path "$p_key")")
            [[ -n $keys_dir ]] && p_key=$keys_dir/${p_key##*/}
            if [[ -z ${key_count[$p_key]:-} ]]; then
                key_order+=("$p_key")
                key_count[$p_key]=0
            fi
            key_count[$p_key]=$(( key_count[$p_key] + 1 ))
        fi
        a_alias+=("$alias") a_host+=("$p_host") a_user+=("$p_user") a_port+=("$p_port")
        a_jump+=("$p_jump") a_key+=("$p_key") a_pass+=("$p_pass")
    done < <(find -L "$src" -mindepth 1 -name '.*' -prune -o \
                  -type f -name '*.sh' -print0 | LC_ALL=C sort -z)

    (( ${#a_alias[@]} > 0 )) || {
        printf '%s\n' "${skipped[@]}" >&2
        die "import: no access scripts understood in $src"
    }

    local result
    result=$(
        printf '# Generated by %s import from %s on %s.\n' "$PROG" "$(tilde_path "$src")" "$(date +%F)"
        printf '# Review before use. Passwords are never copied.\n'
        for i in "${!a_alias[@]}"; do
            printf '\nHost %s\n' "${a_alias[i]}"
            printf '    HostName %s\n' "${a_host[i]}"
            [[ -n ${a_user[i]} ]] && printf '    User %s\n' "${a_user[i]}"
            [[ -n ${a_port[i]} ]] && printf '    Port %s\n' "${a_port[i]}"
            [[ -n ${a_jump[i]} ]] && printf '    ProxyJump %s\n' "${a_jump[i]}"
            if [[ -n ${a_key[i]} ]] && (( key_count[${a_key[i]}] == 1 )); then
                printf '    IdentityFile %s\n    IdentitiesOnly yes\n' "$(tilde_path "${a_key[i]}")"
            fi
            if (( a_pass[i] )); then
                printf '    # Used sshpass: the password was NOT copied. ssh will ask for it,\n'
                printf '    # or keep it in the keyring with: %s pass -e %s\n' "$PROG" "${a_alias[i]}"
            fi
        done
        for k in "${key_order[@]}"; do
            (( key_count[$k] > 1 )) || continue
            printf '\n# Shared key: %d hosts use %s\n' "${key_count[$k]}" "$(tilde_path "$k")"
            printf 'Host'
            for i in "${!a_alias[@]}"; do
                [[ ${a_key[i]} == "$k" ]] && printf ' %s' "${a_alias[i]}"
            done
            printf '\n    IdentityFile %s\n    IdentitiesOnly yes\n' "$(tilde_path "$k")"
        done
    )

    if [[ -n $out ]]; then
        mkdir -p -- "$(dirname -- "$out")"
        ( umask 077; printf '%s\n' "$result" > "$out" )
    else
        printf '%s\n' "$result"
    fi

    {
        printf '\nImported %d host(s), %d skipped.\n' "${#a_alias[@]}" "${#skipped[@]}"
        for i in "${skipped[@]}"; do printf '  skipped  %s\n' "$i"; done
        for i in "${notes[@]}"; do printf '  note     %s\n' "$i"; done
        if [[ -n $out ]]; then
            printf 'Written to %s (mode 600).\n' "$(tilde_path "$out")"
            printf 'To use it, add this line at the TOP of ~/.ssh/config, before any Host:\n'
            if [[ $out == "$HOME"/.ssh/* ]]; then
                printf '  Include %s\n' "${out#"$HOME"/.ssh/}"
            else
                printf '  Include %s\n' "$(tilde_path "$out")"
            fi
        fi
    } >&2
}

# ---------------------------------------------------------------------------
# Interactive helpers (prompts go to stderr, answers come from stdin).
# ---------------------------------------------------------------------------

ask() {   # ask VAR "Question" [default]
    local reply
    if [[ -n ${3:-} ]]; then
        printf '%s [%s]: ' "$2" "$3" >&2
    else
        printf '%s: ' "$2" >&2
    fi
    local -a edit=()
    [[ -t 0 ]] && edit=(-e)            # readline: Tab completes paths
    IFS= read -r "${edit[@]}" reply || { printf '\n' >&2; die "cancelled"; }
    reply=$(trim "$reply")
    printf -v "$1" '%s' "${reply:-${3:-}}"
}

confirm() {   # confirm "Question" y|n  (default answer)
    local reply hint="y/N"
    [[ ${2:-n} == y ]] && hint="Y/n"
    printf '%s [%s]: ' "$1" "$hint" >&2
    IFS= read -r reply || { printf '\n' >&2; die "cancelled"; }
    reply=$(trim "${reply,,}")
    reply=${reply:-${2:-n}}
    [[ $reply == y || $reply == yes || $reply == s || $reply == si ]]
}

ask_secret() {   # ask_secret VAR "Question": hidden input, typed twice
    local first second
    printf '%s: ' "$2" >&2
    IFS= read -rs first || { printf '\n' >&2; die "cancelled"; }
    printf '\nRepeat it: ' >&2
    IFS= read -rs second || { printf '\n' >&2; die "cancelled"; }
    printf '\n' >&2
    [[ -n $first ]] || die "empty password"
    [[ $first == "$second" ]] || die "passwords do not match"
    printf -v "$1" '%s' "$first"
}

# Copy to the clipboard and clear it after CLIP_SECONDS if it still holds the value.
clipboard_copy() {
    local value=$1 secs=${SCRIPT_SELECTOR_CLIP_SECONDS:-30}
    local -a copy paste clear
    if [[ -n ${WAYLAND_DISPLAY:-} ]] && command -v wl-copy >/dev/null; then
        copy=(wl-copy) paste=(wl-paste -n) clear=(wl-copy --clear)
    elif [[ -n ${DISPLAY:-} ]] && command -v xclip >/dev/null; then
        copy=(xclip -selection clipboard) paste=(xclip -o -selection clipboard)
        clear=(xclip -selection clipboard)
    elif [[ -n ${DISPLAY:-} ]] && command -v xsel >/dev/null; then
        copy=(xsel -ib) paste=(xsel -ob) clear=(xsel -cb)
    else
        die "no clipboard tool found (sudo apt install wl-clipboard); use -p to print it"
    fi
    printf '%s' "$value" | "${copy[@]}"
    (
        sleep "$secs"
        if [[ $("${paste[@]}" 2>/dev/null) == "$value" ]]; then
            "${clear[@]}" < /dev/null
        fi
    ) </dev/null >/dev/null 2>&1 &
    disown
    printf 'Copied to the clipboard; it will be cleared in %ss.\n' "$secs" >&2
}

# Add the keyring marker under "Host NAME" in the file that defines it.
add_keyring_marker() {
    local host=$1 file=${ssh_host_file[$1]:-} n
    [[ -n $file && -w $file ]] || return 1
    n=$(awk -v h="$host" 'tolower($1) == "host" && NF == 2 && $2 == h { print NR; exit }' "$file")
    [[ -n $n ]] || return 1
    cp -p -- "$file" "$file.bak"
    sed -i "${n}a\\    $KEYRING_MARKER" "$file"
}

# Make sure ~/.ssh/config includes FILE; offer to add the Include line at the top.
ensure_included() {
    local file=$1 main=$HOME/.ssh/config inc stamp
    ssh_seen_files=()
    [[ -r $main ]] && parse_ssh_file "$main" 0 >/dev/null
    [[ -n ${ssh_seen_files[$file]:-} ]] && return 0
    inc=$file
    [[ $inc == "$HOME"/.ssh/* ]] && inc=${inc#"$HOME"/.ssh/}
    printf '\n~/.ssh/config does not include %s yet.\n' "$(tilde_path "$file")" >&2
    if confirm "Add 'Include $inc' at the top of ~/.ssh/config (a backup is kept)?" y; then
        ( umask 077; mkdir -p -- "$HOME/.ssh" )
        if [[ -e $main ]]; then
            stamp=$(date +%Y%m%d-%H%M%S)
            cp -p -- "$main" "$main.bak-$stamp"
            { printf 'Include %s\n\n' "$inc"; cat -- "$main.bak-$stamp"; } > "$main"
            printf 'Done. Backup: %s\n' "$(tilde_path "$main.bak-$stamp")" >&2
        else
            ( umask 077; printf 'Include %s\n' "$inc" > "$main" )
            printf 'Created ~/.ssh/config.\n' >&2
        fi
    else
        printf 'Add this line at the TOP of ~/.ssh/config yourself:\n  Include %s\n' "$inc" >&2
    fi
}

# ---------------------------------------------------------------------------
# pass: read, store or remove the keyring password of a host.
# ---------------------------------------------------------------------------

pass_usage() {
    cat <<EOF
Usage: $PROG pass [-p | -e | -r] HOST

Without options, copy the stored password of HOST to the clipboard and clear
it after 30 seconds. Passwords are kept in the desktop keyring (secret-tool).

  -p    Print the password instead.
  -e    Store or replace the password (asked twice, hidden) and mark HOST in
        its ssh config file so the menu logs in with it.
  -r    Remove the stored password.
  -h    Show this help.
EOF
}

cmd_pass() {
    local mode=copy opt host pw
    local OPTIND=1
    while getopts ":perh" opt; do
        case $opt in
            p) mode=print ;;
            e) mode=edit ;;
            r) mode=remove ;;
            h) pass_usage; exit 0 ;;
            *) die "pass: unknown option -$OPTARG" ;;
        esac
    done
    shift $((OPTIND - 1))
    (( $# == 1 )) || die "pass: give one host (see '$PROG pass -h')"
    host=$1
    keyring_require
    [[ $ssh_config == none ]] || collect_ssh_hosts "$ssh_config"

    case $mode in
        edit)
            ask_secret pw "Password for $host"
            keyring_store "$host" "$pw"
            printf 'Stored in the keyring.\n' >&2
            if [[ -z ${ssh_keyring[$host]:-} ]]; then
                if add_keyring_marker "$host"; then
                    printf 'Marked %s in %s (backup: .bak).\n' "$host" \
                        "$(tilde_path "${ssh_host_file[$host]}")" >&2
                else
                    warn "could not mark '$host' in your ssh config; add this line to its Host block:"
                    printf '    %s\n' "$KEYRING_MARKER" >&2
                fi
            fi
            ;;
        remove)
            keyring_clear "$host" || die "no password stored for '$host'"
            printf 'Removed from the keyring.\n' >&2
            ;;
        print|copy)
            pw=$(keyring_lookup "$host") && [[ -n $pw ]] || die "no password stored for '$host'"
            if [[ $mode == print ]]; then
                printf '%s\n' "$pw"
            else
                clipboard_copy "$pw"
            fi
            ;;
    esac
}

# ---------------------------------------------------------------------------
# new: add an SSH access step by step.
# ---------------------------------------------------------------------------

new_usage() {
    cat <<EOF
Usage: $PROG new

Add an SSH access step by step: name, address, user, port and how to log in
(an existing key, a new key file, or a password kept in the keyring).
Nothing is written until you confirm the summary.

The entry goes to HOSTS_FILE (default ~/.ssh/config.d/script-selector.conf)
and new key files to KEYS_DIR (default ~/.ssh/keys), both set in the config file.
EOF
}

is_private_key() {
    local first
    IFS= read -r first < "$1" 2>/dev/null || return 1
    [[ $first == "-----BEGIN "*"PRIVATE KEY-----" ]]
}

# Append NAME to an existing shared "Host a b ..." block for KEY in FILE, if any.
join_shared_block() {
    local name=$1 key=$2 file=$3 n
    [[ -f $file ]] || return 1
    n=$(awk -v k1="$key" -v k2="$(tilde_path "$key")" '
        tolower($1) == "host" { line = NR; names = NF - 1; next }
        tolower($1) == "identityfile" && ($2 == k1 || $2 == k2) && names > 1 { print line; exit }
    ' "$file")
    [[ -n $n ]] || return 1
    sed -i "${n}s/\$/ $name/" "$file"
}

cmd_new() {
    [[ ${1:-} == -h ]] && { new_usage; exit 0; }
    (( $# == 0 )) || die "new: takes no arguments (see '$PROG new -h')"
    [[ $ssh_config == none ]] || collect_ssh_hosts "$ssh_config"

    local name host user port auth key="" src="" move=1 pw="" k i
    while true; do
        ask name "Name for this access (e.g. qa-shop)"
        if [[ ! $name =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
            warn "use letters, digits, '.', '_' or '-'"
        elif [[ -n ${ssh_seen_hosts[$name]:-} ]]; then
            warn "'$name' already exists in your ssh config"
        else
            break
        fi
    done
    while true; do
        ask host "IP or hostname"
        [[ -n $host && $host != *[[:space:]]* ]] && break
        warn "enter one IP or hostname"
    done
    ask user "User (empty: your local user)"
    while true; do
        ask port "Port" 22
        [[ $port =~ ^[0-9]+$ ]] && (( port >= 1 && port <= 65535 )) && break
        warn "enter a port between 1 and 65535"
    done

    # Known keys: files in KEYS_DIR plus every IdentityFile already in use.
    local -a known=()
    local -A listed=()
    if [[ -d $keys_dir ]]; then
        while IFS= read -r -d '' k; do
            is_private_key "$k" && { known+=("$k"); listed[$k]=1; }
        done < <(find "$keys_dir" -maxdepth 1 -type f ! -name '*.pub' -print0 | LC_ALL=C sort -z)
    fi
    for k in "${!ssh_key_use[@]}"; do
        [[ -f $k && -z ${listed[$k]:-} ]] && { known+=("$k"); listed[$k]=1; }
    done

    printf '\nHow do you log in?\n' >&2
    printf '  1) A key I already have (%d found)\n' "${#known[@]}" >&2
    printf '  2) A new key file (.pem) I just received\n' >&2
    printf '  3) A password, kept in the keyring\n' >&2
    printf '  4) Nothing to set: ssh asks for the password, or uses ssh-agent\n' >&2
    while true; do
        ask auth "Choice" 1
        [[ $auth =~ ^[1-4]$ ]] && break
        warn "choose 1-4"
    done

    case $auth in
        1)
            (( ${#known[@]} > 0 )) || die "no keys found in $(tilde_path "$keys_dir"); run '$PROG new' again and choose 2"
            for i in "${!known[@]}"; do
                printf '  %d) %s  (used by %d host(s))\n' "$((i + 1))" \
                    "$(tilde_path "${known[i]}")" "${ssh_key_use[${known[i]}]:-0}" >&2
            done
            while true; do
                ask i "Key"
                [[ $i =~ ^[0-9]+$ ]] && (( i >= 1 && i <= ${#known[@]} )) && break
                warn "choose 1-${#known[@]}"
            done
            key=${known[i - 1]}
            ;;
        2)
            while true; do
                ask src "Path of the key file"
                src=$(expand_tilde "$src")
                if [[ ! -f $src ]]; then
                    warn "file not found: $src"
                elif ! is_private_key "$src"; then
                    warn "that does not look like a private key"
                else
                    break
                fi
            done
            src=$(realpath -- "$src")
            key=$keys_dir/${src##*/}
            if [[ $src == "$key" ]]; then
                src=""                      # already in place
            elif [[ -e $key ]]; then
                cmp -s -- "$src" "$key" ||
                    die "a different key named ${key##*/} already exists in $(tilde_path "$keys_dir"); rename the file first"
                printf 'This key is already in %s; using that copy.\n' "$(tilde_path "$keys_dir")" >&2
                src=""
            else
                confirm "Move it to $(tilde_path "$keys_dir") so no copy stays behind? (no = copy)" y || move=0
            fi
            ;;
        3)
            keyring_require
            command -v sshpass >/dev/null || warn "sshpass is not installed (sudo apt install sshpass); the menu needs it to log in with the stored password"
            ask_secret pw "Password"
            ;;
    esac

    # Build the entry and show what will happen.
    local block shared=0
    block=$(
        printf '\nHost %s\n    HostName %s\n' "$name" "$host"
        [[ -n $user ]] && printf '    User %s\n' "$user"
        [[ $port != 22 ]] && printf '    Port %s\n' "$port"
        if [[ $auth == 3 ]]; then
            printf '    PreferredAuthentications password,keyboard-interactive\n'
            printf '    %s\n' "$KEYRING_MARKER"
        fi
    )
    printf '\nSummary\n' >&2
    if [[ -n $src ]]; then
        if (( move )); then
            printf '  - move %s to %s (mode 600)\n' "$(tilde_path "$src")" "$(tilde_path "$key")" >&2
        else
            printf '  - copy %s to %s (mode 600)\n' "$(tilde_path "$src")" "$(tilde_path "$key")" >&2
        fi
    fi
    [[ $auth == 3 ]] && printf '  - store the password in the keyring\n' >&2
    printf '  - append to %s:\n%s\n' "$(tilde_path "$hosts_file")" "$block" >&2
    if [[ -n $key ]]; then
        printf '    IdentityFile %s\n    IdentitiesOnly yes\n' "$(tilde_path "$key")" >&2
        printf '    (or, if this key already has a shared block there, %s is added to it)\n' "$name" >&2
    fi
    printf '\n' >&2
    confirm "Write it?" y || die "cancelled; nothing was changed"

    # Apply.
    if [[ -n $src ]]; then
        ( umask 077; mkdir -p -- "$keys_dir" )
        if (( move )); then mv -- "$src" "$key"; else cp -- "$src" "$key"; fi
        chmod 600 -- "$key"
    fi
    ( umask 077; mkdir -p -- "$(dirname -- "$hosts_file")" )
    [[ -e $hosts_file ]] || ( umask 077; : > "$hosts_file" )
    if [[ -n $key ]] && join_shared_block "$name" "$key" "$hosts_file"; then
        shared=1
    fi
    {
        printf '%s\n' "$block"
        if [[ -n $key ]] && (( ! shared )); then
            printf '    IdentityFile %s\n    IdentitiesOnly yes\n' "$(tilde_path "$key")"
        fi
    } >> "$hosts_file"
    if [[ $auth == 3 ]]; then
        keyring_store "$name" "$pw"
    fi
    printf 'Added %s to %s%s.\n' "$name" "$(tilde_path "$hosts_file")" \
        "$( (( shared )) && printf ' (joined the shared block of its key)')" >&2

    if [[ -n $src ]] && ssh-keygen -y -P '' -f "$key" >/dev/null 2>&1; then
        if confirm "This key has no passphrase. Add one now (recommended)?" n; then
            ssh-keygen -p -f "$key"
        fi
    fi
    ensure_included "$hosts_file"
    printf 'Connect with: %s %s   (or: ssh %s)\n' "$PROG" "$name" "$name" >&2
}

# ---------------------------------------------------------------------------
# backup / restore: move your accesses to another computer in one encrypted file.
# ---------------------------------------------------------------------------

backup_usage() {
    cat <<EOF
Usage: $PROG backup [-o FILE] [-s] [--passphrase-file FILE]

Pack your accesses into one file encrypted with gpg (AES-256):
  - the Script Selector config file
  - ~/.ssh/config and every file it includes (inside ~/.ssh)
  - every key file it uses, plus the files in KEYS_DIR
  - the keyring passwords of the hosts marked for the keyring
  - with -s, the scripts directory too

  -o FILE                Output (default ~/script-selector-backup-<date>.gpg;
                         never overwritten).
  -s                     Include the scripts directory.
  --passphrase-file F    Read the passphrase from F (for automation);
                         otherwise gpg asks for it.

Nothing is written unencrypted to disk: the files are staged in a private
folder in memory (\$XDG_RUNTIME_DIR) that is removed afterwards.
Keep the passphrase somewhere safe: without it the backup cannot be opened.
EOF
}

restore_usage() {
    cat <<EOF
Usage: $PROG restore [--passphrase-file FILE] BACKUP

Restore a backup made with '$PROG backup'. Shows what it will do and asks
first. Existing files are never overwritten: if one differs, the restored
version is saved next to it as <file>.restored-<date>. Keys get mode 600 and
passwords go back into the keyring.
EOF
}

# Private staging folder, in memory when possible; removed on exit.
make_private_tmp() {
    local base=${XDG_RUNTIME_DIR:-}
    [[ -n $base && -d $base && -w $base ]] || base=${TMPDIR:-/tmp}
    stage=$(umask 077; mktemp -d "$base/script-selector.XXXXXX")
    trap 'rm -rf -- "$stage"' EXIT
}

gpg_passphrase_args() {   # gpg_passphrase_args FILE -> sets gpg_pass
    gpg_pass=()
    [[ -n $1 ]] || return 0
    [[ -r $1 ]] || die "passphrase file not readable: $1"
    gpg_pass=(--batch --pinentry-mode loopback --passphrase-file "$1")
}

cmd_backup() {
    local out="" with_scripts=0 pass_file="" f rel k n_pw=0 pw host
    while (( $# )); do
        case $1 in
            -o) out=$(expand_tilde "${2:?-o needs a file}"); shift ;;
            -s) with_scripts=1 ;;
            --passphrase-file) pass_file=${2:?--passphrase-file needs a file}; shift ;;
            -h) backup_usage; exit 0 ;;
            *) die "backup: unknown argument $1 (see '$PROG backup -h')" ;;
        esac
        shift
    done
    command -v gpg >/dev/null || die "gpg not found (sudo apt install gnupg)"
    out=${out:-$HOME/script-selector-backup-$(date +%Y%m%d).gpg}
    [[ -e $out ]] && die "backup: $out already exists; choose another name with -o"
    gpg_passphrase_args "$pass_file"

    [[ $ssh_config == none ]] || collect_ssh_hosts "$ssh_config"

    # Gather files, all inside $HOME so they can be restored under another user.
    local -a files=()
    local -A bk_seen=()
    add_file() {
        local path
        path=$(realpath -m -- "$1")
        [[ -f $path && -z ${bk_seen[$path]:-} ]] || return 0
        if [[ $path != "$HOME"/* ]]; then
            warn "skipped (outside your home): $path"
            return 0
        fi
        bk_seen[$path]=1
        files+=("$path")
    }
    local cfg=${SCRIPT_SELECTOR_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/script-selector/config}
    add_file "$cfg"
    for f in "${!ssh_seen_files[@]}"; do add_file "$f"; done
    for k in "${!ssh_key_use[@]}"; do add_file "$k"; add_file "$k.pub"; done
    if [[ -d $keys_dir ]]; then
        while IFS= read -r -d '' f; do add_file "$f"; done < <(find "$keys_dir" -maxdepth 1 -type f -print0)
    fi
    if (( with_scripts )) && [[ -d $scripts_dir ]]; then
        while IFS= read -r -d '' f; do add_file "$f"; done < <(find -L "$scripts_dir" -type f -print0)
    fi

    make_private_tmp
    mkdir -p "$stage/home"
    for f in "${files[@]}"; do
        rel=${f#"$HOME"/}
        mkdir -p -- "$stage/home/$(dirname -- "$rel")"
        cp -p -- "$f" "$stage/home/$rel"
    done

    # Keyring passwords: one "host<TAB>base64(password)" line each.
    : > "$stage/passwords.b64"
    local -a missing_pw=()
    if (( ${#ssh_keyring[@]} > 0 )); then
        if keyring_available; then
            for host in "${!ssh_keyring[@]}"; do
                if pw=$(keyring_lookup "$host") && [[ -n $pw ]]; then
                    printf '%s\t%s\n' "$host" "$(printf '%s' "$pw" | base64 -w0)" >> "$stage/passwords.b64"
                    n_pw=$((n_pw + 1))
                else
                    missing_pw+=("$host")
                fi
            done
        else
            warn "secret-tool not found: keyring passwords are NOT included"
        fi
    fi
    printf 'script-selector backup\nversion=%s\ndate=%s\nfiles=%d\npasswords=%d\n' \
        "$VERSION" "$(date -Is)" "${#files[@]}" "$n_pw" > "$stage/MANIFEST"

    printf 'Backup contents:\n' >&2
    for f in "${files[@]}"; do printf '  %s\n' "$(tilde_path "$f")" >&2; done
    printf '  %d keyring password(s)\n' "$n_pw" >&2
    for host in "${missing_pw[@]}"; do printf '  (no password stored for %s)\n' "$host" >&2; done
    (( ${#files[@]} + n_pw > 0 )) || die "backup: nothing to back up"
    if [[ -z $pass_file ]]; then
        confirm "Create the encrypted backup $(tilde_path "$out")?" y || die "cancelled"
        printf 'gpg will ask for a passphrase. Use a long one and keep it safe.\n' >&2
    fi

    ( umask 077
      tar -C "$stage" -czf - home passwords.b64 MANIFEST |
          gpg --quiet --no-symkey-cache "${gpg_pass[@]}" --symmetric \
              --cipher-algo AES256 --s2k-digest-algo SHA512 --s2k-count 65011712 \
              --output "$out" ) || { rm -f -- "$out"; die "backup failed"; }
    printf 'Encrypted backup written: %s (mode 600)\n' "$(tilde_path "$out")" >&2
    printf 'Restore it on another computer with: %s restore %s\n' "$PROG" "${out##*/}" >&2
}

cmd_restore() {
    local pass_file="" src="" line mode name rel dest stamp host b64 cur pw
    while (( $# )); do
        case $1 in
            --passphrase-file) pass_file=${2:?--passphrase-file needs a file}; shift ;;
            -h) restore_usage; exit 0 ;;
            -*) die "restore: unknown option $1" ;;
            *) [[ -z $src ]] || die "restore: give one backup file"; src=$1 ;;
        esac
        shift
    done
    [[ -n $src ]] || die "restore: give the backup file (see '$PROG restore -h')"
    [[ -f $src ]] || die "restore: file not found: $src"
    command -v gpg >/dev/null || die "gpg not found (sudo apt install gnupg)"
    gpg_passphrase_args "$pass_file"

    make_private_tmp
    gpg --quiet --no-symkey-cache "${gpg_pass[@]}" --decrypt --output "$stage/backup.tgz" "$src" ||
        die "could not decrypt $src (wrong passphrase?)"

    # Accept only plain files and folders under home/, plus our two metadata files.
    while IFS= read -r line; do
        mode=${line:0:1}
        name=${line##* }
        [[ $mode == - || $mode == d ]] || die "restore: unexpected entry type in backup: $name"
        [[ $name == home || $name == home/* || $name == passwords.b64 || $name == MANIFEST ]] ||
            die "restore: unexpected path in backup: $name"
        [[ /$name/ != */../* ]] || die "restore: unsafe path in backup: $name"
    done < <(tar -tvzf "$stage/backup.tgz")
    grep -qx 'script-selector backup' <(tar -xzOf "$stage/backup.tgz" MANIFEST 2>/dev/null) ||
        die "restore: $src is not a Script Selector backup"
    mkdir "$stage/x"
    tar -C "$stage/x" -xzpf "$stage/backup.tgz" --no-same-owner

    # Plan.
    local -a new=() same=() differ=()
    if [[ -d $stage/x/home ]]; then
        while IFS= read -r -d '' f; do
            rel=${f#"$stage/x/home/"}
            dest=$HOME/$rel
            if [[ ! -e $dest ]]; then new+=("$rel")
            elif cmp -s -- "$f" "$dest"; then same+=("$rel")
            else differ+=("$rel"); fi
        done < <(find "$stage/x/home" -type f -print0 | LC_ALL=C sort -z)
    fi
    local -a pw_hosts=()
    while IFS=$'\t' read -r host b64; do
        [[ -n $host ]] && pw_hosts+=("$host")
    done < "$stage/x/passwords.b64"

    printf 'Restore plan (%s):\n' "$(sed -n 's/^date=//p' "$stage/x/MANIFEST")" >&2
    for rel in "${new[@]}"; do printf '  new        ~/%s\n' "$rel" >&2; done
    for rel in "${same[@]}"; do printf '  unchanged  ~/%s\n' "$rel" >&2; done
    for rel in "${differ[@]}"; do printf '  differs    ~/%s  -> kept; restored copy saved as .restored-<date>\n' "$rel" >&2; done
    printf '  %d keyring password(s)\n' "${#pw_hosts[@]}" >&2
    if (( ${#pw_hosts[@]} > 0 )) && ! keyring_available; then
        warn "secret-tool not found: passwords will NOT be restored (sudo apt install libsecret-tools, then run restore again)"
    fi
    if [[ -z $pass_file ]]; then
        confirm "Apply?" y || die "cancelled; nothing was changed"
    fi

    # Apply: never overwrite.
    stamp=$(date +%Y%m%d-%H%M%S)
    for rel in "${new[@]}" "${differ[@]}"; do
        dest=$HOME/$rel
        [[ -e $dest ]] && dest=$dest.restored-$stamp
        ( umask 077; mkdir -p -- "$(dirname -- "$dest")" )
        cp -p -- "$stage/x/home/$rel" "$dest"
        if [[ $rel == .ssh/* ]]; then
            if [[ $rel == *.pub ]]; then chmod 644 -- "$dest"; else chmod 600 -- "$dest"; fi
        fi
    done
    [[ -d $HOME/.ssh ]] && chmod 700 -- "$HOME/.ssh"
    if [[ -n $keys_dir && -d $keys_dir ]]; then chmod 700 -- "$keys_dir"; fi

    local n_pw=0
    if (( ${#pw_hosts[@]} > 0 )) && keyring_available; then
        while IFS=$'\t' read -r host b64; do
            [[ -n $host ]] || continue
            pw=$(printf '%s' "$b64" | base64 -d)
            cur=$(keyring_lookup "$host" || true)
            if [[ -z $cur ]]; then
                keyring_store "$host" "$pw"; n_pw=$((n_pw + 1))
            elif [[ $cur != "$pw" ]]; then
                warn "keyring already has a different password for '$host'; kept the current one"
            fi
        done < "$stage/x/passwords.b64"
    fi
    printf 'Restored %d file(s), %d password(s).' "$(( ${#new[@]} + ${#differ[@]} ))" "$n_pw" >&2
    (( ${#differ[@]} == 0 )) || printf ' Review the .restored-%s files.' "$stamp" >&2
    printf '\n' >&2
}

main() {
    local opt_dir="" list_only=0 no_fzf=0 opt filter="" cmd=""
    case ${1:-} in
        import|new|pass|backup|restore) cmd=$1; shift ;;
    esac
    while [[ -z $cmd ]] && getopts ":d:alnhV" opt; do
        case $opt in
            a) show_hidden=1 ;;
            d) opt_dir=$OPTARG ;;
            l) list_only=1 ;;
            n) no_fzf=1 ;;
            h) usage; exit 0 ;;
            V) printf '%s %s\n' "$PROG" "$VERSION"; exit 0 ;;
            :) die "option -$OPTARG needs an argument (see -h)" ;;
            *) die "unknown option -$OPTARG (see -h)" ;;
        esac
    done
    [[ -n $cmd ]] || shift $((OPTIND - 1))

    read_config "${SCRIPT_SELECTOR_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/script-selector/config}"

    local explicit_dir=${opt_dir:-${SCRIPT_SELECTOR_DIR:-$cfg_scripts_dir}}
    scripts_dir=$(expand_tilde "${explicit_dir:-$HOME/scripts}")
    scripts_dir=${scripts_dir%/}
    ssh_config=$(expand_tilde "${cfg_ssh_config:-$HOME/.ssh/config}")
    read -r -a hide_patterns <<< "$cfg_hide_hosts"

    hosts_file=$(expand_tilde "${cfg_hosts_file:-$HOME/.ssh/config.d/script-selector.conf}")
    keys_dir=$(expand_tilde "${cfg_keys_dir:-$HOME/.ssh/keys}")
    keys_dir=${keys_dir%/}
    if [[ -n $cmd ]]; then
        "cmd_$cmd" "$@"
        exit 0
    fi
    (( $# <= 1 )) || die "too many arguments (see -h)"
    filter=${1:-}

    if [[ -d $scripts_dir ]]; then
        collect_scripts "$scripts_dir"
    elif [[ -n $explicit_dir ]]; then
        die "scripts directory not found: $scripts_dir"
    fi
    [[ $ssh_config == none ]] || collect_ssh_hosts "$ssh_config"

    (( ${#labels[@]} > 0 )) || die "nothing to show: no scripts in '$scripts_dir' and no SSH hosts"

    # Exact match on full label or last component runs directly.
    local i matches=()
    if [[ -n $filter ]]; then
        for i in "${!labels[@]}"; do
            [[ ${labels[i]} == "$filter" || ${labels[i]##*/} == "$filter" ]] && matches+=("$i")
        done
        if (( ${#matches[@]} == 1 )) && (( ! list_only )); then
            run_entry "${matches[0]}"
        fi
    fi

    view=()
    for i in "${!labels[@]}"; do
        [[ -z $filter || ${labels[i],,} == *"${filter,,}"* ]] && view+=("$i")
    done
    (( ${#view[@]} > 0 )) || die "no entries match '$filter'"

    if (( list_only )); then
        for i in "${view[@]}"; do printf '%s\n' "${labels[i]}"; done
        exit 0
    fi

    picked=""
    if (( ! no_fzf )) && [[ ${SCRIPT_SELECTOR_NO_FZF:-} != 1 && ${cfg_use_fzf:-auto} != never ]] \
        && command -v fzf >/dev/null && [[ -t 0 && -t 1 ]]; then
        pick_fzf
    else
        pick_numbered
    fi
    run_entry "$picked"
}

scripts_dir="" ssh_config="" hosts_file="" keys_dir="" view=() picked="" stage="" gpg_pass=()
main "$@"
