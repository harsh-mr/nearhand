#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT/dist"
APP="$DIST/Nearhand.app"
CONTENTS="$APP/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"
VERSION="${NEARHAND_VERSION:-0.4.0}"

echo "Building Nearhand release binaries…"
swift build --package-path "$ROOT" -c release

rm -rf "$APP"
mkdir -p "$MACOS" "$RESOURCES"

cp "$ROOT/.build/release/NearhandApp" "$MACOS/Nearhand"
chmod +x "$MACOS/Nearhand"

# Bundle nearhand-cli inside the app so MCP clients can call /Applications/Nearhand.app/Contents/MacOS/nearhand-cli mcp
if [ -f "$ROOT/.build/release/nearhand-cli" ]; then
  cp "$ROOT/.build/release/nearhand-cli" "$MACOS/nearhand-cli"
  chmod +x "$MACOS/nearhand-cli"
fi

ICON_KEY=""
if [ -f "$ROOT/scripts/make-icon.swift" ] && command -v swift >/dev/null 2>&1; then
  swift "$ROOT/scripts/make-icon.swift" "$RESOURCES/Nearhand.icns" || true
  if [ -f "$RESOURCES/Nearhand.icns" ]; then
    ICON_KEY="  <key>CFBundleIconFile</key><string>Nearhand</string>"
  fi
fi

cat > "$CONTENTS/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.nearhand.app</string>
  <key>CFBundleName</key><string>Nearhand</string>
  <key>CFBundleDisplayName</key><string>Nearhand</string>
  <key>CFBundleExecutable</key><string>Nearhand</string>
${ICON_KEY}
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Nearhand uses the microphone for offline voice dictation and local meeting notes. Audio never leaves your Mac.</string>
  <key>NSAudioCaptureUsageDescription</key><string>Nearhand optionally captures remote call audio locally (no meeting bots) to transcribe calls on-device.</string>
  <key>NSScreenCaptureUsageDescription</key><string>Nearhand optionally runs compositor-safe on-device OCR when Accessibility text is unavailable, excluding password managers and Nearhand itself.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Nearhand uses on-device Speech Recognition so voice dictation and meeting notes work 100% offline.</string>
  <key>NSContactsUsageDescription</key><string>Nearhand optionally reads Contacts locally so Smart Paste can suggest addresses, emails, and phone numbers. Nothing leaves your Mac.</string>
  <key>NSRemindersFullAccessUsageDescription</key><string>Nearhand adds approved meeting action items and quick reminders to your default Apple Reminders list.</string>
  <key>NSRemindersUsageDescription</key><string>Nearhand adds approved meeting action items and quick reminders to your default Apple Reminders list.</string>
  <key>NSCalendarsWriteOnlyAccessUsageDescription</key><string>Nearhand adds scheduled meeting follow-ups to Apple Calendar only when you click Add to Calendar.</string>
  <key>NSCalendarsFullAccessUsageDescription</key><string>Nearhand optionally reads OS-synced Calendar events locally to surface flight PNRs and meeting links in Smart Paste.</string>
  <key>NSAppleEventsUsageDescription</key><string>Nearhand uses Accessibility and Automation only when you approve an action.</string>
</dict>
</plist>
EOF

IDENTITY="${NEARHAND_CODESIGN_IDENTITY:--}"
if [ "$IDENTITY" = "-" ] && command -v security >/dev/null 2>&1; then
  FOUND=$(security find-identity -v -p codesigning 2>/dev/null || true)
  DEV_ID=$(echo "$FOUND" | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -n1 || true)
  APPLE_DEV=$(echo "$FOUND" | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -n1 || true)
  if [ -n "$DEV_ID" ]; then
    IDENTITY="$DEV_ID"
  elif [ -n "$APPLE_DEV" ]; then
    IDENTITY="$APPLE_DEV"
  fi
fi

echo "Signing $APP with identity: $IDENTITY"
if [ "$IDENTITY" = "-" ]; then
  codesign --force --deep --sign - "$APP"
else
  codesign --force --deep --options runtime --timestamp \
    --entitlements "$ROOT/Resources/Nearhand.entitlements" \
    --sign "$IDENTITY" "$APP"
fi

codesign --verify --deep --strict "$APP"
echo "Built and verified: $APP"
