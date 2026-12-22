# Bash completion for sshelf; zsh loads it too, through bashcompinit.
#
# Loaded from ~/.bashrc (or ~/.zshrc) by install.sh. To load it by hand:
#   source /path/to/sshelf/completions/sshelf.bash
#   complete -F _sshelf my-command-name    # only if you installed it under another name
# In zsh, run this first:
#   autoload -Uz compinit && compinit; autoload -U +X bashcompinit && bashcompinit
#
# Entry, host and type names come from the command itself ("__complete"),
# so they follow your config file and ssh config.

_sshelf_words() {   # _sshelf_words PROG WHAT -> one word per line
    "$1" __complete "$2" 2>/dev/null
}

# COMPREPLY from the output of a compgen call, one word per line
# (no mapfile: zsh has none).
_sshelf_set() {
    local word
    COMPREPLY=()
    while IFS= read -r word; do [[ -n $word ]] && COMPREPLY+=("$word"); done
}

_sshelf_reply() {   # _sshelf_reply CUR WORD... -> COMPREPLY
    local cur=$1
    shift
    _sshelf_set < <(compgen -W "$*" -- "$cur")
}

_sshelf_files() {   # _sshelf_files CUR [-d]
    type compopt >/dev/null 2>&1 && compopt -o filenames 2>/dev/null
    if [[ ${2:-} == -d ]]; then
        _sshelf_set < <(compgen -d -- "$1")
    else
        _sshelf_set < <(compgen -f -- "$1")
    fi
}

_sshelf() {
    # zsh (bashcompinit) counts arrays from 1; this function counts from 0 like bash.
    [[ -n ${ZSH_VERSION:-} ]] && setopt localoptions ksharrays
    local prog=${COMP_WORDS[0]} cur=${COMP_WORDS[COMP_CWORD]} prev=${COMP_WORDS[COMP_CWORD-1]}
    local sub="" i nonopt=0 multi=0
    COMPREPLY=()
    prog=${prog/#\~/$HOME}

    local subcommands="new pass import share etc-hosts doctor backup restore"
    for (( i = 1; i < COMP_CWORD; i++ )); do
        if [[ ${COMP_WORDS[i]} == -- ]]; then
            _sshelf_files "$cur"          # arguments for the script: plain files
            return
        fi
    done
    if (( COMP_CWORD > 1 )) && [[ " $subcommands " == *" ${COMP_WORDS[1]:-} "* ]]; then sub=${COMP_WORDS[1]}; fi

    case $sub in
        "")
            case $prev in
                -d) _sshelf_files "$cur" -d; return ;;
                -t) _sshelf_reply "$cur" "$(_sshelf_words "$prog" types)"; return ;;
            esac
            if [[ $cur == -* ]]; then
                _sshelf_reply "$cur" -d -t -a -l -m -n -h -V --
                return
            fi
            for (( i = 1; i < COMP_CWORD; i++ )); do
                case ${COMP_WORDS[i]} in
                    -d|-t) (( i++ )) ;;
                    -m) multi=1 ;;
                    -*) ;;
                    *) nonopt=1 ;;
                esac
            done
            if (( multi )); then
                _sshelf_reply "$cur" "$(_sshelf_words "$prog" accesses)"   # -m takes several names
            elif (( nonopt )); then
                _sshelf_reply "$cur" --          # a name was given: only "--" ARGS can follow
            elif (( COMP_CWORD == 1 )); then
                _sshelf_reply "$cur" "$subcommands $(_sshelf_words "$prog" entries)"
            else
                _sshelf_reply "$cur" "$(_sshelf_words "$prog" entries)"
            fi
            ;;
        pass)
            if [[ $cur == -* ]]; then _sshelf_reply "$cur" -p -e -r -h
            else _sshelf_reply "$cur" "$(_sshelf_words "$prog" hosts)"; fi
            ;;
        share)
            case $prev in -o) _sshelf_files "$cur"; return ;; esac
            if [[ $cur == -* ]]; then _sshelf_reply "$cur" -o -p -h
            else _sshelf_reply "$cur" "$(_sshelf_words "$prog" hosts)"; fi
            ;;
        import)
            case $prev in
                -o) _sshelf_files "$cur"; return ;;
                -k) _sshelf_files "$cur" -d; return ;;
            esac
            if [[ $cur == -* ]]; then _sshelf_reply "$cur" -o -k -h
            else _sshelf_files "$cur" -d; fi
            ;;
        etc-hosts)
            if (( COMP_CWORD == 2 )); then
                _sshelf_reply "$cur" list add remove -h
            elif (( COMP_CWORD == 3 )) && [[ $prev == remove ]]; then
                _sshelf_reply "$cur" "$(_sshelf_words "$prog" etc-names)"
            elif (( COMP_CWORD == 3 )) && [[ $prev == add ]]; then
                local h names=""
                for h in $(_sshelf_words "$prog" hosts); do names+=" $h.internal"; done
                _sshelf_reply "$cur" "$names"
            fi
            ;;
        doctor)
            if [[ $cur == -* ]]; then _sshelf_reply "$cur" --fix -h
            else _sshelf_files "$cur" -d; fi
            ;;
        backup)
            case $prev in -o|--passphrase-file) _sshelf_files "$cur"; return ;; esac
            if [[ $cur == -* ]]; then _sshelf_reply "$cur" -o -s --passphrase-file -h
            else COMPREPLY=(); fi
            ;;
        restore)
            case $prev in --passphrase-file) _sshelf_files "$cur"; return ;; esac
            if [[ $cur == -* ]]; then _sshelf_reply "$cur" --passphrase-file -h
            else _sshelf_files "$cur"; fi
            ;;
        new)
            [[ $cur == -* ]] && _sshelf_reply "$cur" -h
            ;;
    esac
}

complete -F _sshelf sshelf
