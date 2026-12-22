#!/bin/bash
# Reproduce SwiftPM reusing one output path. Use real Mach-O slices and
# ad hoc signatures in a disposable folder, even on Macs with signing keys.
set -euo pipefail
cd "$(dirname "$0")/.."
testRoot=$(mktemp -d)
trap 'rm -rf -- "$testRoot"' EXIT
root="$testRoot/path with spaces"
mkdir -p "$root/scripts" "$root/bin" "$root/Products/Release"
cp scripts/{bundle.sh,Jarvis.entitlements,Info.plist} "$root/scripts/"
cd "$root"
touch scripts/AppIcon.icns
for arch in x86_64 arm64; do
    printf 'int main(void) { return 0; }\n' | xcrun clang -arch "$arch" -mmacosx-version-min=14 -x c - -o "$arch"
done
cat > bin/swift <<'EOF'
#!/bin/bash
set -eu
test "$1 $2 $3 $4" = "build -c release --arch"
if [[ "${6:-}" = --show-bin-path ]]; then
    echo "$PWD/Products/Release"
else
    cp "${FORCE_ARCH:-$5}" Products/Release/Jarvis
fi
EOF
printf '#!/bin/bash\nexit 1\n' > bin/security
chmod +x bin/*
export PATH="$root/bin:$PATH"
app=.build/Jarvis.app
bin="$app/Contents/MacOS/Jarvis"
./scripts/bundle.sh --universal
lipo "$bin" -verify_arch arm64
lipo "$bin" -verify_arch x86_64
codesign --verify --deep --all-architectures --strict "$app"
cp "$bin" first-build
if FORCE_ARCH=arm64 ./scripts/bundle.sh --universal >/dev/null 2>&1; then
    echo 'The build accepted a missing Intel slice.' >&2
    exit 1
fi
if ./scripts/bundle.sh --unknown >/dev/null 2>&1; then
    echo 'The build accepted an unknown option.' >&2
    exit 1
fi
cmp "$bin" first-build
./scripts/bundle.sh
test "$(lipo -archs "$bin")" = "$(uname -m)"
echo 'Shared output directory, universal app, failed rebuild and native app passed'
