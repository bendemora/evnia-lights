#!/bin/bash
# Builds Evnia Lights as a universal (Apple Silicon and Intel) app and packages it as a DMG.
# Usage: scripts/build-release.sh [version]   (defaults to the contents of VERSION)
# Output: build/Evnia Lights.app and build/Evnia-Lights-<version>.dmg

set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-$(tr -d '[:space:]' < VERSION)}"
BUILD=build
APP="$BUILD/Evnia Lights.app"
DMG="$BUILD/Evnia-Lights-$VERSION.dmg"
MIN_MACOS=13.0

rm -rf "$BUILD"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "Building the evnia command-line tool"
clang -O2 -Wall -Wextra -arch arm64 -arch x86_64 -mmacosx-version-min="$MIN_MACOS" \
    -DEVNIA_VERSION="\"$VERSION\"" -o "$APP/Contents/MacOS/evnia" evnia.c \
    -framework IOKit -framework CoreFoundation

echo "Building the menu bar app"
for arch in arm64 x86_64; do
    swiftc -O -parse-as-library -target "$arch-apple-macos$MIN_MACOS" \
        -o "$BUILD/EvniaLights-$arch" app/EvniaLights.swift
done
lipo -create -output "$APP/Contents/MacOS/EvniaLights" "$BUILD/EvniaLights-arm64" "$BUILD/EvniaLights-x86_64"
rm "$BUILD/EvniaLights-arm64" "$BUILD/EvniaLights-x86_64"
sed "s/__VERSION__/$VERSION/g" app/Info.plist > "$APP/Contents/Info.plist"

echo "Drawing the icon"
swift tools/make-icon.swift "$BUILD/icon-1024.png" >/dev/null
ICONSET="$BUILD/AppIcon.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
    sips -z "$s" "$s" "$BUILD/icon-1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    d=$((s * 2))
    sips -z "$d" "$d" "$BUILD/icon-1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

echo "Signing (ad hoc)"
codesign --force --sign - "$APP/Contents/MacOS/evnia"
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"

echo "Packaging the DMG"
STAGE="$BUILD/dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cp docs/INSTALL.txt "$STAGE/How to install.txt"
chmod 644 "$STAGE/How to install.txt"
hdiutil create -volname "Evnia Lights $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
(cd "$BUILD" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")

echo "Done: $DMG"
