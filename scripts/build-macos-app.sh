#!/bin/sh
# Build ford.app: the SwiftUI menu bar app with the ford CLI bundled beside it.
# Usage: sh scripts/build-macos-app.sh [OUTPUT_DIRECTORY]   (default: target/macos)
# Environment: FORD_CODESIGN_IDENTITY (default "-", ad hoc)
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
output=${1:-$root/target/macos}
case "$output" in /*) ;; *) output=$(pwd)/$output ;; esac
version=$(sed -n 's/^version = "\(.*\)"$/\1/p' "$root/Cargo.toml" | head -n 1)
[ -n "$version" ] || { echo "cannot read version from Cargo.toml" >&2; exit 1; }

cargo build --release --locked --manifest-path "$root/Cargo.toml"
swift build -c release --package-path "$root/macos"
bin=$(swift build -c release --package-path "$root/macos" --show-bin-path)

app=$output/ford.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$bin/FordBar" "$app/Contents/MacOS/FordBar"
cp "$root/target/release/ford" "$app/Contents/MacOS/ford"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleDisplayName</key><string>ford</string>
  <key>CFBundleExecutable</key><string>FordBar</string>
  <key>CFBundleIdentifier</key><string>dev.ford.menubar</string>
  <key>CFBundleName</key><string>ford</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
# Sign the nested CLI first, then the bundle. FORD_CODESIGN_IDENTITY selects a Developer ID Application identity
# with the hardened runtime and a secure timestamp, as notarization requires. The default "-" is an ad-hoc signature
# for local use only; Gatekeeper blocks ad-hoc apps downloaded from the internet until the user allows them.
identity=${FORD_CODESIGN_IDENTITY:--}
if [ "$identity" = - ]; then
    set -- --force --sign -
else
    set -- --force --options runtime --timestamp --sign "$identity"
fi
codesign "$@" "$app/Contents/MacOS/ford"
codesign "$@" "$app"
echo "$app"
