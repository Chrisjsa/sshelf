# Shared by every test file ("load helpers"): portable stand-ins for GNU-only
# commands, so the suite runs on Linux and macOS alike.

# The fakes the tests install, on macOS too: never the real Keychain or pbcopy.
export SSHELF_KEYRING=secret-tool
export SSHELF_CLIPBOARD=wl-copy
unset SSHELF_KEYCHAIN

# Folder of the bash running the tests (Homebrew's on macOS, never /bin/bash 3.2).
BASH_DIR=$(dirname "$(command -v bash)")

# mode PATH: permission bits in octal.
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

# rpath PATH: absolute path with symlinks resolved (realpath without GNU).
rpath() {
    local p=$1 target n=0
    while [[ -L $p ]] && (( n++ < 40 )); do
        target=$(readlink "$p")
        if [[ $target == /* ]]; then p=$target; else p=$(dirname "$p")/$target; fi
    done
    if [[ -d $p ]]; then (cd -P "$p" && pwd -P); return; fi
    printf '%s/%s\n' "$(cd -P "$(dirname "$p")" && pwd -P)" "${p##*/}"
}

# tree_modes DIR: "mode path" for everything under DIR, sorted.
tree_modes() {
    find "$1" | LC_ALL=C sort | while IFS= read -r p; do printf '%s %s\n' "$(mode "$p")" "$p"; done
}

b64() { base64 | tr -d '\n'; }

has_7z() { command -v 7z >/dev/null || command -v 7zz >/dev/null; }
sevenzip() { if command -v 7z >/dev/null; then 7z "$@"; else 7zz "$@"; fi; }

# tar_rename FROM TO: tar option renaming member FROM to TO (GNU or BSD tar).
tar_rename() {
    if tar --version 2>/dev/null | grep -q 'GNU tar'; then
        printf -- "--transform=s,^%s\$,%s," "$1" "$2"
    else
        printf -- "-s,^%s\$,%s," "$1" "$2"
    fi
}
