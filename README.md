# Script Selector

[![CI](https://github.com/Chrisjsa/Script_Selector/actions/workflows/ci.yml/badge.svg)](https://github.com/Chrisjsa/Script_Selector/actions/workflows/ci.yml)

A small Bash launcher that puts your shell scripts and your SSH hosts in one menu.
Pick an entry and it runs the script or opens the SSH session.

- Lists every `*.sh` under a scripts folder. Subfolders work as groups (`prod/web`, `qa/api`).
- Adds every concrete `Host` from `~/.ssh/config` (and its `Include` files) under the `ssh/` group.
- Converts one-line access scripts into `~/.ssh/config` entries with `menu.sh import`.
- Uses [fzf](https://github.com/junegunn/fzf) when it is installed, a numbered menu otherwise.
- Reads its settings from a flag, an environment variable or a config file. You never edit the script.
- Passes `shellcheck` and has a [bats](https://github.com/bats-core/bats-core) test suite.

Requires Bash 4+ and GNU coreutils/findutils (any modern Linux).

## Install

```bash
git clone https://github.com/Chrisjsa/Script_Selector.git
install -m 755 Script_Selector/menu.sh ~/.local/bin/menu.sh
```

Any directory on your `PATH` works in place of `~/.local/bin`.

## Configure

The scripts folder is chosen in this order, first match wins:

1. `-d DIR` on the command line
2. `$SCRIPT_SELECTOR_DIR`
3. `SCRIPTS_DIR` in the config file
4. `~/scripts`

The config file lives at `~/.config/script-selector/config` (or `$SCRIPT_SELECTOR_CONFIG`).
It is read as plain `KEY=value` lines and is never executed:

```ini
SCRIPTS_DIR=~/scripts       # folder with your *.sh scripts
SSH_CONFIG=~/.ssh/config    # "none" hides SSH hosts
USE_FZF=auto                # auto | never
```

Host patterns such as `Host *` or `Host db-??` are skipped. `Include` directives are followed the same way OpenSSH does.

## Usage

```text
menu.sh [-d DIR] [-l] [-n] [FILTER]
menu.sh import [-o FILE] [-k KEYS_DIR] [DIR]

  FILTER   an exact name runs it directly; anything else filters the menu
  -l       list entries and exit
  -n       numbered menu even if fzf is installed
```

## Example

```text
~/scripts/
├── backup.sh
├── prod/
│   ├── web.sh
│   └── db-tunnel.sh
└── qa/
    └── api.sh
```

```text
# ~/.ssh/config
Host bastion
    HostName bastion.example.test
Host lab-01
    HostName 192.0.2.10
```

```console
$ menu.sh -n
1) backup
2) prod/db-tunnel
3) prod/web
4) qa/api
5) ssh/bastion
6) ssh/lab-01
Select [1-6] or q to quit: 5

$ menu.sh prod          # only the prod group
$ menu.sh lab-01        # exact name: runs `ssh lab-01` straight away
```

Scripts run with `bash`, from the scripts folder as the working directory.

## Import access scripts into `~/.ssh/config`

If you keep one script per host (`ssh -i key.pem user@host -p 2222`), `import` turns them
into `Host` entries. ssh, scp, rsync and your editor can all use those, and the menu lists them.

```console
$ menu.sh import ~/access                       # preview only, changes nothing
$ menu.sh import -o ~/.ssh/config.d/access.conf ~/access
Imported 4 host(s), 1 skipped.
  skipped  tunnel.sh: unsupported option -L
Written to ~/.ssh/config.d/access.conf (mode 600).
To use it, add this line at the TOP of ~/.ssh/config, before any Host:
  Include config.d/access.conf
```

```text
Host app-01
    HostName 192.0.2.11
    User deploy

Host app-02
    HostName 192.0.2.12
    User deploy
    Port 2222

# Shared key: 2 hosts use ~/.ssh/keys/team-a.pem
Host app-01 app-02
    IdentityFile ~/.ssh/keys/team-a.pem
    IdentitiesOnly yes
```

- Hosts that share a key get one common block, so a key rotation is a one-line change.
- Passwords used with `sshpass` are **never copied**. The host is marked so you can move it to a key (`ssh-copy-id`).
- `-k ~/.ssh/keys` points `IdentityFile` at a new keys folder, once you have moved the keys there.
- Scripts that do more than connect (tunnels, remote commands, variables) are skipped and listed, never guessed.
- An existing output file is never overwritten.

## Development

```bash
shellcheck menu.sh
bats tests/
```

CI runs both on every push.
