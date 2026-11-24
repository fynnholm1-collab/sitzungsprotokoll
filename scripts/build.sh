#!/bin/bash
# Baut die App, signiert sie und erstellt Sitzungsprotokoll.dmg.
#
# Signatur: Liegt im Schlüsselbund ein Code-Signing-Zertifikat mit dem Namen aus
# $SIGNATUR (Standard „Sitzungsprotokoll Signatur“), wird damit signiert. Dann bleibt
# die Signatur bei jedem Update gleich, und macOS behält die Freigaben für Mikrofon und
# Systemaudioaufnahme. Sonst wird ad hoc signiert; nach einem Update müssen die
# Freigaben dann in den Systemeinstellungen neu gesetzt werden.
#
# Aufruf: scripts/build.sh [Zielordner für die .dmg]
set -euo pipefail
cd "$(dirname "$0")/.."

SIGNATUR="${SIGNATUR:-Sitzungsprotokoll Signatur}"
ZIEL="${1:-build}"
XCODEGEN="${XCODEGEN:-$(command -v xcodegen || echo "$HOME/Developer/tools/xcodegen/bin/xcodegen")}"

"$XCODEGEN" generate
set -o pipefail
xcodebuild \
  -project Sitzungsprotokoll.xcodeproj \
  -scheme Sitzungsprotokoll \
  -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath build \
  -skipPackagePluginValidation \
  -skipMacroValidation \
  CODE_SIGN_IDENTITY=- \
  build | tee build/build.log | grep -E "error:|BUILD" || true
APP=build/Build/Products/Release/Sitzungsprotokoll.app
test -d "$APP"

if security find-identity -p codesigning | grep -q "\"$SIGNATUR\""; then
  echo "Signiere mit „$SIGNATUR“"
  codesign --force --deep --sign "$SIGNATUR" "$APP"
else
  echo "Kein Zertifikat „$SIGNATUR“ gefunden: Signatur ad hoc."
  codesign --force --deep --sign - "$APP"
fi
codesign --verify --verbose "$APP"
codesign -dr - "$APP" 2>&1 | grep designated || true

DMG_ORDNER="$(mktemp -d)"
cp -R "$APP" "$DMG_ORDNER/"
ln -s /Applications "$DMG_ORDNER/Programme"
mkdir -p "$ZIEL"
hdiutil create -volname Sitzungsprotokoll -srcfolder "$DMG_ORDNER" -ov -format UDZO "$ZIEL/Sitzungsprotokoll.dmg"
rm -rf "$DMG_ORDNER"
echo "Fertig: $APP und $ZIEL/Sitzungsprotokoll.dmg"
