#!/bin/bash
# Builds dist/ParrotDeck.app. Usage: scripts/build-app.sh [--install]
# Needs Go and the Xcode Command Line Tools; the full Xcode is not required.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=1.0.0

# In newer SDKs @State is a macro whose plugin ships only with the full Xcode, so prefer the macOS 26 SDK next to the Command Line Tools.
if [ -z "${SDKROOT:-}" ] && ! xcode-select -p | grep -q Xcode; then
  s=$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX26*.sdk 2>/dev/null | sort -V | tail -1)
  [ -z "$s" ] || export SDKROOT="$s"
fi

scripts/deps.sh
scripts/payload.sh
swift build --package-path app -c release --product ParrotDeck
BIN="$(swift build --package-path app -c release --show-bin-path)/ParrotDeck"

APP=dist/ParrotDeck.app
rm -rf "$APP" && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
install -m755 "$BIN" "$APP/Contents/MacOS/ParrotDeck"
strip -x "$APP/Contents/MacOS/ParrotDeck"
install -m644 build/server.tgz "$APP/Contents/Resources/server.tgz"
install -m644 THIRD-PARTY-NOTICES.txt licenses/GPL-3.0.txt "$APP/Contents/Resources/"
# SwiftPM stamps the binary with the minimum system as its SDK, and macOS then draws the old window style.
SDK=$(xcrun --show-sdk-version)
vtool -set-build-version macos 14.0 "$SDK" -replace -output "$BIN.stamped" "$APP/Contents/MacOS/ParrotDeck"
install -m755 "$BIN.stamped" "$APP/Contents/MacOS/ParrotDeck"

I=$(mktemp -d)/AppIcon.iconset; mkdir "$I"
for s in 16 32 128 256; do
  sips -z $s $s app/AppIcon.png --out "$I/icon_${s}x${s}.png" >/dev/null
  sips -z $((s * 2)) $((s * 2)) app/AppIcon.png --out "$I/icon_${s}x${s}@2x.png" >/dev/null
done
sips -z 512 512 app/AppIcon.png --out "$I/icon_512x512.png" >/dev/null
sips -z 1024 1024 app/AppIcon.png --out "$I/icon_512x512@2x.png" >/dev/null
iconutil -c icns "$I" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.parrotdeck.mac</string>
  <key>CFBundleName</key><string>ParrotDeck</string>
  <key>CFBundleExecutable</key><string>ParrotDeck</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>ru</string></array>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSFaceIDUsageDescription</key><string>Sign in to the Parrot desktop over Tor</string>
  <key>NSNetworkVolumesUsageDescription</key><string>A disk with the Parrot files in Finder</string>
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>local.parrotdeck.auth</string>
    <key>CFBundleURLSchemes</key><array><string>parrotdeck</string></array>
  </dict></array>
</dict></plist>
PLIST
mkdir -p "$APP/Contents/Resources/en.lproj" "$APP/Contents/Resources/ru.lproj"
cat > "$APP/Contents/Resources/ru.lproj/InfoPlist.strings" <<'RU'
"NSFaceIDUsageDescription" = "Вход на рабочий стол Parrot через Tor";
"NSNetworkVolumesUsageDescription" = "Диск с файлами Parrot в Finder";
RU
plutil -lint -s "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
echo "built $APP ($(du -sh "$APP" | cut -f1 | tr -d ' '))"

if [ "${1:-}" = --install ]; then
  D=/Applications; [ -w "$D" ] || D="$HOME/Applications"; mkdir -p "$D"
  osascript -e 'if application id "local.parrotdeck.mac" is running then tell application id "local.parrotdeck.mac" to quit' 2>/dev/null || true
  rm -rf "$D/ParrotDeck.app" && ditto "$APP" "$D/ParrotDeck.app"
  echo "installed $D/ParrotDeck.app"
fi
