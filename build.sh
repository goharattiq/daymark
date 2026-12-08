#!/bin/sh
# Builds "Daymark.app" into ~/Applications (the app was called "Screen Time Bar", then "Clocked"; on launch it moves its old
# "Screen Time Bar" history folder to "Daymark").
# ponytail: ad-hoc signed. A rebuild changes the signature, which can reset its Full Disk Access grant.
# Set SIGN_ID to a stable codesigning identity to keep the grant across rebuilds.
set -e
cd "$(dirname "$0")"
APP="$HOME/Applications/Daymark.app"
TMP="${TMPDIR:-/tmp}/daymark-build.$$"
VERSION=1.2   # the app and its widget extension must carry the same version, so it is set once here
BUILD=3
mkdir -p "$TMP/icon"
trap 'rm -rf "$TMP"' EXIT

swiftc -O -target "$(uname -m)-apple-macos12.0" app/*.swift snapshot.swift -o "$TMP/Daymark"
"$TMP/Daymark" --test
"$TMP/Daymark" --test -AppleLocale "th_TH@calendar=buddhist" >/dev/null  # day keys must stay Gregorian

# Widget extension: WidgetKit needs macOS 14 and a toolchain that ships its SDK. The compile attempt is the test: if it fails, the app is still
# built, without the widget (compiler errors stay visible, so a real error in widget.swift is readable).
# Without -e _NSExtensionMain the extension crashes on launch inside ExtensionFoundation.
if swiftc -O -target "$(uname -m)-apple-macos14.0" -parse-as-library -application-extension -Xlinker -e -Xlinker _NSExtensionMain \
    widget.swift snapshot.swift -o "$TMP/DaymarkWidget"; then
  WIDGET=yes
  echo "Widget: DaymarkWidget.appex"
else
  WIDGET=
  echo "Widget: skipped (needs the macOS 14 SDK: Xcode or Command Line Tools 15+)"
fi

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
# the bundle ID was com.goharattiq.screentimebar until it became com.goharattiq.daymark: carry its settings (window frame, sidebar) over once
OLD_ID=com.goharattiq.screentimebar NEW_ID=com.goharattiq.daymark
if defaults read "$OLD_ID" >/dev/null 2>&1 && ! defaults read "$NEW_ID" >/dev/null 2>&1; then
  defaults export "$OLD_ID" - | defaults import "$NEW_ID" - && echo "Settings: copied from $OLD_ID"
fi
rm -rf "$APP" "$HOME/Applications/Clocked.app" "$HOME/Applications/Screen Time Bar.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
mv "$TMP/Daymark" "$APP/Contents/MacOS/Daymark"
cp "$TMP"/icon/* "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.goharattiq.daymark</string>
  <key>CFBundleName</key><string>Daymark</string>
  <key>CFBundleDisplayName</key><string>Daymark</string>
  <key>CFBundleExecutable</key><string>Daymark</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleURLTypes</key>
  <array><dict><key>CFBundleURLName</key><string>Daymark</string><key>CFBundleURLSchemes</key><array><string>daymark</string></array></dict></array>
</dict>
</plist>
EOF

# The widget extension lives in PlugIns. It is sandboxed (WidgetKit requires it) and may only read Daymark's data folder, where the app writes widget.json.
if [ -n "$WIDGET" ]; then
  APPEX="$APP/Contents/PlugIns/DaymarkWidget.appex"
  mkdir -p "$APPEX/Contents/MacOS"
  mv "$TMP/DaymarkWidget" "$APPEX/Contents/MacOS/DaymarkWidget"
  cat > "$APPEX/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.goharattiq.daymark.widget</string>
  <key>CFBundleName</key><string>DaymarkWidget</string>
  <key>CFBundleDisplayName</key><string>Daymark</string>
  <key>CFBundleExecutable</key><string>DaymarkWidget</string>
  <key>CFBundlePackageType</key><string>XPC!</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSExtension</key>
  <dict><key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string></dict>
</dict>
</plist>
EOF
  cat > "$TMP/widget.entitlements" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.app-sandbox</key><true/>
  <key>com.apple.security.temporary-exception.files.home-relative-path.read-only</key>
  <array><string>/Library/Application Support/Daymark/</string></array>  <!-- dataFolder in snapshot.swift -->
</dict>
</plist>
EOF
  # sign inside out, and without --deep: the extension carries its own entitlements, the app does not
  codesign --force -s "${SIGN_ID:--}" --entitlements "$TMP/widget.entitlements" "$APPEX"
fi
codesign --force -s "${SIGN_ID:--}" "$APP"
# register the app and its widget now, so the gallery lists it without waiting for LaunchServices to notice; best effort, the build is already done
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" || echo "Warning: lsregister failed; open Daymark once to register it"
[ -z "$WIDGET" ] || pluginkit -a "$APP/Contents/PlugIns/DaymarkWidget.appex" || echo "Warning: pluginkit failed; open Daymark once, wait a few seconds and search for the widget again"
echo "Built: $APP"
