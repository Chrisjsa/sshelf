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
readonly VERSION="2.1.0"

usage() {
    cat <<EOF
Usage: $PROG [options] [FILTER]
       $PROG import [-o FILE] [-k KEYS_DIR] [DIR]   (see '$PROG import -h')

Pick a script or SSH host and run it.

  FILTER          Exact name runs it directly (e.g. "prod/web" or "web");
                  anything else filters the menu (case-insensitive substring).

Options:
  -d DIR          Scripts directory (overrides env and config file).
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
cfg_scripts_dir="" cfg_ssh_config="" cfg_use_fzf=""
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
declare -A ssh_seen_hosts=() ssh_seen_files=()

collect_ssh_hosts() { parse_ssh_file "$1" 0; }

parse_ssh_file() {
    local file=$1 depth=$2 line keyword rest name pattern inc
    local -a words found
    (( depth <= 16 )) || { warn "$file: Include nested too deeply"; return 0; }
    [[ -r $file && -z ${ssh_seen_files[$file]:-} ]] || return 0
    ssh_seen_files[$file]=1
    while IFS= read -r line || [[ -n $line ]]; do
        line=$(trim "$line")
        [[ -z $line || $line == \#* ]] && continue
        keyword=${line%%[[:space:]=]*}
        rest=$(trim "${line:${#keyword}}")
        rest=$(trim "${rest#=}")
        read -r -a words <<< "$rest"
        case ${keyword,,} in
            host)
                for name in "${words[@]}"; do
                    [[ $name == \#* ]] && break
                    [[ $name == *[\*\?\!]* || -n ${ssh_seen_hosts[$name]:-} ]] && continue
                    ssh_seen_hosts[$name]=1
                    add_entry "ssh/$name" ssh "$name"
                done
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

run_entry() {
    local i=$1
    case ${kinds[i]} in
        script)
            cd -- "$scripts_dir"
            exec bash -- "${targets[i]}"
            ;;
        ssh)
            exec ssh -- "${targets[i]}"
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
                printf '    # Used sshpass: the password was NOT copied. ssh will ask for it;\n'
                printf '    # better, install a key on the server (ssh-copy-id).\n'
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

main() {
    local opt_dir="" list_only=0 no_fzf=0 opt filter="" cmd=""
    if [[ ${1:-} == import ]]; then
        cmd=import
        shift
    fi
    while [[ -z $cmd ]] && getopts ":d:lnhV" opt; do
        case $opt in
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

    if [[ $cmd == import ]]; then
        cmd_import "$@"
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

scripts_dir="" ssh_config="" view=() picked=""
main "$@"
