#!/bin/bash
# Build first. A successful update keeps the previous app for rollback.
set -euo pipefail
cd "$(dirname "$0")/.."
swift scripts/install.swift --check /Applications
scripts/bundle.sh
swift scripts/install.swift .build/Jarvis.app /Applications
