# Changelog

All notable changes to this project. The format follows [Keep a Changelog](https://keepachangelog.com/),
and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added
- macOS support. The same script runs on Linux and macOS, and CI tests both:
  - passwords go to the Keychain through stdin, never on a command line;
  - the clipboard is `pbcopy`;
  - install hints name Homebrew packages.
- With zsh as the login shell, `install.sh` writes its block to `~/.zshrc`, and Tab completion
  works in zsh through `bashcompinit`.
- A clear message when run with Bash older than 4.

### Changed
- GNU-only commands (`realpath -m`, `stat -c`, `sed -i`, `base64 -w0`, `date -Is`, `diff --label`) are
  replaced by portable equivalents.
- `7zz` works when `7z` is missing.
- `doctor` also lists tmux.

## [3.6.0] - 2026-12-22

### Added
- `sshelf -m` opens several accesses at once in tmux, as panes (up to 4) or tabs. Pick them in the
  menu (`1 3`, `2-4`, Tab in fzf) or name them.
  - `Ctrl-b S` types into every pane; a red **SYNC ON** shows while it is on.
  - A closed connection keeps its pane open until Enter, so errors stay readable.
- `MULTI_LAYOUT=auto|panes|tabs` in the config.
- Tab offers accesses after `-m`.

### Docs
- An animated demo in the README, rendered from real runs by `docs/make-demo.py`.
- This changelog.

## [3.5.0] - 2026-12-18

### Added
- Tab completion for subcommands, entry names, types, hosts, `etc-hosts` names and options.
  `install.sh` loads it from the marked `~/.bashrc` block.

### Changed
- Scripts run with the interpreter on their `#!` line (`sh`, `python3`, `bash -e`…), and fall back to
  `bash` without one.
- Windows line endings in the `#!` line are handled.
- A missing interpreter is reported clearly.

## [3.4.0] - 2026-12-18

### Added
- `sshelf NAME -- ARGS` passes arguments to a script.
- An `# args:` header makes the menu ask for them.

## [3.3.0] - 2026-12-18

### Added
- Two-level menu: pick the type (`access`, then one per folder), then the entry.
- `# type:` and `# summary:` headers in scripts.
- `-t TYPE` and `MENU=flat`.
- Scripts that are not accesses ask before running.

### Changed
- A more readable menu: titles, spacing, aligned columns, and short names in single-type lists.

## [3.2.0] - 2026-12-18

### Added
- `sshelf doctor` checks tools, permissions, keys without a passphrase, keyring entries, the Include
  line, and passwords or keys left in scripts.
- `--fix` repairs permissions only.

## [3.1.0] - 2026-12-18

### Added
- `sshelf etc-hosts` gives IPs friendly names in a marked block of `/etc/hosts`. It shows a diff,
  keeps a backup and uses sudo only to write.

## [3.0.0] - 2026-12-18

### Changed
- Renamed from Script Selector to **sshelf**.
- `install.sh` migrates the old config, hosts file, keyring entries and `~/.bashrc` block, asking
  before each step.
- The old names are still read.

### Added
- `sshelf share` hands an access to someone else:
  - an encrypted 7z bundle for key logins;
  - the command plus a password on the clipboard for keyring logins.

## [2.2.0] - 2026-12-18

### Added
- `sshelf backup` / `restore` move all accesses to a new computer in one gpg-encrypted file.
- `HIDE_HOSTS` keeps hosts out of the menu.

## [2.1.0] - 2026-12-18

### Added
- `Include` support in the ssh config.
- `sshelf import` turns one-line access scripts into `~/.ssh/config` entries.
- `sshelf new` adds an access step by step: existing key, new `.pem`, or a password in the desktop
  keyring.
- `sshelf pass` recovers a stored password (clipboard, cleared after 30 s).
- `install.sh` installs per user, idempotently, with `--dry-run` and `--uninstall`.

## [2.0.0] - 2026-12-18

### Changed
- Rewritten: scripts and SSH hosts in one menu, with:
  - fzf or a numbered menu;
  - settings from a flag, an environment variable or a config file;
  - shellcheck and a bats test suite in CI.

## [1.0.0] - 2024-10-29

- First version: a numbered menu of the access scripts in a hardcoded folder.

[3.6.0]: https://github.com/Chrisjsa/sshelf/compare/214307e...v3.6.0
[3.5.0]: https://github.com/Chrisjsa/sshelf/commit/d97f805
[3.4.0]: https://github.com/Chrisjsa/sshelf/commit/10e97ae
[3.3.0]: https://github.com/Chrisjsa/sshelf/commit/449e906
[3.2.0]: https://github.com/Chrisjsa/sshelf/commit/656dc7c
[3.1.0]: https://github.com/Chrisjsa/sshelf/commit/2a88a09
[3.0.0]: https://github.com/Chrisjsa/sshelf/commit/6efc54a
[2.2.0]: https://github.com/Chrisjsa/sshelf/commit/e99a652
[2.1.0]: https://github.com/Chrisjsa/sshelf/commit/53f760f
[2.0.0]: https://github.com/Chrisjsa/sshelf/commit/7d3da38
[1.0.0]: https://github.com/Chrisjsa/sshelf/commit/6a5e94a
