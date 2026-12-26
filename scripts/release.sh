#!/bin/sh
# Builds the universal app and packs it as a disk image in build/release.
# Signs ad hoc unless SIGN_IDENTITY names a "Developer ID Application" certificate.
# With NOTARY_PROFILE set (see `xcrun notarytool store-credentials`), it also notarises the image.
set -eu
cd "$(dirname "$0")/.."
out=build/release
derived=build/derived
identity=${SIGN_IDENTITY:--}
version=$(sed -n 's/.*MARKETING_VERSION: "\(.*\)"/\1/p' project.yml)

rm -rf "$out" "$derived"
mkdir -p "$out/image"
xcodegen generate --quiet
xcodebuild -scheme LowLatencyCapture -configuration Release -destination 'generic/platform=macOS' \
    -derivedDataPath "$derived" ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO CODE_SIGN_IDENTITY=- -quiet build

app="$out/image/Low Latency Capture.app"
ditto "$derived/Build/Products/Release/Low Latency Capture.app" "$app"
stamp=--timestamp
[ "$identity" = - ] && stamp=--timestamp=none
codesign --force --options runtime $stamp --entitlements App/LowLatencyCapture.entitlements --sign "$identity" "$app"
codesign --verify --strict --deep "$app"
ln -s /Applications "$out/image/Applications"

dmg="$out/Low-Latency-Capture-$version.dmg"
hdiutil create -quiet -volname "Low Latency Capture" -srcfolder "$out/image" -format UDZO "$dmg"
if [ "$identity" != - ]; then
    codesign --timestamp --sign "$identity" "$dmg"
    if [ -n "${NOTARY_PROFILE:-}" ]; then
        xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$dmg"
    fi
fi
(cd "$out" && shasum -a 256 "$(basename "$dmg")" > "$(basename "$dmg").sha256")
cat "$out/$(basename "$dmg").sha256"
