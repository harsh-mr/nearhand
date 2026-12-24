#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT/dist"
APP="$DIST/Nearhand.app"
DMG="$DIST/Nearhand.dmg"

if [ ! -d "$APP" ]; then
  echo "Nearhand.app not found at $APP. Run scripts/build-app.sh first." >&2
  exit 1
fi

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/nearhand-dmg.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

cp -R "$APP" "$STAGE/Nearhand.app"
ln -s /Applications "$STAGE/Applications"

rm -f "$DMG"
echo "Creating drag-and-drop installer DMG at ${DMG}..."
hdiutil create -volname "Nearhand" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
echo "Built installer DMG: $DMG"
