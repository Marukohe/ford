#!/bin/sh
# Import the app's self-signed release certificate into a new keychain and print its SHA-1, the codesign identity.
# Usage: P12_BASE64=... P12_PASSWORD=... sh scripts/import-signing-certificate.sh KEYCHAIN_PATH
# The private key must belong to macos/signing-certificate.pem: macOS ties Full Disk Access to that certificate, so
# signing with another one would make every user grant access again.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
keychain=${1:?usage: import-signing-certificate.sh KEYCHAIN_PATH}
: "${P12_BASE64:?is required}" "${P12_PASSWORD:?is required}"
[ ! -e "$keychain" ] || { echo "keychain already exists: $keychain" >&2; exit 1; }

expected=$(/usr/bin/openssl x509 -in "$root/macos/signing-certificate.pem" -noout -fingerprint -sha1 |
    sed 's/.*=//; s/://g')
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
(umask 077; printf '%s' "$P12_BASE64" | base64 --decode > "$work/identity.p12")

password=$(uuidgen)
security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 21600 "$keychain"
security unlock-keychain -p "$password" "$keychain"
security import "$work/identity.p12" -k "$keychain" -P "$P12_PASSWORD" -T /usr/bin/codesign > /dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain" > /dev/null

# Without -v: a self-signed certificate is not trusted, which codesign does not require.
security find-identity -p codesigning "$keychain" | grep -q "$expected" || {
    echo "the imported key does not match macos/signing-certificate.pem ($expected)" >&2
    security delete-keychain "$keychain"
    exit 1
}
echo "$expected"
