#!/bin/bash
# Builds ThermalViewer as a universal binary (Apple Silicon + Intel) and packs it into a DMG.
#
#   ./make_dmg.sh                       -> ad-hoc signed (recipients have to allow it in Gatekeeper once)
#   SIGN_ID="Developer ID Application: Name (TEAMID)" ./make_dmg.sh
#                                        -> signed with a Developer ID + hardened runtime
#   SIGN_ID="..." NOTARY_PROFILE="tv-notary" ./make_dmg.sh
#                                        -> additionally notarized + stapled (no warning for recipients)
#
# Create NOTARY_PROFILE once:
#   xcrun notarytool store-credentials tv-notary --apple-id <mail> --team-id <TEAMID> --password <app-specific-password>
set -euo pipefail
cd "$(dirname "$0")"

APPNAME="ThermalViewer"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
OUT="build"
APP="$OUT/$APPNAME.app"
DMG="$OUT/$APPNAME-$VERSION.dmg"

echo "== Build arm64"
swift build -c release --triple arm64-apple-macosx13.0
BIN_ARM="$(swift build -c release --triple arm64-apple-macosx13.0 --show-bin-path)/$APPNAME"
echo "== Build x86_64"
swift build -c release --triple x86_64-apple-macosx13.0
BIN_X86="$(swift build -c release --triple x86_64-apple-macosx13.0 --show-bin-path)/$APPNAME"

echo "== App-Bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/en.lproj" "$APP/Contents/Resources/de.lproj"
lipo -create "$BIN_ARM" "$BIN_X86" -output "$APP/Contents/MacOS/$APPNAME"
lipo -info "$APP/Contents/MacOS/$APPNAME"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf '"NSCameraUsageDescription" = "Thermal Viewer reads the image of the USB thermal camera.";\n' > "$APP/Contents/Resources/en.lproj/InfoPlist.strings"
printf '"NSCameraUsageDescription" = "Thermal Viewer liest das Bild der USB-Wärmebildkamera.";\n' > "$APP/Contents/Resources/de.lproj/InfoPlist.strings"

echo "== Signing"
if [[ -n "${SIGN_ID:-}" ]]; then
    codesign --force --timestamp --options runtime \
             --entitlements Resources/ThermalViewer.entitlements \
             --sign "$SIGN_ID" "$APP"
else
    codesign --force --sign - --entitlements Resources/ThermalViewer.entitlements "$APP"
    echo "   (ad-hoc – set SIGN_ID + NOTARY_PROFILE to distribute without a warning)"
fi
codesign --verify --deep --strict --verbose=2 "$APP"

echo "== DMG"
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "Thermal Viewer $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
if [[ -n "${SIGN_ID:-}" ]]; then
    codesign --force --timestamp --sign "$SIGN_ID" "$DMG"
fi

if [[ -n "${SIGN_ID:-}" && -n "${NOTARY_PROFILE:-}" ]]; then
    echo "== Notarization (takes a few minutes)"
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
    spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG" || true
fi

echo
echo "Done: $(pwd)/$DMG"
