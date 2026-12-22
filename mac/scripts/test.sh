#!/bin/bash
# Keep local preferences, notes and the vault key out of the developer's profile.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
profile=$(mktemp -d)
# Xcode 26 may mount its Metal toolchain inside the temporary home. Detach only what is in there,
# and never let cleanup replace the result of the tests.
clean_up() {
    mount | sed -n 's/^.* on \(.*\) (.*$/\1/p' | grep -F "$profile/" | while IFS= read -r volume; do
        hdiutil detach "$volume" -force >/dev/null 2>&1 || true
    done || true
    rm -rf -- "$profile" 2>/dev/null || echo "Couldn't remove all of $profile" >&2
}
trap clean_up EXIT
mkdir -p "$profile/.config/open-jarvis"
# The app looks for a legacy Keychain entry if no key exists.
head -c 32 /dev/urandom > "$profile/.config/open-jarvis/vault.key"
env -i PATH="$PATH" HOME="$profile" CFFIXED_USER_HOME="$profile" \
    TMPDIR="${TMPDIR:-/tmp}" JARVIS_LIVE_TESTS="${JARVIS_LIVE_TESTS:-0}" \
    JARVIS_MACHINE_TESTS="${JARVIS_MACHINE_TESTS:-0}" \
    swift test -j 2 --no-parallel "$@"
