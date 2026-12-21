#!/bin/bash
# Run once. Creates a self-signed certificate in your login keychain so every build of
# Jarvis has the same identity, and macOS keeps its permissions between builds.
# To undo: delete "Open Jarvis Local Signing" in Keychain Access.
set -euo pipefail
name="Open Jarvis Local Signing"
keychain="${1:-$(security default-keychain | tr -d ' "')}"

if security find-identity -p codesigning "$keychain" | grep -q "$name"; then echo "Already there."; exit 0; fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat > "$work/conf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $name
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
password=$(uuidgen)
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$work/conf" -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" -name "$name" -out "$work/id.p12" -passout "pass:$password"
security import "$work/id.p12" -k "$keychain" -P "$password" -T /usr/bin/codesign >/dev/null
echo "Created \"$name\" for signing local builds."
