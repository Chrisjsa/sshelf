# Script Selector

[![CI](https://github.com/Chrisjsa/Script_Selector/actions/workflows/ci.yml/badge.svg)](https://github.com/Chrisjsa/Script_Selector/actions/workflows/ci.yml)

A small Bash launcher that puts your shell scripts and your SSH hosts in one menu.
Pick an entry and it runs the script or opens the SSH session.

- Lists every `*.sh` under a scripts folder. Subfolders work as groups (`prod/web`, `qa/api`).
- Adds every concrete `Host` from `~/.ssh/config` (and its `Include` files) under the `ssh/` group.
- Adds new SSH accesses step by step with `menu.sh new`: existing key, new `.pem`, or a password kept in the desktop keyring.
- Recovers a stored password with `menu.sh pass` (copied to the clipboard, cleared after 30 s).
- Converts one-line access scripts into `~/.ssh/config` entries with `menu.sh import`.
- Moves all your accesses to a new computer in one encrypted file with `menu.sh backup` / `restore`.
- Uses [fzf](https://github.com/junegunn/fzf) when it is installed, a numbered menu otherwise.
- Reads its settings from a flag, an environment variable or a config file. You never edit the script.
- Passes `shellcheck` and has a [bats](https://github.com/bats-core/bats-core) test suite.

Requires Bash 4+ and GNU coreutils/findutils (any modern Linux). Password logins also need
`sshpass`, `secret-tool` and a clipboard tool:

```bash
sudo apt install sshpass libsecret-tools wl-clipboard   # xclip instead of wl-clipboard on X11
```

## Install

```bash
git clone https://github.com/Chrisjsa/Script_Selector.git
cd Script_Selector
./install.sh --dry-run   # optional: see what it would do
./install.sh
```

The installer needs no sudo, and running it again is safe. It:

- checks dependencies and prints the `apt install` line for the optional ones it cannot find;
- asks for the command name (default `ssh-menu`) and folder (default `~/.local/bin`);
- installs a **symlink** to `menu.sh`, so `git pull` updates the command;
- finds an old copy of the menu with a hardcoded folder, backs it up (`.bak-<date>`), and moves that
  folder into the config file;
- adds the folder to `PATH` in `~/.bashrc` (in a marked block) only if it is missing and you agree.

`./install.sh --uninstall` removes the command and the `PATH` block, and offers to restore a backed-up
old copy. Your config, ssh entries, keys and keyring passwords are left in place.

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
HOSTS_FILE=~/.ssh/config.d/script-selector.conf   # where "new" writes
KEYS_DIR=~/.ssh/keys        # where "new" keeps key files
HIDE_HOSTS=github.com* gitlab.com*   # hosts kept out of the menu (globs); -a shows them
```

Host patterns such as `Host *` or `Host db-??` are skipped. `Include` directives are followed the same way OpenSSH does.

## Usage

```text
menu.sh [-d DIR] [-l] [-n] [FILTER]
menu.sh new
menu.sh pass [-p | -e | -r] HOST
menu.sh import [-o FILE] [-k KEYS_DIR] [DIR]

  FILTER   an exact name runs it directly; anything else filters the menu
  -l       list entries and exit
  -n       numbered menu even if fzf is installed
  -a       also show hosts hidden with HIDE_HOSTS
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

## Add an access: `menu.sh new`

```console
$ menu.sh new
Name for this access (e.g. qa-shop): qa-shop
IP or hostname: 192.0.2.50
User (empty: your local user): ops
Port [22]: 2222

How do you log in?
  1) A key I already have (2 found)
  2) A new key file (.pem) I just received
  3) A password, kept in the keyring
  4) Nothing to set: ssh asks for the password, or uses ssh-agent
Choice [1]: 3
Password: ********
```

It shows a summary and writes nothing until you confirm. Then:

- **Existing key**: lists the keys in `KEYS_DIR` and the ones your ssh config already uses, with how
  many hosts use each. If that key already has a shared block, the new host joins it.
- **New `.pem`**: checks it is a private key, moves it to `~/.ssh/keys` with mode `600` (so no copy
  stays in Downloads), and offers to add a passphrase.
- **Password**: stored in the desktop keyring (GNOME Keyring / libsecret), never in a file. The
  entry gets a `# script-selector: keyring` marker. The menu then logs in through `sshpass`, passing
  the password in an environment variable, so it never appears on a command line or in `ps`.
  A plain `ssh qa-shop` still works, but it asks for the password.
- If `~/.ssh/config` does not include `HOSTS_FILE` yet, it offers to add the `Include` line at the top
  and keeps a backup.

## Stored passwords: `menu.sh pass`

```bash
menu.sh pass qa-shop      # copy to the clipboard, cleared after 30 s
menu.sh pass -p qa-shop   # print it
menu.sh pass -e legacy    # store or replace it, and mark the host for the menu
menu.sh pass -r qa-shop   # remove it
```

`pass -e` is also how you move an imported `sshpass` host to the keyring.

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
- Passwords used with `sshpass` are **never copied**. The host is marked, and `menu.sh pass -e <host>` moves it to the keyring.
- `-k ~/.ssh/keys` points `IdentityFile` at a new keys folder, once you have moved the keys there.
- Scripts that do more than connect (tunnels, remote commands, variables) are skipped and listed, never guessed.
- An existing output file is never overwritten.

## Move to a new computer: `menu.sh backup` / `restore`

```bash
# old computer
menu.sh backup                      # ~/script-selector-backup-<date>.gpg, gpg asks for a passphrase

# new computer
git clone https://github.com/Chrisjsa/Script_Selector.git && cd Script_Selector && ./install.sh
menu.sh restore ~/script-selector-backup-<date>.gpg
```

The backup is **one file encrypted with gpg** (AES-256, strengthened passphrase hashing). It holds:

- the config file, `~/.ssh/config` and the files it includes;
- the key files those entries use, plus everything in `KEYS_DIR`;
- the keyring passwords of the hosts marked for the keyring;
- with `-s`, the scripts directory.

Safety:

- Nothing is written to disk unencrypted. Files are staged in a private folder in memory
  (`$XDG_RUNTIME_DIR`), which is deleted afterwards.
- `restore` shows a plan and asks first. It **never overwrites**: a file that differs is saved next to
  the existing one as `<file>.restored-<date>`, and an existing keyring password is kept.
- `restore` only accepts plain files under the home folder. Archives with `..` paths or links are rejected.
- Restored keys get mode `600`, and `~/.ssh` gets `700`.
- Paths are stored relative to your home folder, so a different user name on the new computer works.

Keep the backup file and its passphrase in different places (for example, the file on a USB stick
and the passphrase in your password manager). Never commit the backup to git.

## Development

```bash
shellcheck menu.sh install.sh
bats tests/
```

CI runs both on every push.
