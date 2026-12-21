#!/bin/bash
# Use signed fixtures in a temporary folder. Never launch Jarvis or touch /Applications.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
swiftc scripts/install.swift -o "$tmp/install"
fixture() {
    local contents="$tmp/$1/Jarvis.app/Contents"
    mkdir -p "$contents/MacOS" "$contents/Resources"
    cp /usr/bin/true "$contents/MacOS/Jarvis"
    cp scripts/Info.plist "$contents/"
    plutil -replace CFBundleIdentifier -string "$2" "$contents/Info.plist"
    printf %s "$1" > "$contents/Resources/version"
    codesign --force --sign - "$tmp/$1/Jarvis.app" 2>/dev/null
}
refuse() {
    if "$tmp/install" "$@" >"$tmp/out" 2>&1; then
        echo "Unexpected success: $*" >&2
        exit 1
    fi
}
fixture first local.jarvis.mac
fixture next local.jarvis.mac
fixture other org.example.other
mkdir "$tmp/Apps"
cd "$tmp"
./install --check Apps
./install first/Jarvis.app Apps
./install next/Jarvis.app Apps
test "$(cat Apps/Jarvis.app/Contents/Resources/version)" = next
saved=(Apps/.open-jarvis-*/Jarvis.app)
test "$(cat "$saved/Contents/Resources/version")" = first
./install "$saved" Apps
test "$(cat Apps/Jarvis.app/Contents/Resources/version)" = first

refuse --check missing
test ! -e missing
refuse --check other
refuse first/Jarvis.app other
refuse other/Jarvis.app Apps
refuse Apps/Jarvis.app Apps
mkdir linked
ln -s "$tmp/Apps/Jarvis.app" linked/Jarvis.app
refuse first/Jarvis.app linked
test -L linked/Jarvis.app
echo broken >> next/Jarvis.app/Contents/Resources/version
refuse next/Jarvis.app Apps
refuse first/Jarvis.app next
cmp first/Jarvis.app/Contents/Resources/version Apps/Jarvis.app/Contents/Resources/version
test "$(cat other/Jarvis.app/Contents/Resources/version)" = other
echo "Installer checks passed"
