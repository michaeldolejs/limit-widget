#!/bin/zsh
# Builds a universal (Apple Silicon + Intel) "Limit Meter.app" into ../dist
# and installs it on this Mac. Other Macs: double-click dist/Install.command once;
# after that they update themselves whenever a new build lands in dist (e.g. via Dropbox).
set -e
cd "$(dirname "$0")"
DIST="$(cd .. && pwd)/dist"
APP="$DIST/Limit Meter.app"
BUILD=$(date +%Y%m%d%H%M%S)
TMP=$(mktemp -d)

swiftc -O -target arm64-apple-macos13  main.swift -o "$TMP/arm64"
swiftc -O -target x86_64-apple-macos13 main.swift -o "$TMP/x86_64"

rm -rf "$APP" && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create "$TMP/arm64" "$TMP/x86_64" -output "$APP/Contents/MacOS/LimitMeter"
cp ../index.html statusline.sh AppIcon.icns "$APP/Contents/Resources/"
chmod +x "$APP/Contents/Resources/statusline.sh"
rm -rf "$TMP"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string></array>
  <key>CFBundleName</key><string>Limit Meter</string>
  <key>CFBundleIdentifier</key><string>local.limitmeter</string>
  <key>CFBundleExecutable</key><string>LimitMeter</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST

# --- native widget extension (Edit Widgets gallery, macOS 14+) ---
APPEX="$APP/Contents/PlugIns/LimitWidget.appex"
mkdir -p "$APPEX/Contents/MacOS"
TMP=$(mktemp -d)
for ARCH in arm64 x86_64; do
  swiftc -O -parse-as-library -application-extension -target $ARCH-apple-macos14 \
    -Xlinker -e -Xlinker _NSExtensionMain widget/LimitWidget.swift -o "$TMP/$ARCH"
done
lipo -create "$TMP/arm64" "$TMP/x86_64" -output "$APPEX/Contents/MacOS/LimitWidget"
rm -rf "$TMP"
cat > "$APPEX/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string></array>
  <key>CFBundleName</key><string>LimitWidget</string>
  <key>CFBundleDisplayName</key><string>Limit Meter</string>
  <key>CFBundleIdentifier</key><string>local.limitmeter.widget</string>
  <key>CFBundleExecutable</key><string>LimitWidget</string>
  <key>CFBundlePackageType</key><string>XPC!</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSExtension</key><dict>
    <key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string>
  </dict>
</dict></plist>
PLIST
xattr -cr "$APP"
codesign --force --sign - --entitlements widget/LimitWidget.entitlements "$APPEX"
codesign --force --sign - "$APP"

cp Install.command "$DIST/" && chmod +x "$DIST/Install.command"
# transition: older installed builds on other Macs still look for the old installer name
cp Install.command "$DIST/Nainstalovat.command" && chmod +x "$DIST/Nainstalovat.command"
echo "Build $BUILD → $DIST"
zsh "$DIST/Install.command"
