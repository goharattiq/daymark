#!/bin/sh
# Builds "Daymark.app" into ~/Applications (the app was called "Screen Time Bar", then "Clocked"; its history folder keeps the first name).
# ponytail: ad-hoc signed. A rebuild changes the signature, which can reset its Full Disk Access grant.
# Set SIGN_ID to a stable codesigning identity to keep the grant across rebuilds.
set -e
cd "$(dirname "$0")"
APP="$HOME/Applications/Daymark.app"
TMP="${TMPDIR:-/tmp}/daymark-build.$$"
mkdir -p "$TMP/icon"
trap 'rm -rf "$TMP"' EXIT

swiftc -O -target "$(uname -m)-apple-macos12.0" main.swift snapshot.swift -o "$TMP/Daymark"
"$TMP/Daymark" --test

# App icon: AppIcon.icon is a layered Icon Composer document. actool (full Xcode 26+) turns it into Assets.car, which macOS 26+
# renders as glass with dark, tinted and clear variants, plus a flat AppIcon.icns for older systems.
# Without it (Command Line Tools only, or an older Xcode) the app draws the flat icon itself.
if xcrun actool AppIcon.icon --compile "$TMP/icon" --platform macosx --minimum-deployment-target 12.0 \
    --app-icon AppIcon --output-partial-info-plist "$TMP/icon.plist" >/dev/null 2>&1 && [ -f "$TMP/icon/Assets.car" ]; then
  echo "Icon: layered AppIcon.icon"
else
  echo "Icon: flat fallback (actool from Xcode 26+ is needed for the layered icon)"
  rm -rf "$TMP/icon" && mkdir -p "$TMP/icon"
  "$TMP/Daymark" --iconset "$TMP/AppIcon.iconset"
  iconutil -c icns "$TMP/AppIcon.iconset" -o "$TMP/icon/AppIcon.icns"
fi

# quit running copies (old names too): two instances would each rewrite history.js from their own memory
for name in ScreenTimeBar Clocked Daymark; do pkill -x "$name" 2>/dev/null || true; done
rm -rf "$APP" "$HOME/Applications/Clocked.app" "$HOME/Applications/Screen Time Bar.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
mv "$TMP/Daymark" "$APP/Contents/MacOS/Daymark"
cp "$TMP"/icon/* "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.goharattiq.screentimebar</string>
  <key>CFBundleName</key><string>Daymark</string>
  <key>CFBundleDisplayName</key><string>Daymark</string>
  <key>CFBundleExecutable</key><string>Daymark</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.2</string>
  <key>CFBundleVersion</key><string>3</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleURLTypes</key>
  <array><dict><key>CFBundleURLName</key><string>Daymark</string><key>CFBundleURLSchemes</key><array><string>daymark</string></array></dict></array>
</dict>
</plist>
EOF
codesign --force -s "${SIGN_ID:--}" "$APP"
echo "Built: $APP"
