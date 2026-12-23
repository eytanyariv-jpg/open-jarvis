#!/bin/bash
# Open a finished disk image the way its user would, and run the app from it.
set -euo pipefail
image=${1:?Usage: scripts/test-dmg.sh <disk image>}
(cd "$(dirname "$image")" && shasum -c "$(basename "$image").sha256")
tmp=$(mktemp -d)
clean_up() {
    hdiutil detach "$tmp/volume" -force >/dev/null 2>&1 || true
    rm -rf -- "$tmp/out"
    rmdir "$tmp/volume" "$tmp" 2>/dev/null || true
}
trap clean_up EXIT
mkdir "$tmp/volume" "$tmp/out"
hdiutil attach "$image" -quiet -readonly -nobrowse -mountpoint "$tmp/volume"
app="$tmp/volume/Jarvis.app"
test "$(readlink "$tmp/volume/Applications")" = /Applications
codesign --verify --all-architectures --deep --strict "$app"
lipo "$app/Contents/MacOS/Jarvis" -verify_arch arm64 x86_64
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$app/Contents/Info.plist")
test "$(basename "$image")" = "Jarvis-$version.dmg"
# Draws sample content and exits. Needs no account or permission.
"$app/Contents/MacOS/Jarvis" --board-preview "$tmp/out/board.png" flow
test -s "$tmp/out/board.png"
echo "Disk image for $version opens, verifies and runs"
