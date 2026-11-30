#!/usr/bin/env bash
#
# Install a Swift toolchain for the Linux sandbox without sudo.
#
# This script is intentionally limited to the Linux sandbox. On macOS, use
# Xcode's toolchain instead; the real app build must be done there.
#
set -euo pipefail

SWIFT_VERSION="${SWIFT_VERSION:-6.0.3}"
INSTALL_ROOT="${SINGDECK_TOOLCHAINS:-$HOME/.local/share/singdeck-toolchains}"

if [ "$(uname -s)" != "Linux" ]; then
    echo "This script is for the Linux sandbox. On macOS, use Xcode's toolchain."
    echo "For a macOS build, run Scripts/sandbox/verify.sh with Xcode installed."
    exit 0
fi

case "$(uname -m)" in
    aarch64|arm64) ARCH="aarch64" ;;
    x86_64|amd64)  ARCH="x86_64" ;;
    *)
        echo "Unsupported architecture: $(uname -m)" >&2
        exit 2
        ;;
esac

SWIFT_DIR="$INSTALL_ROOT/$SWIFT_VERSION"
SWIFT_BIN="$SWIFT_DIR/usr/bin/swiftc"

if [ -x "$SWIFT_BIN" ]; then
    echo "Swift $SWIFT_VERSION already installed at $SWIFT_DIR"
    "$SWIFT_BIN" --version
    ln -sfn "$SWIFT_VERSION" "$INSTALL_ROOT/current"
    exit 0
fi

URL="https://download.swift.org/swift-${SWIFT_VERSION}-release/ubuntu2204-${ARCH}/swift-${SWIFT_VERSION}-RELEASE/swift-${SWIFT_VERSION}-RELEASE-ubuntu22.04-${ARCH}.tar.gz"
ARCHIVE="$INSTALL_ROOT/downloads/swift-${SWIFT_VERSION}-ubuntu22.04-${ARCH}.tar.gz"

mkdir -p "$INSTALL_ROOT/downloads"

if [ ! -f "$ARCHIVE" ]; then
    echo "Downloading $URL"
    curl -L --fail --retry 3 --retry-delay 2 -o "$ARCHIVE" "$URL"
fi

echo "Extracting to $INSTALL_ROOT"
tar -xzf "$ARCHIVE" -C "$INSTALL_ROOT"
EXTRACTED="$INSTALL_ROOT/swift-${SWIFT_VERSION}-RELEASE-ubuntu22.04-${ARCH}"

if [ ! -d "$EXTRACTED" ]; then
    echo "Unexpected archive layout: $EXTRACTED not found" >&2
    exit 3
fi

if [ -d "$SWIFT_DIR" ]; then
    rm -rf "$SWIFT_DIR"
fi
mv "$EXTRACTED" "$SWIFT_DIR"
ln -sfn "$SWIFT_VERSION" "$INSTALL_ROOT/current"

echo
echo "Installed:"
"$SWIFT_BIN" --version
echo
echo "Add to PATH:"
echo "  export PATH=\"$INSTALL_ROOT/current/usr/bin:\$PATH\""
