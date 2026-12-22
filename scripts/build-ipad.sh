#!/bin/bash
# Builds dist/ParrotDeck-iPad.ipa without a signature (Sideloadly signs it while installing).
# Usage: scripts/build-ipad.sh [--simulator]. Needs the full Xcode, Go and XcodeGen.
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/deps.sh
scripts/payload.sh
tar --no-mac-metadata --no-xattrs -czf build/server.tgz -C build/server .
( cd app && xcodegen generate --quiet )
build() { xcodebuild -project app/ParrotDeck.xcodeproj -scheme ParrotDeckPad -derivedDataPath build/ipad -skipPackagePluginValidation "$@" build; }
if [ "${1:-}" = --simulator ]; then
  build -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' ARCHS=arm64
  echo "built build/ipad/Build/Products/Debug-iphonesimulator/ParrotDeck.app"
  exit
fi
build -configuration Release -sdk iphoneos -destination 'generic/platform=iOS'
P=$(mktemp -d); mkdir -p "$P/Payload" dist
ditto build/ipad/Build/Products/Release-iphoneos/ParrotDeck.app "$P/Payload/ParrotDeck.app"
rm -f dist/ParrotDeck-iPad.ipa
( cd "$P" && zip -qry - Payload ) > dist/ParrotDeck-iPad.ipa
echo "built dist/ParrotDeck-iPad.ipa ($(du -h dist/ParrotDeck-iPad.ipa | cut -f1 | tr -d ' '))"
