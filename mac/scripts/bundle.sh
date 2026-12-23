#!/bin/bash
# Package and sign a Mac app without installing it.
set -euo pipefail
cd "$(dirname "$0")/.."

case "$#:$*" in
    0:) targets=("$(uname -m)") ;;
    1:--universal) targets=(arm64 x86_64) ;;
    *) echo "Usage: scripts/bundle.sh [--universal]" >&2; exit 2 ;;
esac

mkdir -p .build
stage=$(mktemp -d .build/.package.XXXXXXXX)
trap 'rm -rf -- "$stage"' EXIT
app="$stage/Jarvis.app"
binary="$app/Contents/MacOS/Jarvis"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

# SwiftPM's Xcode backend can reuse the very same Release directory
# for both architectures. Save the first slice before the next build.
slices=()
for target in "${targets[@]}"; do
    flags=(-c release --arch "$target")
    swift build "${flags[@]}"
    product=$(swift build "${flags[@]}" --show-bin-path)
    cp -X "$product/Jarvis" "$stage/$target"
    lipo "$stage/$target" -verify_arch "$target"
    slices+=("$stage/$target")
done
lipo -create "${slices[@]}" -output "$binary"
for target in "${targets[@]}"; do lipo "$binary" -verify_arch "$target"; done
[ -f scripts/AppIcon.icns ] || scripts/make-icon.sh
cp -X scripts/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cp -X scripts/Info.plist "$app/Contents/Info.plist"

name="Open Jarvis Local Signing"
# Not -v: that lists only certificates macOS trusts, which a self-signed one never is.
known=$(security find-identity -p codesigning 2>/dev/null || true)
if [[ "$known" = *"\"$name\""* ]]; then identity="$name"; else identity=-; fi
codesign --force --options runtime --entitlements scripts/Jarvis.entitlements --sign "$identity" "$app"
codesign --verify --all-architectures --deep --strict "$app"

# Keep a working build available if compilation, assembly or signing fails.
rm -rf -- .build/Jarvis.app
mv "$app" .build/Jarvis.app
echo "Verified .build/Jarvis.app ($(lipo -archs .build/Jarvis.app/Contents/MacOS/Jarvis))"
