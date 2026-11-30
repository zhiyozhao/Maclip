#!/bin/sh
# Build a public release from a username-neutral temporary source path.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
VERSION=${1:?usage: Scripts/release.sh VERSION}
# Export private configuration before staging; the file must never be copied.
if [ -z "${RELEASE_DENYLIST:-}" ] && [ -f "$ROOT/.release-denylist" ]; then
    RELEASE_DENYLIST=$(cat "$ROOT/.release-denylist")
fi
: "${RELEASE_DENYLIST:?Set RELEASE_DENYLIST or create .release-denylist}"
export RELEASE_DENYLIST
STAGE=$(mktemp -d "/tmp/maclip-release-${VERSION}.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT INT TERM

# Keep release intermediates outside the checkout; Xcode's native app builder
# generates relocatable package accessors without absolute-path fallbacks.
/usr/bin/rsync -a \
  --exclude .git \
  --exclude .build \
  --exclude Artifacts \
  --exclude .swiftpm \
  --exclude '*.xcodeproj' \
  --exclude .local \
  --exclude '.env*' \
  --exclude '.release-denylist*' \
  --exclude .playwright-cli \
  "$ROOT/" "$STAGE/"

(cd "$STAGE" && MACLIP_VERSION="$VERSION" Scripts/build-app.sh)

APP="$STAGE/.build/Maclip.app"
lipo "$APP/Contents/MacOS/Maclip" -verify_arch arm64 x86_64
sh "$ROOT/Scripts/verify-release-strings.sh" "$APP/Contents/MacOS/Maclip"

codesign --verify --deep --strict "$APP"
codesign -dvv "$APP" 2>&1 | grep -q 'Authority=DEV X'
cmp "$ROOT/Sources/MaclipCore/Resources/Fzfp-NOTICES.txt" \
    "$APP/Contents/Resources/Fzfp-NOTICES.txt"
cmp "$ROOT/Sources/MaclipCore/Resources/KeyboardShortcuts-LICENSE.txt" \
    "$APP/Contents/Resources/KeyboardShortcuts-LICENSE.txt"

# Keep the conventional local inspection copy, but copy it only after the
# neutral-path check has passed.
mkdir -p "$ROOT/.build"
rm -rf "$ROOT/.build/Maclip.app"
cp -R "$APP" "$ROOT/.build/Maclip.app"

# Hide products, dependency checkouts and intermediates before checking the
# relocated signed executable. Only the app's Resources may work.
mv "$STAGE/.build" "$STAGE/.build-hidden"
APP="$ROOT/.build/Maclip.app"
"$APP/Contents/MacOS/Maclip" --verify-bundle-resources

DMG="$ROOT/Artifacts/Maclip-${VERSION}.dmg"
rm -rf "$ROOT/Artifacts/release-dmg"
mkdir -p "$ROOT/Artifacts/release-dmg"
cp -R "$APP" "$ROOT/Artifacts/release-dmg/"
ln -s /Applications "$ROOT/Artifacts/release-dmg/Applications"
hdiutil create -volname Maclip -srcfolder "$ROOT/Artifacts/release-dmg" \
    -ov -format UDZO "$DMG" >/dev/null
echo "built $DMG"
