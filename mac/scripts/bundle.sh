#!/bin/bash
# Builds .build/Jarvis.app and signs it, without installing it.
# With --universal it runs on Intel Macs too, which takes twice as long.
set -euo pipefail
cd "$(dirname "$0")/.."

name="Open Jarvis Local Signing"
app=.build/Jarvis.app

if [ "${1:-}" = --universal ]; then archs="arm64 x86_64"; else archs=$(uname -m); fi
binaries=()
for arch in $archs; do
    swift build -c release --arch "$arch"
    binaries+=("$(swift build -c release --arch "$arch" --show-bin-path)/Jarvis")
done

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
lipo -create "${binaries[@]}" -output "$app/Contents/MacOS/Jarvis"
[ -f scripts/AppIcon.icns ] || scripts/make-icon.sh
cp scripts/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cp scripts/Info.plist "$app/Contents/Info.plist"

if security find-identity -p codesigning | grep -q "$name"; then identity="$name"; else identity=-; fi
codesign --force --options runtime --entitlements scripts/Jarvis.entitlements --sign "$identity" "$app"
