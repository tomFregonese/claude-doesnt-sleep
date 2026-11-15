#!/bin/sh
# Builds "Claude Doesn't Sleep.app" (universal, ad-hoc signed) and a zip for GitHub releases, in dist/.
# Writes only inside the repository (.build/ and dist/).
set -eu
cd "$(dirname "$0")/.."

VERSION="${VERSION:-0.1.0}"
BUNDLE_ID="io.github.tomfregonese.claude-doesnt-sleep"
APP="dist/Claude Doesn't Sleep.app"

swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/ClaudeDoesntSleep"

rm -rf dist
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ClaudeDoesntSleep"

# App icon, rendered from the same pixel art as the menu bar icon.
swift build -c release --product make-icon
MAKE_ICON="$(swift build -c release --show-bin-path)/make-icon"
ICONSET="dist/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  "$MAKE_ICON" "$ICONSET/icon_${size}x${size}.png" "$size"
  "$MAKE_ICON" "$ICONSET/icon_${size}x${size}@2x.png" "$((size * 2))"
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>Claude Doesn't Sleep</string>
  <key>CFBundleDisplayName</key><string>Claude Doesn't Sleep</string>
  <key>CFBundleExecutable</key><string>ClaudeDoesntSleep</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Ad-hoc signature: not notarized, so Gatekeeper asks once (see README).
codesign --force --sign - "$APP"
(cd dist && ditto -c -k --keepParent "Claude Doesn't Sleep.app" "ClaudeDoesntSleep-$VERSION.zip")
echo "Built: $APP and dist/ClaudeDoesntSleep-$VERSION.zip"
