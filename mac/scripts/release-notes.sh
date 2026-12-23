#!/bin/bash
# Prints the part of CHANGELOG.md about one version. Fails if there is none.
set -euo pipefail
version=${1:?Usage: scripts/release-notes.sh <version>}
cd "$(dirname "$0")/../.."
notes=$(awk -v heading="## $version" '$0 == heading { on = 1; next } /^## / { on = 0 } on' CHANGELOG.md)
[ -n "${notes//[[:space:]]/}" ] || { echo "CHANGELOG.md says nothing about $version." >&2; exit 1; }
printf '%s\n' "$notes"
