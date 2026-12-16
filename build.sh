#!/bin/bash
# Compiles EduStudio.app into ~/Applications. Needs only the Command Line Tools.
# APP=path and ARCHS="arm64 x86_64" override the destination and the processors.
# (Not inside the project: iCloud-synced folders add attributes that break codesign.)
set -euo pipefail
cd "$(dirname "$0")"

APP="${APP:-$HOME/Applications/EduStudio.app}"
ARCHS="${ARCHS:-$(uname -m)}"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

SLICES=$(mktemp -d)
trap 'rm -rf "$SLICES"' EXIT
for arch in $ARCHS; do
    swiftc -O -target "$arch-apple-macos13.0" Sources/*.swift -o "$SLICES/$arch"
done
lipo -create "$SLICES"/* -output "$APP/Contents/MacOS/EduStudio"

# Stray Finder attributes make codesign fail.
xattr -cr "$APP"

# A stable certificate keeps the screen recording permission between builds.
# Uses the local "EduStudio Local" certificate if it exists, otherwise signs ad-hoc.
if [ -z "${SIGN_IDENTITY:-}" ]; then
    SIGN_IDENTITY=$(security find-identity -p codesigning | awk '/"EduStudio Local"/ {print $2; exit}')
fi
codesign --force --sign "${SIGN_IDENTITY:--}" "$APP"
echo "Pronto: $APP"
