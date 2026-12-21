#!/usr/bin/env bash
#
# Installs the Rust toolchain that Zephyr's Rust support (zephyr-lang-rust)
# builds with, for Rust apps such as apps/template_buttons_rust.
#
# Aimed at the veethree-workspace container. Rustup lives in ~/.rustup and
# ~/.cargo, which are the container's own filesystem, so every recreate needs
# this again.
#
# - minimal profile: rustc, cargo and rust-std only. No docs, no clippy.
# - --no-modify-path: ~/.cargo/bin is put on PATH by zsh/path-linux-gnu instead
#   of rustup editing shell rc files that are dotfiles symlinks.
# - thumbv7em-none-eabihf: the Cortex-M7 target vt_rt1160 builds for.
# - i686-unknown-linux-gnu: 32-bit native target. veethree_sim is 32-bit, which
#   zephyr-lang-rust does not support today, so this is only there for trying it.
# - rust-analyzer, rust-src: the language server rustaceanvim (astrocommunity
#   pack.rust) runs, and the std sources it needs to navigate into core/alloc.
#
# - zephyr-lang-rust itself: the module is not in the sdkz west.yml, so for
#   every west workspace found under ~ it is appended to the bottom of that
#   workspace's manifest (its projects list), at modules/lang/rust and the
#   revision that workspace's Zephyr pins in zephyr/submanifests/optional.yaml,
#   then fetched with `west update zephyr-lang-rust`. West then reports it as a
#   module like any other, so where an app sits does not matter. This leaves the
#   manifest repo with a local modification. A workspace created after this runs
#   needs the install run again.
#
# Idempotent: rustup is only fetched when missing, adding an installed target
# or component is a no-op, and a manifest that already names zephyr-lang-rust
# is left as it is.

set -euo pipefail

RUSTUP="$HOME/.cargo/bin/rustup"

if [ ! -x "$RUSTUP" ]; then
    if ! command -v curl >/dev/null 2>&1; then
        echo "curl is not installed - cannot fetch rustup" >&2
        exit 1
    fi
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs |
        sh -s -- -y --profile minimal --no-modify-path
fi

"$RUSTUP" target add thumbv7em-none-eabihf i686-unknown-linux-gnu
"$RUSTUP" component add rust-analyzer rust-src

# Fallback for when optional.yaml cannot be read: the pin in Zephyr 4.5.
RUST_MODULE_URL="https://github.com/zephyrproject-rtos/zephyr-lang-rust"
RUST_MODULE_REV_DEFAULT="dd73abc242e995784da62352fe8c70d9a6c7ac2e"

# The revision of zephyr-lang-rust pinned by the Zephyr in topdir $1.
pinned_rev() {
    local optional="$1/zephyr/submanifests/optional.yaml" rev=""
    if [ -f "$optional" ]; then
        rev=$(awk '/name:[[:space:]]*zephyr-lang-rust[[:space:]]*$/ { found = 1; next }
                   found && /revision:/ { print $2; exit }
                   found && /name:/ { exit }' "$optional")
    fi
    echo "${rev:-$RUST_MODULE_REV_DEFAULT}"
}

# Adds zephyr-lang-rust to the manifest of the workspace at topdir $1, and
# fetches it. Appending assumes projects is the manifest's last section, as it
# is in sdkz-manifest; `west manifest --validate` checks that, and a manifest
# it rejects is put back as it was. No clone-depth: a shallow fetch only
# reaches a pinned SHA when it is a branch tip, and the repo is small.
add_rust_module() {
    local topdir="$1" manifest rev backup
    manifest="$topdir/$(cd "$topdir" && west config manifest.path)/$(cd "$topdir" && west config manifest.file || echo west.yml)"

    if [ ! -f "$manifest" ]; then
        echo "$topdir: no manifest at $manifest - skipping" >&2
        return
    fi

    if ! grep -q 'name:[[:space:]]*zephyr-lang-rust[[:space:]]*$' "$manifest"; then
        rev=$(pinned_rev "$topdir")
        backup=$(mktemp)
        cp "$manifest" "$backup"
        cat >>"$manifest" <<EOM
#   Rust - added by ~/.dotfiles install-scripts/install-rust-zephyr.sh
################################################################################
    - name: zephyr-lang-rust
      url: $RUST_MODULE_URL
      revision: $rev
      path: modules/lang/rust
################################################################################
EOM
        if ! (cd "$topdir" && west manifest --validate >/dev/null); then
            echo "$manifest: zephyr-lang-rust did not validate - left unchanged" >&2
            cp "$backup" "$manifest"
            rm -f "$backup"
            return
        fi
        rm -f "$backup"
        echo "zephyr-lang-rust $rev added to $manifest"
    fi

    (cd "$topdir" && west update zephyr-lang-rust)
}

if ! command -v west >/dev/null 2>&1; then
    echo "west is not on PATH - not adding zephyr-lang-rust to any workspace" >&2
    exit 0
fi

# West topdirs: wherever a .west/config sits, a few levels under ~.
find "$HOME" -maxdepth 4 -path "$HOME/.*" -prune -o \
    -path '*/.west/config' -print 2>/dev/null |
    while read -r cfg; do
        add_rust_module "$(dirname "$(dirname "$cfg")")"
    done
