#!/bin/sh
# Builds "Clocked.app" into ~/Applications (the app was called "Screen Time Bar" before; its history folder keeps that name).
# ponytail: ad-hoc signed. A rebuild changes the signature, which can reset its Full Disk Access grant.
# Set SIGN_ID to a stable codesigning identity to keep the grant across rebuilds.
set -e
cd "$(dirname "$0")"
APP="$HOME/Applications/Clocked.app"
OLD_APP="$HOME/Applications/Screen Time Bar.app"
TMP="${TMPDIR:-/tmp}/clocked-build.$$"
mkdir -p "$TMP"
trap 'rm -rf "$TMP"' EXIT

swiftc -O -target "$(uname -m)-apple-macos12.0" main.swift -o "$TMP/Clocked"
"$TMP/Clocked" --test
"$TMP/Clocked" --iconset "$TMP/AppIcon.iconset"
iconutil -c icns "$TMP/AppIcon.iconset" -o "$TMP/AppIcon.icns"

# quit running copies (old and new name): two instances would each rewrite history.js from their own memory
pkill -x ScreenTimeBar 2>/dev/null || true
pkill -x Clocked 2>/dev/null || true
rm -rf "$APP" "$OLD_APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
mv "$TMP/Clocked" "$APP/Contents/MacOS/Clocked"
cp dashboard.html "$TMP/AppIcon.icns" "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.goharattiq.screentimebar</string>
  <key>CFBundleName</key><string>Clocked</string>
  <key>CFBundleDisplayName</key><string>Clocked</string>
  <key>CFBundleExecutable</key><string>Clocked</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.1</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
EOF
codesign --force -s "${SIGN_ID:--}" "$APP"
echo "Built: $APP"
