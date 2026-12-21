#!/bin/bash
# Packs a universal build as dist/Jarvis-<version>.dmg, for a GitHub release.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/bundle.sh --universal

version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" scripts/Info.plist)
dmg=dist/Jarvis-$version.dmg
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mv .build/Jarvis.app "$work/"
ln -s /Applications "$work/Applications"
mkdir -p dist
hdiutil create -quiet -ov -volname Jarvis -srcfolder "$work" -fs HFS+ -format UDZO "$dmg"
echo "Wrote $dmg"
shasum -a 256 "$dmg"
