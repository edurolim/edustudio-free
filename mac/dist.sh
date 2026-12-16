#!/bin/bash
# Builds dist/EduStudio.dmg, the installer for Apple Silicon and Intel Macs.
set -euo pipefail
cd "$(dirname "$0")"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

APP="$WORK/dmg/EduStudio.app" ARCHS="arm64 x86_64" ./build.sh
ln -s /Applications "$WORK/dmg/Aplicativos"

mkdir -p dist
hdiutil create -volname EduStudio -srcfolder "$WORK/dmg" -ov -format UDZO dist/EduStudio.dmg
