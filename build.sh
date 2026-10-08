#!/bin/sh
# Builds "Screen Time Bar.app" into ~/Applications.
# ponytail: ad-hoc signed. Every rebuild changes the signature, which resets its Full Disk Access grant.
# Set SIGN_ID to a stable codesigning identity to keep the grant across rebuilds.
set -e
cd "$(dirname "$0")"
APP="$HOME/Applications/Screen Time Bar.app"

swiftc -O -target "$(uname -m)-apple-macos12.0" main.swift -o /tmp/ScreenTimeBar.$$
/tmp/ScreenTimeBar.$$ --test

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
mv /tmp/ScreenTimeBar.$$ "$APP/Contents/MacOS/ScreenTimeBar"
cp dashboard.html "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.goharattiq.screentimebar</string>
  <key>CFBundleName</key><string>Screen Time Bar</string>
  <key>CFBundleExecutable</key><string>ScreenTimeBar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
EOF
codesign --force -s "${SIGN_ID:--}" "$APP"
echo "Built: $APP"
