#!/bin/bash
# Downloads Tor and its bridge transports (static libraries for macOS and iPadOS) into app/Vendor.
# Versions and SHA-256 are pinned.
set -euo pipefail
cd "$(dirname "$0")/.."
V=app/Vendor; C="${PARROTDECK_DEPS_CACHE:-$HOME/.cache/parrotdeck-deps}"; mkdir -p "$V" "$C"
get() { # name url sha256
  [ -d "$V/$1.xcframework" ] && [ "$(cat "$V/$1.sha" 2>/dev/null)" = "$3" ] && return 0
  local z="$C/$1.xcframework.zip" t
  echo "$3  $z" | shasum -a 256 -c --status 2>/dev/null || curl -fL --retry 3 -sS -o "$z" "$2"
  echo "$3  $z" | shasum -a 256 -c --status || { echo "SHA-256 mismatch: $z" >&2; exit 1; }
  t=$(mktemp -d); unzip -q "$z" -d "$t"
  rm -rf "$V/$1.xcframework"; mv "$(find "$t" -type d -name "$1.xcframework" | head -1)" "$V/"; rm -rf "$t"
  echo "$3" > "$V/$1.sha"
}
get tor-nolzma https://github.com/iCepa/Tor.framework/releases/download/409.18.1/tor-nolzma.xcframework.zip 366fcc5b32979c160811b3580b30b209b39c434d259606d07d23c2a49949696a
get IPtProxy https://github.com/tladesignz/IPtProxy/releases/download/5.10.0/IPtProxy.xcframework.zip b7a09fa7244f279b137fa4cdb654d01b9a7c11c5d52dba9a11ce2015aa3b1c92
