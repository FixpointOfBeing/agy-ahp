#!/usr/bin/env bash
set -euo pipefail

# Build `agy-ahp` in native release mode and install it to ~/.local/bin/agy-ahp
# (override target directory with INSTALL_DIR=/custom/bin ./install.sh).

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="${INSTALL_DIR:-$HOME/.local/bin}"
BIN_NAME="agy-ahp"

if command -v moon >/dev/null 2>&1; then
  MOON_BIN="$(command -v moon)"
elif [[ -x "$HOME/.moon/bin/moon" ]]; then
  MOON_BIN="$HOME/.moon/bin/moon"
else
  echo "error: 'moon' toolchain not found on PATH or ~/.moon/bin/moon" >&2
  echo "       install MoonBit from https://www.moonbitlang.com/download/" >&2
  exit 1
fi

echo "==> Building agy-ahp (native release)..."
(cd "$REPO_DIR" && "$MOON_BIN" build --release cmd/main)

ARTIFACT="$REPO_DIR/_build/native/release/build/cmd/main/main.exe"
if [[ ! -f "$ARTIFACT" ]]; then
  echo "error: expected release binary not found at $ARTIFACT" >&2
  exit 1
fi

# `install` unlinks before writing, safely replacing an already-running binary without ETXTBSY.
mkdir -p "$INSTALL_DIR"
install -m 755 "$ARTIFACT" "$INSTALL_DIR/$BIN_NAME"

echo "==> Installed: $INSTALL_DIR/$BIN_NAME"
if [[ ":$PATH:" != *":$INSTALL_DIR:"* ]]; then
  echo "note: $INSTALL_DIR is not in your PATH. Add this to your shell profile:"
  echo "      export PATH=\"$INSTALL_DIR:\$PATH\""
fi
