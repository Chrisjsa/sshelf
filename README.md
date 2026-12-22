# sshelf

[![CI](https://github.com/Chrisjsa/sshelf/actions/workflows/ci.yml/badge.svg)](https://github.com/Chrisjsa/sshelf/actions/workflows/ci.yml)

Your SSH accesses on one shelf: a small Bash launcher that puts your shell scripts and your SSH
hosts in one menu. Pick an entry and it runs the script or opens the SSH session.

![sshelf demo: the type menu, a script asking for arguments, Tab completion, and three hosts in tmux with SYNC ON](docs/demo.svg)

- Lists every `*.sh` under a scripts folder (`prod/web`, `qa/api`), and every concrete `Host` from
  `~/.ssh/config` and its `Include` files (`ssh/lab-01`).
- Asks for the type first (accesses, then one type per folder), so long lists stay short. Accesses run
  at once; other scripts ask before running.
- Adds new SSH accesses step by step with `sshelf new`: existing key, new `.pem`, or a password kept in the desktop keyring.
- Recovers a stored password with `sshelf pass` (copied to the clipboard, cleared after 30 s).
- Converts one-line access scripts into `~/.ssh/config` entries with `sshelf import`.
- Checks your setup with `sshelf doctor`: permissions, keys without passphrase, passwords left in scripts.
- Gives IPs friendly names in `/etc/hosts` with `sshelf etc-hosts`, for Postman, the browser and ssh alike.
- Hands an access to someone else with `sshelf share`: an encrypted bundle for key logins, the command plus password for keyring logins.
- Moves all your accesses to a new computer in one encrypted file with `sshelf backup` / `restore`.
- Opens several accesses at once in tmux with `sshelf -m`: panes or tabs, and typing into all of them.
- Completes with Tab: entry names, hosts, types, subcommands and options.
- Uses [fzf](https://github.com/junegunn/fzf) when it is installed, a numbered menu otherwise.
- Reads its settings from a flag, an environment variable or a config file. You never edit the script.
- Runs on Linux and macOS, and passes `shellcheck` and a [bats](https://github.com/bats-core/bats-core)
  test suite on both in CI.

### Requirements

**Linux:** Bash 4+ (any modern distribution). Password logins also need `sshpass`, `secret-tool` and
a clipboard tool:

```bash
sudo apt install sshpass libsecret-tools wl-clipboard 7zip tmux   # xclip instead of wl-clipboard on X11
```

**macOS:** macOS ships Bash 3.2, so install a current one with [Homebrew](https://brew.sh). Passwords
go to the Keychain, and the clipboard is `pbcopy`. Both come with macOS.

```bash
brew install bash sevenzip tmux
brew install hudochenkov/sshpass/sshpass   # optional, for password logins; a third-party tap
```

`install.sh` writes its block to `~/.zshrc` when zsh is your shell, the macOS default, and Tab
completion works there too.

## Install

```bash
git clone https://github.com/Chrisjsa/sshelf.git
cd sshelf
./install.sh --dry-run   # optional: see what it would do
./install.sh             # macOS: bash ./install.sh, if bash 4+ is not first in PATH yet
```

The installer needs no sudo, and running it again is safe. It:

- checks dependencies and prints the `apt install` line for the optional ones it cannot find;
- asks for the command name (default `sshelf`) and folder (default `~/.local/bin`);
- installs a **symlink** to `sshelf`, so `git pull` updates the command;
- finds an old copy of the menu with a hardcoded folder, backs it up (`.bak-<date>`), and moves that
  folder into the config file;
- adds the folder to `PATH` in `~/.bashrc` (in a marked block) only if it is missing and you agree.

Coming from **Script Selector** (the former name)? `./install.sh` finds the old setup (config folder,
hosts file, keyring entries, `menu.sh` command links, `~/.bashrc` block) and moves it to the new names
after asking. Until then, `sshelf` keeps reading the old locations.

`./install.sh --uninstall` removes the command and the `PATH` block, and offers to restore a backed-up
old copy. Your config, ssh entries, keys and keyring passwords are left in place.

## Configure

The scripts folder is chosen in this order, first match wins:

1. `-d DIR` on the command line
2. `$SSHELF_DIR`
3. `SCRIPTS_DIR` in the config file
4. `~/scripts`

The config file lives at `~/.config/sshelf/config` (or `$SSHELF_CONFIG`).
It is read as plain `KEY=value` lines and is never executed:

```ini
SCRIPTS_DIR=~/scripts       # folder with your *.sh scripts
SSH_CONFIG=~/.ssh/config    # "none" hides SSH hosts
USE_FZF=auto                # auto | never
MENU=grouped                # grouped (type first) | flat (one list)
MULTI_LAYOUT=auto           # -m: auto (panes up to 4, then tabs) | panes | tabs
HOSTS_FILE=~/.ssh/config.d/sshelf.conf   # where "new" writes
KEYS_DIR=~/.ssh/keys        # where "new" keeps key files
HIDE_HOSTS=github.com* gitlab.com*   # hosts kept out of the menu (globs); -a shows them
```

Host patterns such as `Host *` or `Host db-??` are skipped. `Include` directives are followed the same way OpenSSH does.

## Usage

```text
sshelf [-d DIR] [-t TYPE] [-l] [-n] [-a] [FILTER] [-- ARGS...]
sshelf -m [NAME | FILTER ...]
sshelf new
sshelf pass [-p | -e | -r] HOST
sshelf import [-o FILE] [-k KEYS_DIR] [DIR]

  FILTER   an exact name runs it directly; anything else filters the menu
  -- ARGS  arguments for the script (not for SSH hosts)
  -t TYPE  open the menu (or -l) at one type
  -m       open several accesses at once in tmux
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
$ sshelf -n

  Choose a type

   1)  access   2 entries
   2)  prod     2 entries
   3)  qa       1 entry
   4)  tasks    1 entry

  Choose 1-4 (q quit): 2

  prod  ·  2 entries

   1)  db-tunnel   Tunnel to the production database
   2)  web

  Choose 1-2 (b back, q quit): 2

  Run prod/web? [y/N] y

$ sshelf -t access     # straight to the SSH hosts
$ sshelf prod          # a filter skips the type step: one list of matches
$ sshelf lab-01        # exact name: runs `ssh lab-01` straight away, no questions
```

### Types

- SSH hosts are always of type `access`.
- A script's type is its first-level folder (`prod/web.sh` is `prod`). Scripts at the top level are
  `tasks`.
- Two optional lines near the top of a script override the type and add a description for the menu:

  ```bash
  #!/usr/bin/env bash
  # type: access
  # summary: Tunnel to the production database
  ```

- Entries of type `access` run as soon as you pick them. Every other type asks `Run …? [y/N]` first,
  so a slip of the finger does not restart a service. Running one by its exact name does not ask.
- With a single type, or with a filter, the type step is skipped. `MENU=flat` turns it off for good.
- In fzf, Esc on the entry list goes back to the types.

### Arguments for scripts

Everything after `--` goes to the script, so one script can serve several cases:

```console
$ sshelf restart-service -- nginx --dry-run
$ sshelf rest -- nginx          # a filter works too: the script you pick gets "nginx"
```

A script can also declare its arguments, and the menu then asks for them:

```bash
#!/usr/bin/env bash
# summary: Restart a service on the QA server
# args: SERVICE [--dry-run]
```

```text
  restart-service takes: SERVICE [--dry-run]
  Arguments (Enter for none): nginx --dry-run

  Run restart-service nginx --dry-run? [y/N]
```

- The answer is split on spaces, with no quoting. For an argument that contains spaces, use `--` on
  the command line, where your shell handles the quotes.
- SSH hosts take no arguments. Use `ssh HOST COMMAND` to run something remotely.

### How scripts run

Scripts run from the scripts folder as the working directory, with the interpreter their first line
names:

| First line                | Runs with                                                      |
|---------------------------|----------------------------------------------------------------|
| none                      | `bash`                                                         |
| `#!/bin/sh`               | `sh`, so a POSIX script behaves the same as when you run it    |
| `#!/usr/bin/env python3`  | Python (any language works, as long as the file ends in `.sh`) |
| `#!/bin/bash -e`          | `bash -e`: the option is kept                                  |

- An executable script is run directly. Otherwise the interpreter is called on the file, so
  `chmod +x` is not needed.
- A `#!` line saved with Windows line endings still works.
- A missing interpreter gives a clear message, such as `'python3' is not installed`, instead of a
  cryptic error.

## Add an access: `sshelf new`

```console
$ sshelf new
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
  entry gets a `# sshelf: keyring` marker. The menu then logs in through `sshpass`, passing
  the password in an environment variable, so it never appears on a command line or in `ps`.
  A plain `ssh qa-shop` still works, but it asks for the password.
- If `~/.ssh/config` does not include `HOSTS_FILE` yet, it offers to add the `Include` line at the top
  and keeps a backup.

## Stored passwords: `sshelf pass`

```bash
sshelf pass qa-shop      # copy to the clipboard, cleared after 30 s
sshelf pass -p qa-shop   # print it
sshelf pass -e legacy    # store or replace it, and mark the host for the menu
sshelf pass -r qa-shop   # remove it
```

`pass -e` is also how you move an imported `sshpass` host to the keyring.

## Import access scripts into `~/.ssh/config`

If you keep one script per host (`ssh -i key.pem user@host -p 2222`), `import` turns them
into `Host` entries. ssh, scp, rsync and your editor can all use those, and the menu lists them.

```console
$ sshelf import ~/access                       # preview only, changes nothing
$ sshelf import -o ~/.ssh/config.d/access.conf ~/access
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
- Passwords used with `sshpass` are **never copied**. The host is marked, and `sshelf pass -e <host>` moves it to the keyring.
- `-k ~/.ssh/keys` points `IdentityFile` at a new keys folder, once you have moved the keys there.
- Scripts that do more than connect (tunnels, remote commands, variables) are skipped and listed, never guessed.
- An existing output file is never overwritten.

## Health check: `sshelf doctor`

```console
$ sshelf doctor ~/old-access-scripts
Permissions
  warn  ssh config ~/.ssh/config is 664; should be 600 (chmod 600 ~/.ssh/config)
Keys
  warn  ~/.ssh/keys/team-a.pem has no passphrase (ssh-keygen -p -f ~/.ssh/keys/team-a.pem)
  info  ~/.ssh/keys/team-a.pem opens 6 hosts: app-01 app-02 ...
Secrets in scripts
  warn  ~/old-access-scripts/legacy.sh has a password written in it (sshpass -p); move it to the keyring
Summary: 0 problem(s), 3 warning(s).
```

It changes nothing and never prints a secret, only file and host names. It checks:

- the tools sshelf can use;
- permissions of `~/.ssh`, the ssh config files, the keys folder and each key;
- keys that are missing, have no passphrase, are unused, or open several hosts;
- hosts marked for the keyring without a password, and stored passwords for hosts that no longer exist;
- that `~/.ssh/config` includes the file `sshelf new` writes to;
- the scripts directory, plus any folder you name, for `sshpass -p` passwords, pasted private keys
  and loose key files;
- names in the `sshelf` block of `/etc/hosts` that no access uses;
- leftovers from the old name.

`--fix` offers to fix the permission problems it found, and nothing else. The exit status is 0 when
all is good, 1 with warnings and 2 with problems, so it can run from a script or cron job.

## Several at once: `sshelf -m`

`-m` opens accesses in [tmux](https://github.com/tmux/tmux), a terminal multiplexer. tmux runs inside
any terminal and draws its own panes and tabs with text, so no graphical app is needed, and the
sessions survive closing the terminal.

```console
$ sshelf -m                         # pick several in the menu
  Choose 1-5 (one or more, e.g. "1 3" or "2-4"; q quit): 3-5
$ sshelf -m web-01 db-01            # by name
$ sshelf -m qa                      # every access matching "qa" (asks first)
```

```text
┌─ web-01 ──────────────────────┬─ web-02 ─────────────────────┐
│ deploy@web-01:~$ uptime       │ deploy@web-02:~$ uptime      │
├─ db-01 ───────────────────────┴──────────────────────────────┤
│ admin@db-01:~$                                               │
└──────────────────────────────────────────────────────────────┘
```

- **Layout:** up to 4 accesses share one window as panes, and more open as tabs. `MULTI_LAYOUT`
  changes that.
- **Type into every pane:** `Ctrl-b S` turns it on and off. While it is on, every pane title shows a
  red **SYNC ON**.
- **Moving around:** `Ctrl-b` + arrows moves between panes, `Ctrl-b z` zooms one, and `Ctrl-b d`
  leaves everything running. `sshelf -m` then offers to go back to it.
- **Already inside tmux:** the accesses open as a new window of your current session.
- **Each pane runs `sshelf HOST`,** so keyring passwords work as usual and never show up in tmux. When
  a connection ends, its pane stays open until you press Enter, so you can read any error.
- **Only accesses** can be opened this way, not scripts.

Install tmux with `sudo apt install tmux`, or `brew install tmux` on macOS.

## Names for IPs: `sshelf etc-hosts`

`~/.ssh/config` names only work for ssh. To call `https://qa-shop.internal/api` from Postman or the
browser too, the name has to be in `/etc/hosts`:

```console
$ sshelf etc-hosts add qa-shop.internal          # IP taken from ssh host qa-shop
Using the IP of ssh host qa-shop: 192.0.2.50

Changes to /etc/hosts:
+# BEGIN sshelf (managed by sshelf etc-hosts; edit with care)
+192.0.2.50	qa-shop.internal
+# END sshelf
Apply? [Y/n]
Writing needs administrator rights; sudo may ask for your password.
```

- Only the marked `sshelf` block is changed. Names defined elsewhere in the file are never touched.
- It shows the diff and asks first, and keeps a backup (`/etc/hosts.sshelf-bak-<date>`) of each change.
- `sudo` is used only to write the file.
- `sshelf new` offers this when the address you enter is an IP.
- Prefer `.internal` or `.test`. `.local` goes through mDNS on Ubuntu and can make lookups slow.
- **Loopback addresses** (`127.x.x.x`, `::1`) are accepted with a note. Such a name points to this
  computer, so it only reaches the service in some setups:
  - an SSH tunnel or port forward running here (`ssh -L 2225:target:22 …`, a VPN client, a proxy);
  - a service running locally, such as a container or a dev server;
  - an address that is only valid on a particular network (on site, behind a VPN). The name resolves
    everywhere, but the connection only works where that route exists.

  If the tunnel, container or network is not there, the connection is refused or times out. The
  name is not the problem.

## Share an access: `sshelf share`

```console
$ sshelf share db
Sharing db:
  ssh -p 2200 admin@db.example.test
  key ~/.ssh/keys/solo.pem
Create ~/share-db-20261218.7z? [Y/n]
Archive: ~/share-db-20261218.7z (AES-256, file names hidden)
Archive password: Copied to the clipboard; it will be cleared in 30s.
Send the archive and the password through different channels.
```

- **Key login**: the `.7z` holds the key, a `connect.sh` that sets the key to mode `600` and connects,
  and a `README.txt` with the equivalent command for Windows. The archive password is random (24
  characters) and is never passed on a command line.
- **Shared keys**: if the same key opens other hosts, `share` lists them and asks first. Whoever gets
  the key can log in to all of them.
- **Keyring login**: prints the `ssh` command and copies the password to the clipboard (`-p` prints it).
  The two are shown separately so the password does not end up in the recipient's shell history.
- `ProxyJump` is kept (`-J`), with a warning that the recipient needs access to the jump host too.

## Move to a new computer: `sshelf backup` / `restore`

```bash
# old computer
sshelf backup                      # ~/sshelf-backup-<date>.gpg, gpg asks for a passphrase

# new computer
git clone https://github.com/Chrisjsa/sshelf.git && cd sshelf && ./install.sh
sshelf restore ~/sshelf-backup-<date>.gpg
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

## Tab completion

`install.sh` adds a marked block to `~/.bashrc` that loads `completions/sshelf.bash` for the name
you chose. It asks first, and backs up `~/.bashrc` when it replaces an existing block. Then:

```console
$ sshelf la<Tab>              → sshelf lab-01
$ sshelf -t <Tab>             → access  prod  qa  tasks
$ sshelf pass <Tab>           → every SSH host, hidden ones included
$ sshelf etc-hosts add la<Tab> → lab-01.internal
$ sshelf restart -- <Tab>     → files, as arguments for the script
```

Names come from the command itself, so they follow your config file and ssh config. To load it by
hand instead:

```bash
source /path/to/sshelf/completions/sshelf.bash
complete -F _sshelf my-name     # only if the command has another name
```

## Development

```bash
shellcheck sshelf install.sh completions/sshelf.bash
bats tests/
```

The demo at the top is rendered from real runs against example hosts. To regenerate it (needs
tmux):

```bash
python3 docs/make-demo.py
```

Changes are listed in [CHANGELOG.md](CHANGELOG.md).

CI runs both on every push.
