#!/bin/bash
# Assembles the provisioning payload (scripts + gateway binaries) into build/server.tgz.
set -euo pipefail
cd "$(dirname "$0")/.."
command -v go >/dev/null || export PATH="/opt/homebrew/bin:/usr/local/go/bin:$PATH"
rm -rf build/server && mkdir -p build/server
cp -R server/files build/server/
for arch in amd64 arm64; do
  ( cd gateway && CGO_ENABLED=0 GOOS=linux GOARCH=$arch go build -trimpath -ldflags '-s -w' -o "../build/server/parrotdeck-gw-$arch" . )
done
chmod +x server/provision.sh build/server/files/deck-*[a-z]
# The script goes in straight from server/: antivirus software has been seen removing its copy from the build folder.
tar --no-mac-metadata --no-xattrs --uid 0 --gid 0 --uname root --gname root -czf build/server.tgz -C build/server . -C ../../server ./provision.sh
tar tzf build/server.tgz | grep -qx './provision.sh' || { echo 'build/server.tgz has no provision.sh' >&2; exit 1; }
