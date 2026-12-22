#!/bin/bash
# Opens every main screen with sample data in the iPad simulator and saves pictures into screens/.
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/build-ipad.sh --simulator
mkdir -p screens
ID=$(xcrun simctl list devices available | grep -E 'iPad Pro 11' | tail -1 | grep -oE '[0-9A-F-]{36}')
xcrun simctl boot "$ID"; xcrun simctl bootstatus "$ID" -b >/dev/null
xcrun simctl install "$ID" build/ipad/Build/Products/Debug-iphonesimulator/ParrotDeck.app
export SIMCTL_CHILD_PARROTDECK_DEMO_PREVIEW="$PWD/scripts/demo-desktop.jpg" # the simulator can read files of the Mac
snap() { # name demo show look
  xcrun simctl ui "$ID" appearance "$4"
  xcrun simctl terminate "$ID" local.parrotdeck.ipad 2>/dev/null || true
  SIMCTL_CHILD_PARROTDECK_DEMO=$2 SIMCTL_CHILD_PARROTDECK_SHOW=$3 xcrun simctl launch "$ID" local.parrotdeck.ipad >/dev/null
  sleep 7; xcrun simctl io "$ID" screenshot "screens/$1.png" >/dev/null 2>&1; echo "screen $1"
}
snap empty empty '' dark
snap ready ready '' dark
snap ready-light ready '' light
snap progress progress '' dark
snap new ready new dark
snap settings ready settings light
snap pair ready pair dark
snap desktop ready desktop dark
export SIMCTL_CHILD_PARROTDECK_WIDE=1
snap wide-ready ready '' dark
snap wide-new ready new light
