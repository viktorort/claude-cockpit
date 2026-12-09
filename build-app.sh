#!/bin/bash
# Baut ClaudeCockpit.app im Projektordner, ohne Xcode.
# Optional: SIGN_ID="<Name eines Signier-Zertifikats>" signiert die App,
# INSTALL=1 kopiert sie nach /Applications.
set -e
cd "$(dirname "$0")"
swift build -c release
APP="ClaudeCockpit.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/ClaudeCockpit "$APP/Contents/MacOS/ClaudeCockpit"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp cockpit-statusline.sh "$APP/Contents/Resources/cockpit-statusline.sh"
chmod +x "$APP/Contents/Resources/cockpit-statusline.sh"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Claude Cockpit</string>
    <key>CFBundleIdentifier</key><string>com.example.claudecockpit</string>
    <key>CFBundleExecutable</key><string>ClaudeCockpit</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSMicrophoneUsageDescription</key><string>Claude Cockpit braucht das Mikrofon für die Spracheingabe von Claude Code.</string>
    <key>NSSpeechRecognitionUsageDescription</key><string>Claude Cockpit wandelt deine Sprache im Eingabefeld in Text um.</string>
</dict>
</plist>
PLIST
if [ -n "${SIGN_ID:-}" ]; then
  # Stabile Signatur, damit macOS die Mikrofon-Freigabe über Neubauten hinweg behält.
  codesign --force --sign "$SIGN_ID" --identifier com.example.claudecockpit "$APP"
fi
if [ "${INSTALL:-0}" = "1" ]; then
  rm -rf "/Applications/$APP"
  cp -R "$APP" "/Applications/$APP"
  echo "Installiert: /Applications/$APP"
fi
echo "Fertig: $(pwd)/$APP"
