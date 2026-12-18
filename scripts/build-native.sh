#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SDK_PATH="$(xcrun --show-sdk-path)"
OUT_DIR="$ROOT_DIR/resources"
HELPER_BIN="$OUT_DIR/lockscreen-helper"

mkdir -p "$OUT_DIR"

TMP_BUILD="$(mktemp -d)"
trap 'rm -rf "$TMP_BUILD"' EXIT

build_helper_arch() {
    local arch="$1"
    local target="${arch}-apple-macos13.0"
    local bin_out="$TMP_BUILD/lockscreen-helper_${arch}"

    swiftc \
        -O \
        -sdk "$SDK_PATH" \
        -target "$target" \
        -framework Foundation \
        -framework AVFoundation \
        -framework AppKit \
        "$ROOT_DIR/native/LockScreenHelper/main.swift" \
        -o "$bin_out"
}

HOST_ARCH="$(uname -m)"

echo "[build-native] Building lockscreen-helper (universal arm64 + x86_64)..."
if build_helper_arch arm64 && build_helper_arch x86_64; then
    lipo -create "$TMP_BUILD/lockscreen-helper_arm64" "$TMP_BUILD/lockscreen-helper_x86_64" \
        -output "$HELPER_BIN"
else
    echo "[build-native] Universal build unavailable, falling back to host arch ($HOST_ARCH)..."
    build_helper_arch "$HOST_ARCH"
    cp "$TMP_BUILD/lockscreen-helper_${HOST_ARCH}" "$HELPER_BIN"
fi

chmod +x "$HELPER_BIN"
codesign --force --sign - "$HELPER_BIN"

echo "[build-native] Done:"
file "$HELPER_BIN"
