#!/bin/bash
# Builds ThermalViewer.app (release, native architecture) and signs it ad-hoc.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/ThermalViewer"

APP="build/ThermalViewer.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ThermalViewer"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Localisations: so the system menus (File, Window, …) follow the system language too
mkdir -p "$APP/Contents/Resources/en.lproj" "$APP/Contents/Resources/de.lproj"
printf '"NSCameraUsageDescription" = "Thermal Viewer reads the image of the USB thermal camera.";\n' > "$APP/Contents/Resources/en.lproj/InfoPlist.strings"
printf '"NSCameraUsageDescription" = "Thermal Viewer liest das Bild der USB-Wärmebildkamera.";\n' > "$APP/Contents/Resources/de.lproj/InfoPlist.strings"
codesign --force --sign - --entitlements Resources/ThermalViewer.entitlements "$APP"
touch "$APP"   # refresh the Finder/Dock icon cache

echo
echo "Done: $(pwd)/$APP"
echo "Run: open \"$APP\"   (or copy it to /Applications)"
