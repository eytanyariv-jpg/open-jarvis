#!/bin/bash
# Redraws scripts/AppIcon.icns from make-icon.swift.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/AppIcon.iconset"
swiftc -swift-version 5 -parse-as-library scripts/make-icon.swift Sources/Jarvis/Brand.swift -o "$work/make-icon"
"$work/make-icon" "$work/AppIcon.iconset"
iconutil -c icns "$work/AppIcon.iconset" -o scripts/AppIcon.icns
echo "Wrote scripts/AppIcon.icns"
