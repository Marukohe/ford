#!/bin/sh
# Build ford.app: the SwiftUI menu bar app with the ford CLI bundled beside it.
# Usage: sh scripts/build-macos-app.sh [OUTPUT_DIRECTORY]   (default: target/macos)
# Environment: FORD_CODESIGN_IDENTITY (default "-", ad hoc), FORD_CODESIGN_KEYCHAIN (default: the search list)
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
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/FordBar" "$app/Contents/MacOS/FordBar"
cp "$root/target/release/ford" "$app/Contents/MacOS/ford"
# Compile the Icon Composer icon: Assets.car carries the layered Liquid Glass icon, AppIcon.icns the flat fallback.
xcrun actool "$root/macos/AppIcon.icon" --compile "$app/Contents/Resources" --platform macosx \
    --minimum-deployment-target 26.0 --app-icon AppIcon --target-device mac \
    --output-partial-info-plist "$output/AppIcon.partial.plist" > /dev/null
rm -f "$output/AppIcon.partial.plist"
[ -f "$app/Contents/Resources/Assets.car" ] && [ -f "$app/Contents/Resources/AppIcon.icns" ] ||
    { echo "actool did not produce the app icon" >&2; exit 1; }
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleDisplayName</key><string>ford</string>
  <key>CFBundleExecutable</key><string>FordBar</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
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
# Sign the nested CLI first, then the bundle. FORD_CODESIGN_IDENTITY selects a certificate, used with the hardened
# runtime and a secure timestamp, as notarization requires. Releases always use the same certificate, so macOS treats
# every version as the same app and keeps its privacy permissions. The default "-" is an ad-hoc signature for local
# use: it identifies only this exact build. Gatekeeper blocks downloaded apps without notarization in either case.
identity=${FORD_CODESIGN_IDENTITY:--}
if [ "$identity" = - ]; then
    set -- --force --sign -
else
    set -- --force --options runtime --timestamp --sign "$identity"
    if [ -n "${FORD_CODESIGN_KEYCHAIN:-}" ]; then set -- "$@" --keychain "$FORD_CODESIGN_KEYCHAIN"; fi
fi
codesign "$@" "$app/Contents/MacOS/ford"
codesign "$@" "$app"
echo "$app"
