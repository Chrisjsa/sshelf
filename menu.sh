#!/usr/bin/env bash
#
# menu.sh - pick and run a script or an SSH host from one menu.
#
# Entries come from two sources:
#   * *.sh files under the scripts directory (subfolders become groups)
#   * concrete Host entries of the SSH config (shown under the "ssh" group)
#
# Uses fzf when it is installed and the terminal is interactive,
# a numbered menu otherwise. Requires bash >= 4.

set -euo pipefail

readonly PROG=${0##*/}
readonly VERSION="2.0.0"

usage() {
    cat <<EOF
Usage: $PROG [options] [FILTER]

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

# Concrete host aliases only: patterns (*, ?, !) are skipped and Include is not followed.
collect_ssh_hosts() {
    local file=$1 line name
    local -A seen=()
    local -a words
    [[ -r $file ]] || return 0
    while IFS= read -r line || [[ -n $line ]]; do
        line=$(trim "$line")
        [[ ${line,,} == host[[:space:]]* ]] || continue
        read -r -a words <<< "${line#*[[:space:]]}"
        for name in "${words[@]}"; do
            [[ $name == \#* ]] && break
            [[ $name == *[\*\?\!]* || -n ${seen[$name]:-} ]] && continue
            seen[$name]=1
            add_entry "ssh/$name" ssh "$name"
        done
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

main() {
    local opt_dir="" list_only=0 no_fzf=0 opt filter=""
    while getopts ":d:lnhV" opt; do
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
    shift $((OPTIND - 1))
    (( $# <= 1 )) || die "too many arguments (see -h)"
    filter=${1:-}

    read_config "${SCRIPT_SELECTOR_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/script-selector/config}"

    local explicit_dir=${opt_dir:-${SCRIPT_SELECTOR_DIR:-$cfg_scripts_dir}}
    scripts_dir=$(expand_tilde "${explicit_dir:-$HOME/scripts}")
    scripts_dir=${scripts_dir%/}
    local ssh_config
    ssh_config=$(expand_tilde "${cfg_ssh_config:-$HOME/.ssh/config}")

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

scripts_dir="" view=() picked=""
main "$@"
