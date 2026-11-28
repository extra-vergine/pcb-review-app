#!/bin/bash
# Builds "PCB Review.app" (release build, with its icon) and copies it to /Applications.
#   ./make-app.sh               build and install
#   ./make-app.sh --no-install  build only; the app is left in .build/app
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="PCB Review"
VERSION="0.3"
OUT=".build/app"
APP="$OUT/$APP_NAME.app"

echo "Building (release)… this takes a few minutes the first time."
swift build -c release --product PCBReview
BIN="$(swift build -c release --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/PCBReview" "$APP/Contents/MacOS/PCBReview"
# The resource bundles (icon, placeholder picture, fab profiles) go where the app looks for them.
for b in "$BIN"/*.bundle; do
    [ -e "$b" ] && cp -R "$b" "$APP/"
done

# The icon, in all the sizes macOS wants.
ICONSET="$OUT/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
SRC="Sources/PCBReview/Resources/AppIcon.png"
for s in 16 32 128 256 512; do
    sips -z $s $s "$SRC" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s * 2)) $((s * 2)) "$SRC" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>com.extra-vergine.pcbreview</string>
    <key>CFBundleExecutable</key><string>PCBReview</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

if [ "${1:-}" = "--no-install" ]; then
    echo "Built: $APP"
    exit 0
fi

rm -rf "/Applications/$APP_NAME.app"
ditto "$APP" "/Applications/$APP_NAME.app"
echo "Installed: /Applications/$APP_NAME.app"
open -R "/Applications/$APP_NAME.app"
