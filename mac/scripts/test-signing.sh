#!/bin/bash
# A build must use the identity that make-signing-cert.sh creates, or macOS asks for every
# permission again after each update. Uses a disposable keychain on a disposable Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
if [ "${GITHUB_ACTIONS:-}" != true ]; then
    echo "Skipped: this changes the keychain search list, so it only runs on GitHub."
    exit 0
fi
tmp=$(mktemp -d)
keychain="$tmp/test.keychain-db"
before=()
while IFS= read -r line; do before+=("$line"); done < <(security list-keychains -d user | sed 's/^ *"//; s/"$//')
clean_up() {
    security list-keychains -d user -s "${before[@]}"
    security delete-keychain "$keychain" 2>/dev/null || true
    rm -rf -- "$tmp"
}
trap clean_up EXIT
security create-keychain -p test "$keychain"
security unlock-keychain -p test "$keychain"
security list-keychains -d user -s "$keychain" "${before[@]}"
./scripts/make-signing-cert.sh "$keychain"
./scripts/make-signing-cert.sh "$keychain" | grep -q 'Already there'
# Stands in for the owner choosing Always Allow.
security set-key-partition-list -S apple-tool:,apple: -s -k test "$keychain" >/dev/null

root="$tmp/app"
mkdir -p "$root/scripts" "$root/bin" "$root/products"
cp scripts/{bundle.sh,Jarvis.entitlements,Info.plist} "$root/scripts/"
cd "$root"
touch scripts/AppIcon.icns
cat > bin/swift <<'STUB'
#!/bin/bash
set -eu
if [[ "${6:-}" = --show-bin-path ]]; then echo "$PWD/products"; fi
STUB
chmod +x bin/swift
export PATH="$root/bin:$PATH"
requirement() { codesign -d -r- .build/Jarvis.app 2>/dev/null; }
printf 'int main(void) { return 0; }\n' | xcrun clang -x c - -o products/Jarvis
./scripts/bundle.sh
.build/Jarvis.app/Contents/MacOS/Jarvis
codesign -dvv .build/Jarvis.app 2>&1 | grep -F 'Authority=Open Jarvis Local Signing'
first=$(requirement)
printf 'int next = 1; int main(void) { return next - 1; }\n' | xcrun clang -x c - -o products/Jarvis
./scripts/bundle.sh
test -n "$first"
test "$first" = "$(requirement)"
echo 'The local identity signs builds, and stays the same for the next one'
