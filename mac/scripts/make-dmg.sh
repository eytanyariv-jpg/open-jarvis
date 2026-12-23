#!/bin/bash
# Packs a universal build as dist/Jarvis-<version>.dmg, for a GitHub release.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/bundle.sh --universal

version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" scripts/Info.plist)
dmg=dist/Jarvis-$version.dmg
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
ditto .build/Jarvis.app "$work/Jarvis.app"
ln -s /Applications "$work/Applications"
mkdir -p dist
hdiutil create -quiet -ov -volname Jarvis -srcfolder "$work" -fs HFS+ -format UDZO "$dmg"
echo "Wrote $dmg"
# With the bare file name, so that anyone can check it with shasum -c.
(cd dist && shasum -a 256 "Jarvis-$version.dmg" | tee "Jarvis-$version.dmg.sha256")
