#!/bin/bash
# Assembles the provisioning payload (scripts + gateway binaries) into build/server.
set -euo pipefail
cd "$(dirname "$0")/.."
command -v go >/dev/null || export PATH="/opt/homebrew/bin:/usr/local/go/bin:$PATH"
rm -rf build/server && mkdir -p build/server
cp -R server/. build/server/
for arch in amd64 arm64; do
  ( cd gateway && CGO_ENABLED=0 GOOS=linux GOARCH=$arch go build -trimpath -ldflags '-s -w' -o "../build/server/parrotdeck-gw-$arch" . )
done
chmod +x build/server/provision.sh build/server/files/deck-*[a-z]
